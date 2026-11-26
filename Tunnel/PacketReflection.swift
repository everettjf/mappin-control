// Adapted from LocalDevVPN's PacketTunnelProvider by Stossy11 and contributors.
// Copyright (c) 2025 SideStore Team. See LocalDevVPN-LICENSE.txt.

import Foundation

enum PacketReflection {
    static func reflect(_ packet: Data) -> Data? {
        var reflected = packet
        let matched = reflected.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard bytes.count >= 20, bytes[0] >> 4 == 4 else { return false }
            let headerLength = Int(bytes[0] & 0x0F) * 4
            let totalLength = Int(bytes[2]) * 256 + Int(bytes[3])
            guard headerLength >= 20,
                  totalLength >= headerLength, totalLength <= bytes.count,
                  bytes[12..<16].elementsEqual(TunnelConfiguration.interfaceAddress),
                  bytes[16..<20].elementsEqual(TunnelConfiguration.peerAddress)
            else { return false }

            // Swapping the IPv4 addresses preserves both the header and pseudo-header sums.
            for index in 12..<16 {
                let source = bytes[index]
                bytes[index] = bytes[index + 4]
                bytes[index + 4] = source
            }
            return true
        }
        return matched ? reflected : nil
    }
}
