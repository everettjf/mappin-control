import CoreLocation
import MapKit
import SwiftUI
import UserNotifications

@main
struct MapPinControlApp: App {
    var body: some Scene {
        WindowGroup { LabView() }
    }
}

@MainActor
final class LabModel: ObservableObject {
    @Published var status = ""
    @Published var busy = false
    @Published private(set) var paired = false
    @Published private(set) var pairing = false
    @Published private(set) var active: CLLocationCoordinate2D?

    #if !targetEnvironment(simulator)
    private let service = LocationService()
    private let tunnel = LocalTunnel()
    private var pairingHost: PairingHost?
    private var pairingAttempt: UUID?
    #endif

    init() {
        #if targetEnvironment(simulator)
        status = "模拟器预览，操作只更新此界面的状态。"
        #else
        do {
            paired = try PairingRecord.read() != nil
            status = paired ? "已配对，设置位置时会自动连接本机隧道。" : "请先开启开发者模式并配对。"
        } catch {
            status = error.localizedDescription
        }
        #endif
    }

    func startPairing() async {
        #if !targetEnvironment(simulator)
        guard !busy, !pairing else { return }
        let attempt = UUID()
        pairingAttempt = attempt
        pairing = true
        status = "正在准备配对。允许通知后，在系统设置也能看到配对码。"
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        guard pairingAttempt == attempt else { return }
        let host = PairingHost(status: { [weak self] in self?.status = $0 }) { [weak self] result in
            guard let self else { return }
            pairingHost = nil
            pairingAttempt = nil
            pairing = false
            do {
                try PairingRecord.save(result.get())
                paired = true
                status = "配对完成。首次设置位置时，iOS 会询问是否允许添加 VPN 配置。"
            } catch {
                status = error.localizedDescription
            }
        }
        pairingHost = host
        host.start()
        #endif
    }

    func cancelPairing() {
        #if !targetEnvironment(simulator)
        if let pairingHost {
            pairingHost.cancel()
        } else {
            pairingAttempt = nil
            pairing = false
            status = "配对已取消。"
        }
        #endif
    }

    var canApply: Bool {
        #if targetEnvironment(simulator)
        return !busy
        #else
        return !busy && !pairing && paired
        #endif
    }

    func apply(_ coordinate: CLLocationCoordinate2D?) async {
        guard canApply else { return }
        busy = true
        defer { busy = false }

        #if !targetEnvironment(simulator)
        status = "正在连接本机隧道…"
        do {
            guard let record = try PairingRecord.read() else { throw LabError("请先完成配对。") }
            let reuseTransport = try await tunnel.connect()
            status = coordinate == nil ? "正在恢复定位…" : "正在提交模拟坐标…"
            try await service.apply(coordinate, record: record, reuseTransport: reuseTransport)
            if coordinate == nil { tunnel.disconnect() }
        } catch {
            status = error.localizedDescription
            return
        }
        status = coordinate == nil ? "已发送恢复命令。" : "已向 iOS 发送模拟坐标。"
        #else
        status = coordinate == nil ? "预览已清除。" : "预览已更新。"
        #endif
        active = coordinate
    }
}

private struct LabView: View {
    @StateObject private var model = LabModel()
    @State private var latitude = "37.3349"
    @State private var longitude = "-122.0090"
    @State private var camera: MapCameraPosition = .region(.init(
        center: .init(latitude: 37.3349, longitude: -122.0090),
        latitudinalMeters: 2_000, longitudinalMeters: 2_000
    ))

    private var target: CLLocationCoordinate2D? {
        guard let lat = Double(latitude.trimmingCharacters(in: .whitespacesAndNewlines)),
              let lon = Double(longitude.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    MapReader { proxy in
                        Map(position: $camera) {
                            if let target {
                                Marker("待提交", coordinate: target).tint(.indigo)
                            }
                            if let active = model.active {
                                Annotation("已提交", coordinate: active) {
                                    Image(systemName: "location.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(.white, .indigo)
                                }
                            }
                        }
                        .mapStyle(.standard(elevation: .flat))
                        .mapControls { MapCompass(); MapScaleView() }
                        .onTapGesture { point in
                            guard let coordinate = proxy.convert(point, from: .local) else { return }
                            latitude = String(format: "%.6f", coordinate.latitude)
                            longitude = String(format: "%.6f", coordinate.longitude)
                        }
                    }
                    .frame(height: 320)
                    .clipShape(.rect(cornerRadius: 20))
                    .accessibilityLabel("点按地图选择模拟位置")

                    VStack(alignment: .leading, spacing: 12) {
                        Text("目标坐标").font(.headline)
                        HStack(spacing: 12) {
                            coordinateField("纬度", text: $latitude)
                            coordinateField("经度", text: $longitude)
                        }

                        HStack {
                            Button("设置位置", systemImage: "location.fill") {
                                guard let target else { return }
                                recenter(on: target)
                                Task { await model.apply(target) }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(target == nil || !model.canApply)

                            Button("恢复定位") { Task { await model.apply(nil) } }
                                .buttonStyle(.bordered)
                                .disabled(!model.canApply)
                        }
                        if target == nil {
                            Text("纬度范围 ±90°，经度范围 ±180°。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    #if !targetEnvironment(simulator)
                    VStack(alignment: .leading, spacing: 12) {
                        Label(model.paired ? "本机已配对" : "本机开发者配对", systemImage: "iphone")
                            .font(.headline)
                        if model.pairing {
                            Button("取消配对") { model.cancelPairing() }
                        } else {
                            Button(model.paired ? "重新配对" : "开始配对") {
                                Task { await model.startPairing() }
                            }
                            .disabled(model.busy || model.active != nil)
                        }
                    }
                    #endif

                    Text(model.status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("MapPin Control")
            .tint(.indigo)
        }
    }

    private func coordinateField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: text)
                .keyboardType(.numbersAndPunctuation)
                .monospacedDigit()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
        }
    }

    private func recenter(on coordinate: CLLocationCoordinate2D) {
        camera = .region(.init(center: coordinate, latitudinalMeters: 2_000, longitudinalMeters: 2_000))
    }
}
