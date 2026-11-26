import CoreLocation
import Darwin
import Foundation
import Security

struct LabError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum PairingRecord {
    private static let key: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.locationlab.prototype",
        kSecAttrAccount as String: "developer-pairing"
    ]

    static func read() throws -> Data? {
        var query = key
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw LabError("无法读取本机配对记录（\(status)）。")
        }
        return data
    }

    static func save(_ data: Data) throws {
        let values = [kSecValueData as String: data]
        var status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = key.merging(values) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LabError("无法保存配对记录（\(status)）。") }
    }
}

#if !targetEnvironment(simulator)
func checkIDevice(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ context: String) throws {
    guard let error else { return }
    defer { idevice_error_free(error) }
    // The native diagnostic can contain connection or device details.
    throw LabError("\(context)（idevice \(error.pointee.code)）。")
}
#endif

final class LocationService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.locationlab.location", qos: .userInitiated)

    #if !targetEnvironment(simulator)
    private var adapter: OpaquePointer?
    private var discovery: OpaquePointer?
    private var server: OpaquePointer?
    private var location: OpaquePointer?

    deinit { close() }

    private func close() {
        if let location { location_simulation_free(location) }
        if let server { remote_server_free(server) }
        if let discovery { rsd_handshake_free(discovery) }
        if let adapter { adapter_free(adapter) }
        location = nil
        server = nil
        discovery = nil
        adapter = nil
    }

    private func open(_ record: Data) throws -> OpaquePointer {
        if let location { return location }
        var pairing: OpaquePointer?
        try record.withUnsafeBytes { bytes in
            try checkIDevice(
                rp_pairing_file_from_bytes(bytes.bindMemory(to: UInt8.self).baseAddress, UInt(bytes.count), &pairing),
                "配对记录无效"
            )
        }
        guard let pairing else { throw LabError("配对记录为空。") }
        defer { rp_pairing_file_free(pairing) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(49_152).bigEndian
        guard inet_pton(AF_INET, TunnelConfiguration.peerIPv4, &address.sin_addr) == 1 else {
            throw LabError("无法解析本机隧道地址。")
        }
        let tunnelError = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                tunnel_create_rppairing(
                    $0, socklen_t(MemoryLayout<sockaddr_in>.size),
                    "MapPin Control", pairing, nil, nil, &adapter, &discovery
                )
            }
        }
        try checkIDevice(tunnelError, "本机隧道已连接，但无法联系 iOS 开发者服务。请确认开发者模式和 Wi-Fi 已开启")
        guard let adapter, let discovery else { throw LabError("开发者连接未返回会话。") }
        try checkIDevice(remote_server_connect_rsd(adapter, discovery, &server), "无法连接 Instruments 开发者服务")
        guard let server else { throw LabError("开发者服务未返回会话。") }
        try checkIDevice(location_simulation_new(server, &location), "无法打开定位模拟服务")
        guard let location else { throw LabError("定位模拟服务未返回会话。") }
        return location
    }
    #endif

    func apply(_ coordinate: CLLocationCoordinate2D?, record: Data, reuseTransport: Bool) async throws {
        #if targetEnvironment(simulator)
        throw LabError("设备定位服务需要实体 iPhone。")
        #else
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    if !reuseTransport { self.close() }
                    let client = try self.open(record)
                    if let coordinate {
                        try checkIDevice(location_simulation_set(client, coordinate.latitude, coordinate.longitude),
                                         "无法设置模拟位置")
                    } else {
                        try checkIDevice(location_simulation_clear(client), "无法恢复真实定位")
                        self.close()
                    }
                    continuation.resume()
                } catch {
                    self.close()
                    continuation.resume(throwing: error)
                }
            }
        }
        #endif
    }
}
