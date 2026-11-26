# MapPin Control

面向自有 iPhone 的定位测试原型。界面使用 SwiftUI 和 MapKit。可以点地图或输入坐标，提交固定位置、更新位置和恢复真实定位。

**本机隧道使用了 LocalDevVPN 的代码。** 隧道由 Stossy11 和贡献者的 [LocalDevVPN Packet Tunnel 实现](https://github.com/jkcoxson/LocalDevVPN/blob/17740a2dfb11cd19a55575aff9aecc74213a3b10/TunnelProv/PacketTunnelProvider.swift) 改写，沿用 SideStore Team 的 [StosVPN License](Tunnel/LocalDevVPN-LICENSE.txt)。MapPin Control 自带该扩展，安装一次即可。

## 构建

使用 Xcode 27.2 或兼容版本。当前开发目标为 iOS 27.0。工作区的 `.build/idevice` 已准备好原生依赖，可以直接打开 `MapPinControl.xcodeproj`。如果是干净副本，先准备 Rust 的 iPhone 编译目标，并构建锁定版本的开源依赖。

```sh
rustup target add aarch64-apple-ios
./scripts/build-idevice.sh
```

修改 `project.yml` 后，用 XcodeGen 运行 `xcodegen generate` 更新工程。模拟器构建不需要 Rust。模拟器中的设置和恢复只更新界面预览。

## 真机验证

1. 在 Xcode 中给 `MapPinControl` 和 `LocalTunnel` 两个 target 选同一个开发团队。签名描述文件须支持 **Network Extensions → Packet Tunnel**。若要换 Bundle ID，在 project 级 Build Settings 修改 `LOCATION_LAB_BUNDLE_ID`，扩展会沿用同一前缀。选择 iOS 27 或更新的 iPhone，再用 Xcode 安装和运行。
2. 开启开发者模式，接入 Wi-Fi。在 MapPin Control 开始配对并允许本地网络访问。允许通知后，系统设置前台也可以显示短时配对码。在「设置 → 隐私与安全性 → 开发者模式」选择 MapPin Control 并输入六位码。配对记录保存在本机钥匙串。
3. 在 MapPin Control 选一个容易核对的坐标并点「设置位置」。首次允许 iOS 添加 VPN 配置，App 会自动连接自己的本机隧道。用 Apple 地图的当前位置核对，选第二个坐标再试一次，然后点「恢复定位」，确认定位恢复且隧道断开。隧道的字样和状态也可在 iOS 设置中核对。
4. 若配对成功、连接隧道成功，但 Instruments 服务打不开，先让 Xcode 完成设备准备，再重试，从而排查开发者镜像是否已挂载。原型没有实现镜像下载和挂载，设备端表现仍需实测。

## 实现

- `App/PairingHost.swift` 发布 Bonjour 开发者配对服务，调用要求用户输入 PIN 的 idevice 配对流程，并在握手结束后关闭服务。
- `App/LocalTunnel.swift` 创建并启动 MapPin Control 自己的 Packet Tunnel 配置。`Tunnel/` 套用上游的包反射原理，仅配置开发者通信所需的单一 IPv4 主机路由；没有配置默认路由或 DNS 代理。
- `App/LocationService.swift` 验证已有配对记录，通过内置隧道用 RSD 打开 Instruments 的 DVT 定位客户端。设置和清除位置都通过该客户端发送。验证旧配对失败时，需要在界面显式重新配对。
- `App/MapPinControlApp.swift` 负责选点、显示提交状态以及模拟器预览。路线回放、摇杆、GPX 和后台维持未纳入此原型。

原生依赖为 [idevice](https://github.com/jkcoxson/idevice/tree/c8fff6d7fb2690eaeb591ce510754effa7b1e19b)。构建脚本保留其许可证，生成物位于 `.build/idevice`。
