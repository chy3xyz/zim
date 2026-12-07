# Product identity (ZIM)

Canonical naming for the bundled Flutter client (`ui/zimapp`). Native product
identity is **ZIM**; the Dart package names follow the same scheme
(`zim_sdk`, `zim_common`, `zim_working_circle`, `zim_organization`).

## Identifier map

| Surface | Before (OpenIM demo) | After (ZIM) | File |
|---------|----------------------|-------------|------|
| App display name | `IM-FE` / OpenIM demo | `ZIM` | `android/app/src/main/AndroidManifest.xml`, `ios/Runner/Info.plist`, `macos/Runner/Configs/AppInfo.xcconfig`, `web/manifest.json`, `web/index.html` |
| Android `applicationId` | `io.openim.flutter.enterprise` | `com.zim.im` | `android/app/build.gradle` |
| Android `namespace` | `io.openim` | `com.zim.im` | `android/app/build.gradle` |
| Android launcher activity | `io.openim.MainActivity` | `com.zim.im.MainActivity` | `android/.../java/com/zim/im/MainActivity.java` |
| iOS bundle id | `io.openim.flutter.enterprise` | `com.zim.im` | `ios/Runner.xcodeproj/project.pbxproj` |
| iOS push extension id | `io.openim.flutter.enterprise.NotificationService` | `com.zim.im.NotificationService` | same |
| iOS executable name | `IM-FE` | `ZIM` | same + `Runner.xcscheme` |
| iOS app group | `group.cn.rentsoft.openim.flutter.rtc` | `group.com.zim.im` | `ios/Runner/Runner.entitlements`, `ios/NotificationService/NotificationService.entitlements` |
| macOS bundle id | `io.openim.flutter.openim` | `com.zim.im` | `macos/Runner/Configs/AppInfo.xcconfig`, `macos/Runner.xcodeproj/project.pbxproj` |
| macOS test host | `openim.app` | `ZIM.app` | `macos/Runner.xcodeproj/*` |
| Deep-link / QR scheme | `io.openim.app/addFriend/…`, `io.openim.app/joinGroup/…` | `zim://addFriend/…`, `zim://joinGroup/…` | `zim_common/lib/src/config.dart`, `AndroidManifest.xml`, `ios/Runner/Info.plist` |
| GitHub OAuth callback | `io.github.login://oauth/callback` | `io.github.login://oauth/callback` | `zim_common/lib/src/config.dart`, manifests, `lib/utils/auth/services/github_oauth_client.dart` |
| Google OAuth fallback | `com.example.zim.oauth` | `zim.oauth` (real builds inject `com.googleusercontent.apps.<id>`) | `android/app/build.gradle`, `ios/Runner/Info.plist` |
| Release script ids | `io.openim.flutter.enterprise`, `IM-FE` | `com.zim.im`, `ZIM` | `shell/gen_release.sh` |
| Firebase examples / docs | `io.openim.flutter.enterprise` | `com.zim.im` | `android/app/google-services.json.example`, `ios/Runner/GoogleService-Info.plist.example`, `docs/firebase-setup.md` |
| Dart package prefix | `openim_common`, `openim_working_circle`, `openim_organization` | `zim_common`, `zim_working_circle`, `zim_organization` | `melos.yaml`, every `pubspec.yaml`, all imports |
| SDK facade | `OpenIM` / `OpenIM.iMManager` | `Zim` / `Zim.iMManager` | `zim_sdk/lib/src/zim.dart`, all call sites |

## Migration note

The application id / bundle identifier changed, so the ZIM build is a
**different app** from any OpenIM-signed install:

- ZIM installs side by side with the old app; local storage (Hive/SQLite,
  login token) starts empty — users must sign in again.
- Push registrations are scoped to the package/bundle id: re-create the Firebase
  Android/iOS apps, the APNs topic (`com.zim.im`) and re-provision the
  Notification Service extension with `group.com.zim.im`.
- QR codes / deep links printed by the old build (`io.openim.app/...`) are not
  recognised; they must be regenerated as `zim://...`.
- `android/key.properties` signing is unchanged, but the old package name means
  Play/App Store listings are new entries.

## Intentional remaining `openim` references

| Where | Why it stays |
|-------|--------------|
| `name: openim` in `ui/zimapp/pubspec.yaml` (and `package:openim/...` imports of the app itself) | Name of the **application** package. Renaming it would rewrite every intra-app import for no product-visible gain; the app identity is carried by the bundle id, display name and bundle-level namespaces above. |
| `NOTICE.md` (root + `ui/zimapp`) | Apache-2.0 attribution for the upstream OpenIM demo. Must not be removed. |
| `zim_sdk/pubspec.yaml` description, comments in `zim_sdk` (`OpenIM \`content\` envelope`, `OpenIM incremental sync`, …) and README compatibility tables | Describe the wire/protocol contracts the server intentionally implements ("OpenIM-compatible"). |
| `docs/flutter-optimization-plan.md`, `docs/dependency-upgrade.md` and the `AGENTS.md` phase log | Historical records written against the old package names; they document what the code looked like at the time. |
