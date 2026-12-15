# Orbit 安卓真机部署与网盘发布

按用户明确指定的交付方式选择下方一节。正式 GitHub Release 单独遵循[发布手册](../development/release.md)。开发环境、使用说明和平台差异见 [Android 开发说明](../development/orbit-android.md)。

## 部署到安卓

用户说“部署安卓”“部署到安卓”“部署 Android”或“部署到 Android”时，默认通过 Wi-Fi ADB 将当前工作区的调试包直接覆盖安装到真机。无需再询问交付方式，不上传 Google Drive，不启动模拟器或运行测试。用户明确指定其他设备、来源或部署方式时按其要求执行。

1. **确认无线连接**。在同一可信局域网内用 `adb devices -l` 查找状态为 `device` 的无线目标。这台 Mac 的 ADB 位于 `$HOME/Library/Android/sdk/platform-tools/adb`。默认手机为 DT1901A（Android 10），上次地址 `192.168.1.98:5555` 仅供重连参考。未连接时用 `adb connect <手机IP>:5555` 重连，通过 `adb -s <IP:端口> shell getprop ro.product.model` 核对机型。地址可能变化，目标不明确时先确认，不能仅凭 IP 安装。
2. **按需恢复无线调试**。手机重启后若无线 ADB 未开启，提示用户用 USB 连接并允许调试。用 `adb -s <USB序列号> shell ip -4 addr show dev wlan0` 读取当前 Wi-Fi 地址，执行 `adb -s <USB序列号> tcpip 5555` 后重新无线连接，核对两条连接的 `getprop ro.serialno` 一致。USB 仅用于恢复连接，不自动改用 USB 安装或网盘发布。
3. **构建**。使用当前完整工作区，包含已暂存、未暂存和构建所需的未跟踪文件。在 `apps/orbit-mobile/android` 运行 `./gradlew :app:assembleDebug`，失败时不得安装旧包。这台 Mac 用以下命令指定 Android Studio 自带的 JDK，避免 Gradle 选用 Java 11。

   ```sh
   export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
   export ANDROID_HOME="$HOME/Library/Android/sdk"
   export ANDROID_SDK_ROOT="$ANDROID_HOME"
   ./gradlew "-Dorg.gradle.java.home=$JAVA_HOME" :app:assembleDebug
   ```

4. **无线覆盖安装**。在上述目录运行 `adb -s <IP:端口> install -r app/build/outputs/apk/debug/app-debug.apk`，保留应用数据。即使 USB 同时连接，也明确指定无线目标。安装失败时保留原应用，不自动卸载或清除数据。
5. **核验并回报**。通过 `adb -s <IP:端口> shell` 在同一台手机上执行 `dumpsys package com.qmtdlt.orbit`，读取更新时间，并将版本名、构建号与 APK 同目录的 `output-metadata.json` 核对。用 `pm path com.qmtdlt.orbit` 获取已安装的 `base.apk` 路径，比较手机端 `sha256sum` 与本机 `shasum -a 256` 的结果。即使版本号相同也要核对哈希。回报设备、版本、校验结果和构建、安装耗时，核验未完成时明确说明。

## 发布安卓版本

用户说“发布安卓”“发布安卓版本”或“发布 Android”时，默认直接打包并上传到 Google Drive。用户自行下载安装，无需再询问交付方式，不启动局域网下载服务，不自动安装或运行测试。

1. 除非用户指定其他来源，使用当前工作区的最新完整代码，包含已暂存、未暂存和构建所需的未跟踪文件。在 `apps/orbit-mobile/android` 运行 `./gradlew :app:assembleDebug`。构建成功后使用 `app/build/outputs/apk/debug/app-debug.apk`，构建失败时不得上传旧包。
2. 上传时按北京时间（`Asia/Shanghai`，24 小时制）命名为 `yyyy-MM-dd_HH-mm-ss_Orbit_v<versionName>.apk`。版本号取自 APK 同目录的 `output-metadata.json`。例如 `2026-12-14_18-05-09_Orbit_v0.5.1.apk`，按名称降序即可看到最新版。
3. 固定上传到“我的云端硬盘”下的 [Orbit 安卓 APK](https://drive.google.com/drive/folders/1HSLH3ZhgEc5wfB_QT3hQ928gyZyAKPqM)，使用链接中的文件夹 ID。保持私有，保留历史版本，不重复建目录。
4. 上传后读回网盘文件信息，核对所在文件夹、文件名、大小和 SHA-256。核对一致后回复本次 APK 的文件名、文件链接和固定文件夹链接。失败时说明未完成的步骤。
