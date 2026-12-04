# Flutter dependency upgrade (December 2026)

Scope: `ui/zimapp` and its local path packages (`zim_sdk`, `openim_common`,
`openim_working_circle`, `openim_organization`).

Environment (unchanged, deliberately):

| Tool | Version |
|------|---------|
| Flutter | 3.35.7 (stable) |
| Dart | 3.9.2 |
| AGP | 8.9.1 |
| Kotlin | 2.1.0 |
| Gradle | 8.11.1 |
| compileSdk / minSdk / targetSdk | 36 / 29 / 33 |
| iOS deployment target | 13.0 |

The Flutter SDK was **not** upgraded. Packages whose latest release requires a
newer Dart/Flutter (3.10–3.13 / Flutter 3.38–3.47) are intentionally left
behind; see [Remaining outdated](#remaining-outdated-and-why).

---

## 1. Baseline (before)

Commands:

```bash
cd ui/zimapp
flutter pub get && flutter pub outdated
# repeated in zim_sdk, openim_common, openim_working_circle, openim_organization
```

Static checks / tests (before):

| Package | `flutter analyze` | `flutter test` |
|---------|-------------------|----------------|
| app (`ui/zimapp`) | 143 issues — 0 error / 46 warning / 97 info | 67 passed |
| `zim_sdk` | 36 issues — 0 error / 30 warning / 6 info | 71 passed, 1 skipped¹ |
| `openim_common` | 48 issues — 0 error / 48 info | 4 passed |
| `openim_working_circle` | 6 issues — 0 error / 6 info | no tests |
| `openim_organization` | 0 issues | no tests |

¹ `backend_integration_test.dart` skips when the zim backend is not listening
on `http://localhost:10000`.

Notable direct versions before the upgrade:

| Package | Before |
|---------|--------|
| `livekit_client` | 2.6.4 (pinned) |
| `firebase_core` / `firebase_messaging` | 3.15.2 / 15.2.10 (pinned) |
| `pin_code_fields` | 8.0.1 |
| `permission_handler` | 11.4.0 |
| `wechat_assets_picker` (git) | 10.0.0 @ `c09be4` |
| `syncfusion_flutter_*` | 31.2.18 |
| `audio_session` | 0.1.25 |
| `flutter_local_notifications` | 18.0.1 |
| `local_auth` | 2.3.0 |
| `file_picker` | 10.3.10 |
| `image_cropper` | 9.1.0 |
| `app_badge_plus` | 1.2.7 (exact pin) |
| `vibration` | 3.1.4 (exact pin) |
| `melos` | 6.3.3 |

`versions.yaml` was stale in several places (e.g. `livekit_client: 2.5.0+hotfix.3`,
`protobuf: ^4.2.0`, `device_info_plus: ^11.3.0`, `connectivity_plus: ^6.1.5`).
Running `tool/sync_versions.dart` would have *downgraded* those pubspecs, so the
file was reconciled as part of this change.

## 2. Strategy and batches

1. `flutter pub upgrade` (patch/minor inside existing constraints) in every
   package.
2. `flutter pub upgrade --major-versions` in the app, then in
   `openim_common`; coordinated root constraint bumps where a path package
   raised a shared dependency (a path package's constraints are part of the
   app's resolution).
3. After each batch: `flutter pub get` → `dart analyze` → `flutter test`.
4. Anything requiring a Flutter SDK bump, an AGP/Kotlin upgrade, or a full API
   rewrite was reverted/pinned instead of forced.

Batch 1 (`pub upgrade`) resolved: `wechat_assets_picker` 10.0.0 → 10.1.3 (git
HEAD) and its new transitive `video_player_media_kit` 2.0.0.

Batch 2 (`--major-versions`) produced the constraint changes below; two code
adaptations were required (`flutter_local_notifications` 20 and
`persistent_bottom_nav_bar_v2` 6), plus two follow-up API migrations
(`file_picker` 11, `local_auth` 3).

## 3. Upgraded packages

Constraint changes (28 across the five pubspecs):

| Package | Before | After | Where |
|---------|--------|-------|-------|
| `app_badge_plus` | 1.2.7 | ^1.4.0 | app |
| `audio_session` | ^0.1.25 | ^0.2.4 | app |
| `file_picker` | ^10.3.3 | ^11.0.3 | app + common |
| `flutter_appauth` | ^9.0.1 | ^11.0.0 | app |
| `flutter_launcher_icons` | ^0.13.1 | ^0.14.4 | app (dev) |
| `flutter_local_notifications` | ^18.0.1 | ^20.1.0 | app |
| `flutter_slidable` | ^3.1.2 | ^4.0.3 | app |
| `font_awesome_flutter` | ^10.9.1 | ^11.0.0 | app + common |
| `image_cropper` | ^9.1.0 | ^12.2.1 | app + common |
| `local_auth` | ^2.2.0 | ^3.0.1 | app + common |
| `melos` | ^6.3.3 | ^7.8.1 | app (dev) |
| `open_filex` | ^4.3.2 | ^5.0.0 | app + common |
| `package_info_plus` | ^8.3.1 | ^9.0.1 | app + common |
| `persistent_bottom_nav_bar_v2` | ^5.3.1 | ^6.5.0 | app |
| `vibration` | 3.1.4 | ^3.1.8 | app |
| `animate_do` | ^4.2.0 | ^5.1.0 | common + working_circle |
| `extended_text_field` | ^16.0.0 | ^17.0.0 | common |
| `image_gallery_saver_plus` | ^4.0.1 | ^5.1.1 | common |
| `syncfusion_flutter_core` | ^31.1.19 | ^35.1.43 | common |
| `syncfusion_flutter_sliders` | ^31.1.19 | ^35.1.43 | common |
| `flutter_lints` | ^5.0.0 | ^6.0.0 | zim_sdk (dev) |

Resolved-version changes in the app lockfile (34 packages), highlights:

| Package | Before | After |
|---------|--------|-------|
| `go_router` (transitive) | 15.1.3 | 17.2.3 |
| `wechat_assets_picker` (git) | 10.0.0 `c09be4` | 10.1.3 `893cc2` |
| `flutter_local_notifications` | 18.0.1 | 20.1.0 |
| `flutter_local_notifications_windows` | — | 2.0.1 (new) |
| `local_auth` / `_android` / `_darwin` | 2.3.0 / 1.0.56 / 1.6.1 | 3.0.1 / 2.0.8 / 2.0.1 |
| `image_cropper` / `_for_web` / `_platform_interface` | 9.1.0 / 6.1.0 / 7.2.0 | 12.2.1 / 7.0.0 / 8.0.0 |
| `syncfusion_flutter_core` / `_sliders` | 31.2.18 | 35.1.43 |
| `video_player_media_kit` | — | 2.0.0 (new, via wechat picker) |
| `wakelock_plus` | 1.3.3 | 1.4.0 |

`versions.yaml` now matches all four pubspecs — `dart run tool/sync_versions.dart`
reports “No changes” for every package.

### Deliberately kept

| Package | Version | Reason |
|---------|---------|--------|
| `livekit_client` | 2.6.4 (exact) | 2.6.5+ needs `meta ^1.17`; Flutter 3.35.7's `flutter_test` pins `meta 1.16.0`. Re-evaluate after the next Flutter upgrade. |
| `firebase_core` / `firebase_messaging` | 3.15.2 / 15.2.10 (exact) | Major jump (Android BoM 35, Firebase iOS SDK 13, Kotlin/AGP expectations). Firebase is an optional integration here (`google-services.json` not committed) and cannot be device-verified in this environment; deferred. |
| `pin_code_fields` | ^8.0.1 | 9.x/10.x replaced `PinCodeTextField`/`PinTheme`/`ErrorAnimationType` with the `MaterialPinField` headless API — a full rewrite of `verify_phone_view.dart`, not a dependency bump. |

## 4. Code adaptations

1. **`flutter_local_notifications` 20** — positional parameters became named in
   `initialize()` and `show()`.
   - `lib/core/controller/app_controller.dart`: `initialize(settings: ...)`,
     `show(id:, title:, body:, notificationDetails:, payload:)`.
   - `lib/utils/upgrade_manager.dart`: same for the progress notification.
2. **`persistent_bottom_nav_bar_v2` 6** — `navBarHeight` was removed from
   `PersistentTabView`; the height now belongs to the bar widget.
   - `lib/pages/home/home_view.dart`: `Style1BottomNavBar(height: 58, ...)`.
3. **`file_picker` 11** — `FilePicker` became a static utility class.
   - `lib/pages/chat/chat_send_logic.dart`: `FilePicker.pickFiles()` /
     `FilePicker.clearTemporaryFiles()` (was `FilePicker.platform.*`).
4. **`local_auth` 3** — `authenticate()` no longer accepts
   `AuthenticationOptions`, and throws `LocalAuthException` instead of returning
   `false`. `AndroidAuthMessages`/`IOSAuthMessages` only expose
   `signInHint` / `signInTitle` / `cancelButton` (plus
   `localizedFallbackTitle` on iOS).
   - `openim_common/lib/src/utils/utils.dart`: pass `biometricOnly: true`
     directly, trim the unsupported message fields, and catch
     `LocalAuthException` to keep the previous `bool` contract for the lock
     screen / biometric toggle call sites.

No other call-site changes were needed (`flutter_slidable` 4,
`audio_session` 0.2, `flutter_appauth` 11, `image_cropper` 12,
`image_gallery_saver_plus` 5, `syncfusion` 35, `font_awesome_flutter` 11,
`extended_text_field` 17 and `animate_do` 5 all compiled unchanged).

## 5. Platform / toolchain checks

| Requirement | Introduced by | Project value | Action |
|-------------|---------------|---------------|--------|
| compileSdk ≥ 35 | `flutter_local_notifications` 20, `flutter_appauth` 11 | 36 | none |
| AGP ≥ 8.6.0 | same | 8.9.1 | none |
| Java 17 | `flutter_local_notifications` 20, `app_badge_plus` 1.4 | 17 | none |
| `desugar_jdk_libs` ≥ 2.1.4 | `flutter_local_notifications` 20 | 2.0.4 | **bumped to 2.1.4** in `android/app/build.gradle` |
| Android minSdk ≥ 24 | `local_auth` 3 | 29 | none |
| Android minSdk 21 / 19 / 16 | `flutter_local_notifications`, `app_badge_plus`, `flutter_appauth` | 29 | none |
| iOS ≥ 13.0 | `local_auth` 3, `image_gallery_saver_plus` 5 | 13.0 | none |
| Flutter ≥ 3.35.0–3.35.6 | `local_auth` 3, `syncfusion` 35.1.43, `image_gallery_saver_plus` 5 | 3.35.7 | none (tight) |
| `FlutterFragmentActivity` | `local_auth` 3 | already used | none |

No AGP, Kotlin, Gradle, minSdk, compileSdk, targetSdk or iOS deployment-target
changes were needed. No Podfile change was made.

`audio_session` 0.2 changed the iOS default to `AUDIO_SESSION_MICROPHONE=0`
(the CocoaPods build flag now defaults off). This app only uses
`AudioSession.configure()` / `setActive()` and never calls
`getRecordPermission` / `requestRecordPermission`, so the default is safe. If
those APIs are used later, add
`'AUDIO_SESSION_MICROPHONE=1'` to `GCC_PREPROCESSOR_DEFINITIONS` in
`ios/Podfile`.

`wechat_assets_picker` 10.1.3 (git HEAD) now also pulls
`video_player_media_kit` + `media_kit_video`; the app already ships
`media_kit`/`media_kit_video` through `openim_common`, so this adds no new
toolchain requirement, but it does grow the media plugin set.

## 6. Verification (after)

All commands run from `ui/zimapp`:

```bash
for p in . zim_sdk openim_common openim_working_circle openim_organization; do
  (cd "$p" && flutter pub get)
done
flutter analyze --no-pub            # 0 errors
(cd zim_sdk && flutter analyze --no-pub)
(cd openim_common && flutter analyze --no-pub)
flutter test                        # app
(cd zim_sdk && flutter test)
(cd openim_common && flutter test)
flutter build bundle --debug        # full-app kernel compile
dart format --output=none --set-exit-if-changed <changed dart files>
```

Results:

| Check | Result |
|-------|--------|
| `flutter pub get` | exit 0 in all five packages |
| `flutter build bundle --debug` | exit 0 (whole app compiles, not just test-reachable code) |
| app analyze | 143 issues — **0 error** / 46 warning / 97 info (identical to baseline) |
| `zim_sdk` analyze | 36 issues — **0 error** / 30 warning / 6 info (identical) |
| `openim_common` analyze | 48 issues — **0 error** / 48 info (identical) |
| `openim_working_circle` analyze | 6 issues — **0 error** / 6 info (identical) |
| `openim_organization` analyze | 0 issues |
| app tests | **67 passed** |
| `zim_sdk` tests | **71 passed, 1 skipped** (backend E2E, needs localhost:10000) |
| `openim_common` tests | **4 passed** |
| `dart format --set-exit-if-changed` on changed files | 0 changed |

Warning/info locations are line-for-line identical to the baseline (diffed by
file + message), so the upgrade introduced no new lint findings.

Platform builds (`flutter build apk` / `flutter build ios`) were **not** run:
this machine has an incomplete Xcode install and no usable Java/Android
licence setup (`flutter doctor` fails both toolchains), so Gradle/CocoaPods
verification is deferred to a real build machine. `flutter build bundle
--debug` (the platform-independent kernel step) succeeds, which covers Dart
compilation of every library in the app.

CI note: the frontend `Analyze` step used `dart analyze --no-fatal-infos`,
a flag Dart 3.9 does not accept. `dart` exited 64 with a usage dump, `|| true`
swallowed it, and the error grep then passed on an empty report — the gate had
been passing without analyzing. It is now `dart analyze` (verified locally:
143 real findings, 0 errors, gate passes).

## 7. Remaining outdated and why

`flutter pub outdated` after the upgrade still reports newer *latest* versions.
They fall into four buckets.

### A. Blocked by the Flutter/Dart SDK pin (needs Dart 3.10–3.13 / Flutter 3.38–3.47)

| Package | Current | Latest | Requires |
|---------|---------|--------|----------|
| `lottie` | 3.3.3 | 3.8.2 | Dart 3.13 / Flutter 3.47 |
| `flutter_datetime_picker_plus` | 2.4.1 | 3.0.1 | Dart 3.13 / Flutter 3.47 |
| `flutter_slidable` | 4.0.3 | 5.2.0 | Dart 3.13 / Flutter 3.47 |
| `persistent_bottom_nav_bar_v2` | 6.5.0 | 7.0.0 | Dart 3.13 / Flutter 3.47 |
| `oauth2_client` | 4.3.3 | 5.0.0 | Dart 3.13 / Flutter 3.47 |
| `flutter_web_auth_2` | 5.1.0 | 6.1.0 | Dart 3.13 / Flutter 3.47 |
| `cupertino_icons` | 1.0.9 | 2.0.0 | Dart 3.12 |
| `synchronized` | 3.4.0 | 3.6.1+1 | Dart 3.12 |
| `sqflite_common_ffi_web` | 1.0.2 | 1.3.1 | Dart 3.12 |
| `flutter_local_notifications` | 20.1.0 | 23.0.4 | Dart 3.12 / Flutter 3.44 |
| `flutter_appauth` | 11.0.0 | 13.1.0 | Dart 3.12 / Flutter 3.44 |
| `image_picker` | 1.2.2 | 1.2.4 | Dart 3.11 / Flutter 3.41 |
| `flutter_map` | 8.3.2 | 8.4.0 | Dart 3.10 / Flutter 3.41 |
| `shared_preferences` | 2.5.5 | 2.5.6 | Dart 3.11 / Flutter 3.41 |
| `url_launcher` | 6.3.2 | 6.3.3 | Dart 3.11 / Flutter 3.41 |
| `vibration` | 3.1.8 | 3.2.1 | Dart 3.11 / Flutter 3.41 |
| `image_cropper` | 12.2.1 | 14.0.0 | Dart 3.11 / Flutter 3.47 |
| `map_launcher` | 4.6.0 | 7.0.0 | Dart 3.11 |
| `file_picker` | 11.0.3 | 13.4.1 | Dart 3.10 / Flutter 3.38 |
| `package_info_plus` | 9.0.1 | 10.2.2 | Dart 3.10 / Flutter 3.38.1 |
| `local_auth` | 3.0.1 | 3.0.2 | Dart 3.10 / Flutter 3.38 |
| `path_provider` | 2.1.5 | 2.1.6 | Dart 3.10 / Flutter 3.38 |
| `build_runner` | 2.4.13 | 2.17.1 | Dart 3.11 |

openim_common-only examples: `record` 6.2.1 → 7.2.0, `chewie` 1.13.1 → 1.18.1,
`video_player` 2.10.1 → 2.14.1, `qr_code_scanner_plus` 2.1.2 → 2.5.0,
`syncfusion_flutter_*` 35.1.43 → 35.2.15, `emoji_picker_flutter` 4.4.0 → 4.5.4,
`flutter_keyboard_visibility` 6.0.0 → 7.0.1, `flutter_picker_plus` 1.5.6 → 1.6.0
(all require Dart 3.11–3.13).

These all become available on the next Flutter SDK upgrade; no code changes are
expected to be structural (they are regular minor/major releases).

### B. `meta`-family pin (same class as `livekit_client`)

| Package | Current | Latest | Blocker |
|---------|---------|--------|---------|
| `livekit_client` | 2.6.4 | 2.14.0 | 2.6.5+ requires `meta ^1.17`; `flutter_test` on Flutter 3.35.7 pins `meta 1.16.0` |
| `flutter_native_splash` | 2.4.7 | 2.4.8 | 2.4.8 requires `meta ^1.18` |

### C. Blocked by other dependencies in the graph

| Package | Latest | Blocker |
|---------|--------|---------|
| `permission_handler` | 13.0.2 | `flutter_media_store 1.3.1` requires `^11.3.1` |
| `melos` | 8.10.2 | Conflicts with `flutter_launcher_icons 0.14` (`cli_util` ranges) |
| `connectivity_plus` | 7.3.2 | `file_picker` 11 needs `dbus ^0.7.11`; `connectivity_plus` 7.3.2 needs `dbus ^0.8.0` |
| `flutter_secure_storage` | 11.2.0 | `file_picker` 11 pins `win32 ^5.9.0`; storage 11 needs `win32 ^6.0.1` |
| `geolocator` | 14.1.2 | `geolocator_linux` needs `package_info_plus ^10`, which needs Dart 3.10 |

### D. Deferred major migrations (intentional)

| Package | Current | Latest | Why deferred |
|---------|---------|--------|--------------|
| `pin_code_fields` | 8.0.1 | 10.1.2 | 9.x+ is an API rewrite (`MaterialPinField`); requires an OTP UI migration + visual QA |
| `firebase_core` / `firebase_messaging` | 3.15.2 / 15.2.10 | 5.2.0 / 17.1.0 | Native SDK major bump (Android BoM 35, iOS SDK 13); optional integration, needs device build verification |

## 8. Rollback

Everything is contained in pubspecs, one Android Gradle line, five Dart files,
and the generated lockfiles. Full rollback:

```bash
cd ui/zimapp

git checkout -- \
  pubspec.yaml pubspec.lock versions.yaml \
  openim_common/pubspec.yaml openim_working_circle/pubspec.yaml \
  zim_sdk/pubspec.yaml zim_sdk/pubspec.lock \
  android/app/build.gradle \
  lib/core/controller/app_controller.dart \
  lib/utils/upgrade_manager.dart \
  lib/pages/home/home_view.dart \
  lib/pages/chat/chat_send_logic.dart \
  openim_common/lib/src/utils/utils.dart

for p in . zim_sdk openim_common openim_working_circle openim_organization; do
  (cd "$p" && flutter pub get)
done
```

Notes:

- `openim_common`, `openim_working_circle` and `openim_organization` do not
  track `pubspec.lock` (gitignored); `flutter pub get` regenerates them.
- `zim_sdk/pubspec.lock` **is** tracked and must be restored with the rest.
- If only one package misbehaves, revert its pubspec constraint and run
  `flutter pub get`; for shared packages (`file_picker`, `image_cropper`,
  `local_auth`, `open_filex`, `package_info_plus`, `font_awesome_flutter`,
  `animate_do`) revert **both** the app and `openim_common`/
  `openim_working_circle` entries together.
- The `desugar_jdk_libs` 2.0.4 line can be restored on its own if
  `flutter_local_notifications` is rolled back.

## 9. Follow-ups

1. Re-run `flutter pub upgrade --major-versions` after the next Flutter SDK
   upgrade (3.38+/3.41+ unlocks most of bucket A, and `livekit_client` once
   `meta` moves past 1.16).
2. Migrate `verify_phone` to `pin_code_fields` 9.x `MaterialPinField`, then
   unpin.
3. Device-verify `file_picker` 11 (Android SAF + desktop), `image_cropper` 12
   (UCrop), `local_auth` 3 (biometric prompt strings) and
   `flutter_local_notifications` 20 (notification channels) on a real
   Android/iOS build — CI only covers analyzer + unit tests.
4. Pin the `wechat_assets_picker` git dependency to the current commit
   (`893cc2d8`) to make builds reproducible; it currently tracks HEAD.
5. Consider `firebase_core` 5 / `firebase_messaging` 17 together with the next
   device-build cycle (Android minSdk 24 is already satisfied).
