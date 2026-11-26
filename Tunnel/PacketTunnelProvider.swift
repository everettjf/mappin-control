// Adapted from LocalDevVPN's PacketTunnelProvider by Stossy11 and contributors.
// Copyright (c) 2025 SideStore Team. See LocalDevVPN-LICENSE.txt.

import Darwin
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let queue = DispatchQueue(label: "dev.locationlab.tunnel")
    private var generation = 0

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        queue.async {
            self.generation += 1
            let generation = self.generation
            let peer = TunnelConfiguration.peerIPv4
            let mask = TunnelConfiguration.hostMask
            let ipv4 = NEIPv4Settings(addresses: [TunnelConfiguration.interfaceIPv4], subnetMasks: [mask])
            ipv4.includedRoutes = [NEIPv4Route(destinationAddress: peer, subnetMask: mask)]
            ipv4.excludedRoutes = [.default()]

            let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: peer)
            settings.ipv4Settings = ipv4
            self.setTunnelNetworkSettings(settings) { error in
                self.queue.async {
                    guard self.generation == generation else {
                        completionHandler(CancellationError())
                        return
                    }
                    if error == nil { self.reflectPackets(generation: generation) }
                    completionHandler(error)
                }
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        queue.async {
            self.generation += 1
            completionHandler()
        }
    }

    private func reflectPackets(generation: Int) {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            queue.async {
                guard self.generation == generation else { return }
                let reflected = zip(packets, protocols).compactMap { packet, family -> Data? in
                    guard family.int32Value == AF_INET else { return nil }
                    return PacketReflection.reflect(packet)
                }
                if !reflected.isEmpty {
                    let families = Array(repeating: NSNumber(value: AF_INET), count: reflected.count)
                    self.packetFlow.writePackets(reflected, withProtocols: families)
                }
                self.reflectPackets(generation: generation)
            }
        }
    }
}
