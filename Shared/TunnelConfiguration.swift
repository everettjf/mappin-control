import Foundation

enum TunnelConfiguration {
    static let interfaceAddress: [UInt8] = [10, 7, 1, 1]
    static let peerAddress: [UInt8] = [10, 7, 0, 1]
    static let hostMask = "255.255.255.255"
    static let extensionSuffix = ".LocalTunnel"

    static let interfaceIPv4 = interfaceAddress.map(String.init).joined(separator: ".")
    static let peerIPv4 = peerAddress.map(String.init).joined(separator: ".")
}
