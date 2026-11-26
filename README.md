# MapPin Control

MapPin Control is an iOS prototype for testing location-based behavior on an iPhone you own. Tap the map or enter latitude and longitude to set a simulated position. Use **Restore Location** to return to the device's location.

The app includes a local Packet Tunnel extension. A separate VPN app is unnecessary. The first location request prompts you to approve the VPN configuration in iOS.

## Build

Use Xcode 27.2 or later. The minimum deployment target is iOS 27.0. For an iPhone build, install Rust with rustup and run these commands from the repository root.

```sh
rustup target add aarch64-apple-ios
./scripts/build-idevice.sh
open MapPinControl.xcodeproj
```

The script builds the pinned [idevice](https://github.com/jkcoxson/idevice/tree/c8fff6d7fb2690eaeb591ce510754effa7b1e19b) dependency and places its library, header, and license in `.build/idevice`. The Xcode project is checked in. If you edit `project.yml`, regenerate the project with `xcodegen generate`.

For a Simulator preview, open the project directly and run the `MapPinControl` scheme on an iPhone simulator. Rust is only required for device builds. The Simulator preview updates the on-screen marker and status.

## Run on an iPhone

1. In **Signing & Capabilities**, select the same development team for the `MapPinControl` and `LocalTunnel` targets. Both provisioning profiles must support the **Network Extensions** capability with **Packet Tunnel** enabled. To use a different bundle identifier, change `LOCATION_LAB_BUNDLE_ID` in the project's build settings. The extension uses the same identifier with a `.LocalTunnel` suffix.
2. Enable **Developer Mode** on the iPhone, connect to Wi-Fi, and run the `MapPinControl` scheme on the device from Xcode.
3. Tap **Start Pairing** and allow local network access. Allow notifications to receive the six-digit code while Settings is open. In **Settings → Privacy & Security → Developer Mode**, select MapPin Control and enter the code. The app saves its pairing record in the device's Keychain.
4. Select a location and tap **Set Location**. Approve the VPN configuration when prompted. Check the current-location marker in Apple Maps, then set a second point to verify that it moves.
5. Tap **Restore Location**. Verify that Apple Maps returns to the device's location and that the MapPin Control tunnel disconnects in Settings.

If the tunnel connects but the app cannot open Instruments, let Xcode finish preparing the iPhone for development and try again. The app relies on device preparation by Xcode for the developer disk image.

The iPhone and Simulator targets have been built successfully. Pairing, tunnel operation, and location changes still need end-to-end testing on a physical iPhone.

## How it works

- [PairingHost.swift](App/PairingHost.swift) advertises a Bonjour pairing service and runs the PIN-based developer pairing flow through idevice.
- [LocalTunnel.swift](App/LocalTunnel.swift) manages the app's VPN profile. The [Packet Tunnel extension](Tunnel/PacketTunnelProvider.swift) uses a single IPv4 host route for local developer traffic.
- [LocationService.swift](App/LocationService.swift) verifies the saved pairing record and uses Remote Service Discovery to reach the Instruments location simulation service.

## Attribution

MapPin Control uses code from [LocalDevVPN's Packet Tunnel implementation](https://github.com/jkcoxson/LocalDevVPN/blob/17740a2dfb11cd19a55575aff9aecc74213a3b10/TunnelProv/PacketTunnelProvider.swift) by Stossy11 and contributors. The [StosVPN License](Tunnel/LocalDevVPN-LICENSE.txt) is included with the source and bundled in the extension.
