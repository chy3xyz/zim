### zimapp

The bundled Flutter client for the zim server in this repository. Point it at
the zim HTTP API (`http://<host>:10000`) and WebSocket (`ws://<host>:10001`) —
not the multi-service OpenIM ports. The [`zim_sdk`](zim_sdk) package is a
pure-Dart SDK for zim; see the root [README](../../README.md),
[QUICKSTART.md](QUICKSTART.md) and
[docs/flutter-feature-map.md](../../docs/flutter-feature-map.md). The admin
console lives in [`../admin`](../admin).

#### Product identity (ZIM)

| Surface | Value |
|---------|-------|
| Display name | `ZIM` (`AndroidManifest.xml`, `Info.plist`, `AppInfo.xcconfig`, `web/`) |
| Android `applicationId` / `namespace` | `com.zim.im` |
| MainActivity package | `com.zim.im.MainActivity` |
| iOS / macOS bundle identifier | `com.zim.im` (push extension: `com.zim.im.NotificationService`) |
| iOS app group | `group.com.zim.im` |
| Dart app package | `zimapp` (`pubspec.yaml` `name:`; self-imports use `package:zimapp/...`) |
| URL scheme | `zim://` (`zim://addFriend/<userID>`, `zim://joinGroup/<groupID>`) |
| GitHub OAuth callback | `io.github.login://oauth/callback` |
| Google OAuth fallback | `zim.oauth://oauth2redirect` (real builds inject the Google reverse client id via `GOOGLE_ANDROID_CLIENT_ID` / `GOOGLE_IOS_CLIENT_ID`) |

Dart packages follow the ZIM prefix (`zimapp` for the application,
`zim_sdk`, `zim_common`, `zim_organization`, `zim_working_circle`) and the SDK
entry point is
`Zim` / `Zim.iMManager` (`zim_sdk/lib/src/zim.dart`). The canonical map is
[`docs/branding.md`](../../docs/branding.md).

> **Migration note.** The app used to ship as `io.openim.flutter.enterprise`
> (Android) / `io.openim.flutter.openim` (macOS) with the
> `group.cn.rentsoft.openim.flutter.rtc` app group and the
> `io.openim.app/addFriend/...` QR prefix. Changing the application id
> and bundle id makes the ZIM build a **different app** from an old OpenIM-signed
> install: it installs side by side, starts with empty local data, and needs a
> fresh login. Re-create the Firebase Android/iOS apps (package/bundle
> `com.zim.im`) and the APNs topic, and re-provision the notification-service
> extension with `group.com.zim.im`. QR codes printed by the old build
> (`io.openim.app/...`) are not recognised by `zim://...` parsing.

### 当前项目运行环境：flutter stable 3.32+（CI 使用 3.35.7），XCode: 26.1.1, Android Studio: Koala | 2024.1.1 Patch, JDK: 17

### 源码使用

#### 拿到代码后，执行以下脚本，主要是更新依赖，添加namespace等

```dart
  cd shell/
  ./flutter_pub_get.sh
```

##### 1，替换 app icon

- ###### 将你的应用的icon设计图放到launcher_icon文件夹中，命名为app-icon.png

- ###### 执行命令:

```dart
  flutter pub run flutter_launcher_icons:main
```

##### 2， 替换 app 的名称

- ###### Android：修改 android/app/src/main/AndroidManifest.xml 文件里 android:label 的值

```xml
  <application
    android:icon="@mipmap/ic_launcher"
    android:label="您的应用名"
    android:requestLegacyExternalStorage="true"
    android:usesCleartextTraffic="true"
    tools:replace="android:label">
</application>
```
- ###### ios：用xcode打开工程修改应用名

##### 3，配置服务器地址

首次启动会进入 **Server Config** 页；之后在登录页双击 logo 可再次打开。填写
服务器地址后，App/API 地址使用 `http://<host>:10000`，WebSocket 地址使用
`ws://<host>:10001`。默认值见 `zim_common/lib/src/config.dart`，也支持直接修改
默认值后再出包。详见 [QUICKSTART.md](QUICKSTART.md)。

##### 3.1，可选：第三方登录（Google / GitHub）

客户端 ID 不写入仓库，构建时通过 `--dart-define` 注入：

```bash
flutter run \
  --dart-define=GOOGLE_ANDROID_CLIENT_ID=... \
  --dart-define=GOOGLE_IOS_CLIENT_ID=... \
  --dart-define=GITHUB_CLIENT_ID=...
```

未配置时登录页隐藏第三方登录入口（不会崩溃）；Google 还需同步修改
`android/app/build.gradle` 的 `appAuthRedirectScheme` 与 `ios/Runner/Info.plist`
的 `CFBundleURLSchemes`（仓库内为非功能占位值）。

##### 3.2，可选：Firebase/FCM 与蒲公英更新检测

两者默认关闭，仓库不包含任何上游演示项目的 Firebase/Pgyer 凭据。
需要推送或应用内更新时，按 [docs/firebase-setup.md](docs/firebase-setup.md)
放置 `google-services.json` / `GoogleService-Info.plist`，或通过
`--dart-define` 注入 Firebase / Pgyer 配置。未配置时应用正常运行，FCM
与更新检查为 no-op。

##### 4，连接并选择真机

##### 5，执行  melos pub_get

##### 6，执行 flutter run

##### 7, 打包
  1. 根目录依次执行以下命令：
      - flutter clean
      - melos pub_get
  2. 打包Android执行命令:
      - flutter build apk
  4. 打包iOS依次执行以下命令:
      - cd ios
      - rm -f Podfile.lock
      - rm -rf Pods
      - pod repo update
      - pod install
      - flutter build ipa

### Issues

##### 1，支持哪些平台？

答：因为sdk的原因demo目前只能运行在android跟ios设备上，如果要尝试桌面，请参考[desktop+mobile](https://github.com/std-s/open_im_sdk)

##### 2，android安装包debug可以运行但release启动白屏？

答：flutter的release包默认是开启了混淆，可以使用命令：flutter build release --no -shrink，如果此命令无效可如下操作

在android/app/build.gradle配置的release配置加入以下配置

```
release {
    minifyEnabled false
    useProguard false
    shrinkResources false
}
```

##### 3，代码必须混淆怎么办？

答：在混淆规则里加入以下规则

```
-keep class com.zim.im.**{*;}
-keep class open_im_sdk.**{*;}
-keep class open_im_sdk_callback.**{*;}
```

##### 4，android安装包不能安装在模拟器上？

答：因为Demo去掉了某些cpu架构，如果你想运行在模拟器上请按以下方式：

在android/build.gradle配置加入

```
ndk {
    abiFilters "arm64-v8a", "armeabi-v7a", "armeabi", "x86", "x86_64"
}
```

##### 5，ios构建release包报错

答：请将cpu架构设置为arm64，然后依次如下操作

- flutter clean
- flutter pub get
- cd ios
- rm -f Podfile.lock
- rm -rf Pods
- pod update
- flutter build ipa / Archive

![ios cpu](https://user-images.githubusercontent.com/7018230/155913400-6231329a-aee9-4082-8d24-a25baad55261.png)

##### 6，ios运行的最低版本号？

答：13.0
```
