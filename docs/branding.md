# Product identity (ZIM)

Canonical naming for the bundled Flutter client (`ui/zimapp`). Native product
identity is **ZIM**; the Dart package names are **not** part of this scheme.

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
| Deep-link / QR scheme | `io.openim.app/addFriend/…`, `io.openim.app/joinGroup/…` | `zim://addFriend/…`, `zim://joinGroup/…` | `openim_common/lib/src/config.dart`, `AndroidManifest.xml`, `ios/Runner/Info.plist` |
| GitHub OAuth callback | `io.github.login://oauth/callback` | `zim.github://oauth/callback` | `openim_common/lib/src/config.dart`, manifests, `lib/utils/auth/services/github_oauth_client.dart` |
| Google OAuth fallback | `com.example.zim.oauth` | `zim.oauth` (real builds inject `com.googleusercontent.apps.<id>`) | `android/app/build.gradle`, `ios/Runner/Info.plist` |
| Release script ids | `io.openim.flutter.enterprise`, `IM-FE` | `com.zim.im`, `ZIM` | `shell/gen_release.sh` |
| Firebase examples / docs | `io.openim.flutter.enterprise` | `com.zim.im` | `android/app/google-services.json.example`, `ios/Runner/GoogleService-Info.plist.example`, `docs/firebase-setup.md` |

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
| `ui/zimapp/flutter_openim_sdk/` | Vendored upstream OpenIM native-binding package (Apache-2.0). Replaced by `zim_sdk` in the dependency graph but kept for reference; renaming it would break its own plugin registration and podspec. |
| `package:openim_common`, `openim_organization`, `openim_working_circle`, `melos.yaml` | Dart/pub package and workspace names. Renaming means rewriting every import across four packages (explicitly out of scope). |
| `class OpenIM` / `OpenIM.iMManager` (`zim_sdk`, all call sites) | Public SDK facade that mirrors the OpenIM Flutter API so existing client code keeps working. Renaming is an API break, not a rebrand. |
| `docs.openim.io` (`Config.discoverPageUrl` default) | Upstream OpenIM wire-protocol documentation — the closest public doc for this OpenIM-compatible server; overridable with `--dart-define=DISCOVER_PAGE_URL`. |
| `NOTICE.md` | Apache-2.0 attribution for the upstream demo. Must not be removed. |
| Comments in `zim_sdk` (`OpenIM \`content\` envelope`, `OpenIM incremental sync`, …) and README compatibility tables | Describe the wire/protocol contracts the server intentionally implements. |
| `-keep class io.openim.**` in `proguard-rules.pro` | Keep rules for the optional vendored native SDK, inert in the current `zim_sdk` build. |
