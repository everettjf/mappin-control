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
            throw LabError("Could not read the pairing record (Keychain status \(status)).")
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
        guard status == errSecSuccess else { throw LabError("Could not save the pairing record (Keychain status \(status)).") }
    }
}

#if !targetEnvironment(simulator)
func checkIDevice(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ context: String) throws {
    guard let error else { return }
    defer { idevice_error_free(error) }
    // The native diagnostic can contain connection or device details.
    throw LabError("\(context) (idevice error \(error.pointee.code)).")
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
                "The pairing record is invalid"
            )
        }
        guard let pairing else { throw LabError("The pairing record is empty.") }
        defer { rp_pairing_file_free(pairing) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(49_152).bigEndian
        guard inet_pton(AF_INET, TunnelConfiguration.peerIPv4, &address.sin_addr) == 1 else {
            throw LabError("Could not parse the local tunnel address.")
        }
        let tunnelError = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                tunnel_create_rppairing(
                    $0, socklen_t(MemoryLayout<sockaddr_in>.size),
                    "MapPin Control", pairing, nil, nil, &adapter, &discovery
                )
            }
        }
        try checkIDevice(tunnelError, "The local tunnel connected, but iOS developer services are unavailable. Check that Developer Mode and Wi-Fi are on")
        guard let adapter, let discovery else { throw LabError("The developer connection did not return a session.") }
        try checkIDevice(remote_server_connect_rsd(adapter, discovery, &server), "Could not connect to Instruments")
        guard let server else { throw LabError("Instruments did not return a session.") }
        try checkIDevice(location_simulation_new(server, &location), "Could not open the location simulation service")
        guard let location else { throw LabError("The location simulation service did not return a session.") }
        return location
    }
    #endif

    func apply(_ coordinate: CLLocationCoordinate2D?, record: Data, reuseTransport: Bool) async throws {
        #if targetEnvironment(simulator)
        throw LabError("Location simulation requires a physical iPhone.")
        #else
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    if !reuseTransport { self.close() }
                    let client = try self.open(record)
                    if let coordinate {
                        try checkIDevice(location_simulation_set(client, coordinate.latitude, coordinate.longitude),
                                         "Could not set the simulated location")
                    } else {
                        try checkIDevice(location_simulation_clear(client), "Could not restore the device location")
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
