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
        status = "Simulator preview. Location changes apply only to this screen."
        #else
        do {
            paired = try PairingRecord.read() != nil
            status = paired ? "iPhone paired. Setting a location starts the local tunnel." : "Turn on Developer Mode and pair this iPhone to get started."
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
        status = "Preparing to pair. Allow notifications to see the pairing code while Settings is open."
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
                status = "Pairing complete. iOS will ask to add a VPN configuration the first time you set a location."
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
            status = "Pairing canceled."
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
        status = "Connecting the local tunnel…"
        do {
            guard let record = try PairingRecord.read() else { throw LabError("Pair this iPhone first.") }
            let reuseTransport = try await tunnel.connect()
            status = coordinate == nil ? "Restoring location…" : "Sending the simulated location…"
            try await service.apply(coordinate, record: record, reuseTransport: reuseTransport)
            if coordinate == nil { tunnel.disconnect() }
        } catch {
            status = error.localizedDescription
            return
        }
        status = coordinate == nil ? "Restore command sent." : "Simulated location sent to iOS."
        #else
        status = coordinate == nil ? "Preview cleared." : "Preview updated."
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
                                Marker("Target", coordinate: target).tint(.indigo)
                            }
                            if let active = model.active {
                                Annotation("Last Sent", coordinate: active) {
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
                    .accessibilityLabel("Tap the map to choose a simulated location")

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Target Coordinates").font(.headline)
                        HStack(spacing: 12) {
                            coordinateField("Latitude", text: $latitude)
                            coordinateField("Longitude", text: $longitude)
                        }

                        HStack {
                            Button("Set Location", systemImage: "location.fill") {
                                guard let target else { return }
                                recenter(on: target)
                                Task { await model.apply(target) }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(target == nil || !model.canApply)

                            Button("Restore Location") { Task { await model.apply(nil) } }
                                .buttonStyle(.bordered)
                                .disabled(!model.canApply)
                        }
                        if target == nil {
                            Text("Latitude must be between −90° and 90°. Longitude must be between −180° and 180°.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    #if !targetEnvironment(simulator)
                    VStack(alignment: .leading, spacing: 12) {
                        Label(model.paired ? "iPhone Paired" : "Developer Pairing", systemImage: "iphone")
                            .font(.headline)
                        if model.pairing {
                            Button("Cancel Pairing") { model.cancelPairing() }
                        } else {
                            Button(model.paired ? "Pair Again" : "Start Pairing") {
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
