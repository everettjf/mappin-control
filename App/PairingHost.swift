import Darwin
import Foundation
import UIKit
import UserNotifications

#if !targetEnvironment(simulator)
@MainActor
final class PairingHost: NSObject, @preconcurrency NetServiceDelegate {
    private let status: (String) -> Void
    private let completion: (Result<Data, Error>) -> Void
    private var service: NetService?
    private var listener: DispatchSourceRead?
    private var timeout: Task<Void, Never>?
    private var connectedFD: Int32?
    private var identity: OpaquePointer?
    private var cancellation: Error?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var finished = false
    private let notificationID = UUID().uuidString

    init(status: @escaping (String) -> Void, completion: @escaping (Result<Data, Error>) -> Void) {
        self.status = status
        self.completion = completion
    }

    func start() {
        do {
            var name: UnsafeMutablePointer<CChar>?
            var txt: UnsafeMutablePointer<UInt8>?
            var length: UInt = 0
            defer {
                if let name { idevice_string_free(name) }
                if let txt { idevice_data_free(txt, length) }
            }
            try checkIDevice(pairable_host_prepare(
                "MapPin Control", nil, false, &identity, &name, &txt, &length, nil
            ), "Could not create a developer pairing identity")
            guard let name, let txt,
                  let records = try PropertyListSerialization.propertyList(
                      from: Data(bytes: txt, count: Int(length)), format: nil
                  ) as? [String: String] else {
                throw LabError("Could not read the Bonjour pairing information.")
            }

            let (fd, port) = try Self.openListener()
            let listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            listener.setCancelHandler { Darwin.close(fd) }
            listener.setEventHandler { [weak self] in self?.acceptConnection(on: fd) }
            self.listener = listener
            listener.resume()

            let service = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.",
                                     name: String(cString: name), port: Int32(port))
            service.delegate = self
            service.setTXTRecord(NetService.data(fromTXTRecord: records.mapValues { Data($0.utf8) }))
            self.service = service
            service.publish(options: [.noAutoRename])

            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Developer pairing") { [weak self] in
                Task { @MainActor in self?.cancel("Pairing timed out in the background. Return to MapPin Control and try again.") }
            }
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(90))
                guard !Task.isCancelled else { return }
                self?.cancel("Pairing timed out. Try again.")
            }
        } catch {
            finish(.failure(error))
        }
    }

    func netServiceDidPublish(_ sender: NetService) {
        status("In Settings, go to Privacy & Security → Developer Mode and select MapPin Control.")
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        cancel("Could not advertise the pairing service. Check the Local Network permission.")
    }

    func cancel(_ message: String = "Pairing canceled.") {
        guard !finished else { return }
        let error = LabError(message)
        if let connectedFD {
            cancellation = error
            _ = Darwin.shutdown(connectedFD, SHUT_RDWR)
            endBackgroundTask()
        } else {
            finish(.failure(error))
        }
    }

    private func acceptConnection(on fd: Int32) {
        guard connectedFD == nil, let identity else { return }
        var address = sockaddr_storage()
        var size = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let peer = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.accept(fd, $0, &size)
            }
        }
        guard peer >= 0 else { return }
        guard Self.isLocalAddress(address, size: size) else {
            Darwin.close(peer)
            return
        }
        connectedFD = peer
        listener?.cancel()
        listener = nil
        service?.stop()
        service = nil

        let session = Handshake(identity: identity, fd: peer, onPIN: { [weak self] pin in
            Task { @MainActor in self?.showPIN(pin) }
        })
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result = Result { try session.run() }
            DispatchQueue.main.async {
                Darwin.close(peer)
                self.connectedFD = nil
                self.finish(self.cancellation.map { .failure($0) } ?? result)
            }
        }
    }

    private func showPIN(_ pin: String) {
        guard !finished, cancellation == nil else { return }
        status("Enter pairing code \(pin) in Settings.")
        let content = UNMutableNotificationContent()
        content.title = "MapPin Control Pairing"
        content.body = "Enter \(pin) in Developer Mode settings."
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: notificationID, content: content, trigger: nil)
        )
    }

    private func finish(_ result: Result<Data, Error>) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        listener?.cancel()
        service?.stop()
        if let identity { pairable_host_free(identity) }
        identity = nil
        endBackgroundTask()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [notificationID])
        completion(result)
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private static func isLocalAddress(_ peer: sockaddr_storage, size: socklen_t) -> Bool {
        func numericAddress(_ address: UnsafePointer<sockaddr>, size: socklen_t) -> String? {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, size, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { return nil }
            let value = String(cString: host)
            return value.hasPrefix("::ffff:") ? String(value.dropFirst(7)) : value
        }

        let remote = withUnsafePointer(to: peer) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { numericAddress($0, size: size) }
        }
        guard let remote else { return false }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return false }
        defer { freeifaddrs(first) }
        var interface: UnsafeMutablePointer<ifaddrs>? = first
        while let current = interface {
            defer { interface = current.pointee.ifa_next }
            guard let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == AF_INET || address.pointee.sa_family == AF_INET6
            else { continue }
            if numericAddress(address, size: socklen_t(address.pointee.sa_len)) == remote {
                return true
            }
        }
        return false
    }

    private static func openListener() throws -> (Int32, UInt16) {
        let fd = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LabError("Could not open a socket for pairing.") }
        var ipv6Only: Int32 = 0
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_addr = in6addr_any
        let size = socklen_t(MemoryLayout<sockaddr_in6>.size)
        var actualSize = size
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &ipv6Only, socklen_t(MemoryLayout<Int32>.size)) == 0
                    && fcntl(fd, F_SETFL, O_NONBLOCK) == 0
                    && Darwin.bind(fd, socketAddress, size) == 0
                    && Darwin.listen(fd, 1) == 0
                    && getsockname(fd, socketAddress, &actualSize) == 0
            }
        }
        guard bound else {
            Darwin.close(fd)
            throw LabError("Could not open a local port for pairing.")
        }
        return (fd, UInt16(bigEndian: address.sin6_port))
    }
}

// The owner retains the identity and socket until the blocking native call completes.
private final class Handshake: @unchecked Sendable {
    let identity: OpaquePointer
    let fd: Int32
    let onPIN: @Sendable (String) -> Void

    init(identity: OpaquePointer, fd: Int32, onPIN: @escaping @Sendable (String) -> Void) {
        self.identity = identity
        self.fd = fd
        self.onPIN = onPIN
    }

    func run() throws -> Data {
        var record: OpaquePointer?
        try checkIDevice(pairable_host_accept_fd(identity, fd, { pin, context in
            guard let pin, let context else { return }
            Unmanaged<Handshake>.fromOpaque(context).takeUnretainedValue().onPIN(String(cString: pin))
        }, Unmanaged.passUnretained(self).toOpaque(), nil, &record), "Developer pairing failed")
        guard let record else { throw LabError("iOS did not return a pairing record.") }
        defer { rp_pairing_file_free(record) }

        var bytes: UnsafeMutablePointer<UInt8>?
        var count: UInt = 0
        try checkIDevice(rp_pairing_file_to_bytes(record, &bytes, &count), "Could not encode the pairing record")
        guard let bytes else { throw LabError("iOS returned an empty pairing record.") }
        defer { idevice_data_free(bytes, count) }
        return Data(bytes: bytes, count: Int(count))
    }
}
#endif
