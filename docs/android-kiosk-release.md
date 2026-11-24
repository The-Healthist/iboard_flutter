# iBoard Android 老机试点与回退

验收目标为 Android 8 及以上，覆盖 32 位和 64 位 ARM。本機測試包為 1.2.17+1。正式發佈前須核對現場版本，並選用高於現場最高 versionCode 的構建號。

1. 对每种现役 APK 记录包名、最高 versionCode 和签名。用 adb shell dumpsys package com.ismart.iboard.iboard_app 查版本，用 adb shell pm path com.ismart.iboard.iboard_app 定位 APK，拉取后用 apksigner verify --print-certs 检查证书。同时记录 Android API Level、CPU ABI 和可用存储。
2. 使用现场旧版相同的签名，并使用高于该批次所有设备的 versionCode。目前 Gradle 使用本机调试签名；如果现场证书不同，停止该批升级，勿卸载现场旧版。后端 versionNumber 和 buildNumber 必须与 APK 一致。
3. 用 flutter build apk --release --build-name=1.2.17 --build-number=<构建号> --target-platform=android-arm,android-arm64 构建单个 APK，用 aapt2 dump badging 检查包名、构建号、最低 API 和 ARM ABI，再用 apksigner verify --min-sdk-version 26 --print-certs 验签。
4. 在最慢的 Android 8 设备和一台较新设备，从现网旧版覆盖安装并核对设备和楼宇配置、轮播、打印及监控设置还在。旧版自更新失败时，在维护窗口手动覆盖安装同签名候选包；再用另一个更高构建号验证新的更新链路。
5. 验证断网启动、无缓存启动、弱网、低存储、损坏媒体、未授权或取消安装、支付打印连击和返回。混播至少 24 小时，观察崩溃、ANR、内存、掉帧和坏素材跳过情况，与同机旧版本对比。
6. 真机验收通过后小批试点；发现回归暂停分发。需要回退时，恢复上一版业务代码，用相同签名和更高构建号出包以保留配置。
