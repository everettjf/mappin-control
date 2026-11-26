import Foundation
import NetworkExtension

@MainActor
final class LocalTunnel {
    private static let profileName = "MapPin Control 本机隧道"
    private var manager: NETunnelProviderManager?

    /// Returns true when an existing transport can be reused.
    func connect() async throws -> Bool {
        let manager = try await loadManager()
        let connection = manager.connection
        if connection.status == .connected { return true }

        if connection.status == .disconnecting {
            try await wait(for: .disconnected, on: connection)
        }
        let idle = connection.status == .disconnected
        if idle { try connection.startVPNTunnel() }
        do {
            try await wait(for: .connected, on: connection)
        } catch {
            if idle { connection.stopVPNTunnel() }
            throw error
        }
        return false
    }

    func disconnect() {
        manager?.connection.stopVPNTunnel()
    }

    private func loadManager() async throws -> NETunnelProviderManager {
        if let manager, manager.connection.status != .invalid,
           manager.localizedDescription == Self.profileName || manager.connection.status != .disconnected {
            return manager
        }
        guard let bundleID = Bundle.main.bundleIdentifier else {
            throw LabError("无法识别 MapPin Control 的隧道扩展。")
        }
        let providerID = bundleID + TunnelConfiguration.extensionSuffix
        let ownedProfiles = try await NETunnelProviderManager.loadAllFromPreferences().filter {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
        }
        let profile = ownedProfiles.first { $0.connection.status == .connected }
            ?? ownedProfiles.first(where: \.isEnabled)
            ?? ownedProfiles.first
            ?? NETunnelProviderManager()

        let needsConfiguration = profile.protocolConfiguration == nil || !profile.isEnabled
        if needsConfiguration {
            let configuration = NETunnelProviderProtocol()
            configuration.providerBundleIdentifier = providerID
            configuration.serverAddress = TunnelConfiguration.peerIPv4
            profile.protocolConfiguration = configuration
            profile.isEnabled = true
        }
        if needsConfiguration ||
            (profile.connection.status == .disconnected && profile.localizedDescription != Self.profileName) {
            profile.localizedDescription = Self.profileName
            try await profile.saveToPreferences()
            try await profile.loadFromPreferences()
        }
        manager = profile
        return profile
    }

    private func wait(for target: NEVPNStatus, on connection: NEVPNConnection) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        while connection.status != target {
            guard connection.status != .invalid else {
                throw LabError("本机隧道配置无效，请重试。")
            }
            guard clock.now < deadline else {
                throw LabError(target == .connected ? "本机隧道连接超时。" : "本机隧道关闭超时。")
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }
}
