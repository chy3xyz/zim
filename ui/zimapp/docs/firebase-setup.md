# Firebase / FCM and Pgyer setup (optional integrations)

The Flutter client (`ui/zimapp`) runs **without** Firebase/FCM and without
Pgyer. Both integrations are opt-in and are configured per deployment; no
OpenIM demo credentials are committed to this repository.

> The previously committed OpenIM demo Pgyer/Firebase credentials were public:
> treat them as compromised and rotate/disable them in the Pgyer and Firebase
> consoles even if you do not use these integrations.

| Integration | Default (no config) | Configured |
|---|---|---|
| Firebase / FCM | Disabled. No `Firebase.initializeApp`, no permission prompt, no FCM token registration. App, login and WebSocket messaging work normally. | FCM token is fetched on login, refreshed on rotation and deleted on logout. |
| Pgyer update check | Disabled. `Apis.checkUpgradeV2()` returns `null` immediately (no network call); callers treat it as "no update". | `GET /apiv2/app/check` is called with the injected keys and the upgrade dialog can appear. |
| Google login | Works independently of Firebase (uses OAuth client IDs in `openim_common/lib/src/config.dart` + `flutter_appauth`). | – |

`DefaultFirebaseOptions.isConfigured` / `Apis.pgyerConfigured` are the single
source of truth for the two switches.

## Files that must stay out of git

`.gitignore` already ignores these; only the `.example` templates are tracked.

| Local file (never commit) | Template |
|---|---|
| `android/app/google-services.json` | `android/app/google-services.json.example` |
| `ios/Runner/GoogleService-Info.plist` | `ios/Runner/GoogleService-Info.plist.example` |
| `firebase.json` (FlutterFire CLI config) | `firebase.json.example` |
| `openim_common/lib/src/controller/firebase_options.dart` local edits | committed stub, see below |

If a real file was previously tracked in your clone, remove it from the index
once (the local file is kept):

```bash
git rm --cached android/app/google-services.json \
               ios/Runner/GoogleService-Info.plist \
               firebase.json
```

## Pgyer (in-app update check)

Create the app in Pgyer and copy the **API key** (account-level upload/check
key) and the **app key** (per-app key). Inject them at build time:

```bash
flutter build apk --release \
  --dart-define=PGYER_API_KEY=<api-key> \
  --dart-define=PGYER_APP_KEY=<app-key>
```

CI should read them from secrets. `shell/gen_release.sh` forwards
`PGYER_API_KEY` / `PGYER_APP_KEY` from the environment as the same
`--dart-define` values and skips the Pgyer upload when the API key is absent.

Behavior without the keys: update checks are a local no-op (no HTTP request);
the "check for updates" UI reports "already latest".

## Firebase / FCM

### 1. Create the Firebase project

1. <https://console.firebase.google.com/> → **Add project**.
2. Add an **Android app** with package name `io.openim.flutter.enterprise`
   (or your `applicationId` from `android/app/build.gradle`).
3. Add an **iOS app** with bundle ID `io.openim.flutter.enterprise`
   (or your `PRODUCT_BUNDLE_IDENTIFIER`).

### 2. Android client config

Download `google-services.json` → `android/app/google-services.json`.

`android/app/build.gradle` applies `com.google.gms.google-services` **only
when that file exists**, so debug builds without Firebase keep working. If the
file is missing you will see
`google-services.json not found: Firebase Messaging disabled for this build.`

### 3. iOS client config

Download `GoogleService-Info.plist` → `ios/Runner/GoogleService-Info.plist`.

The Xcode project no longer references the plist, so builds succeed when the
file is absent. Two supported ways to use it:

- **Dart options (recommended here):** leave the plist out of the Xcode target
  and inject the values via `--dart-define` (below). `AppDelegate.swift`
  configures Firebase natively only when the plist happens to be bundled.
- **Native plist:** in Xcode, add the plist to the **Runner** target
  ("Copy Bundle Resources") manually. This local change is not committed.

### 4. FCM values for the Dart client

Either pass `--dart-define` values at build/run time:

```bash
flutter run \
  --dart-define=FIREBASE_API_KEY=<api-key> \
  --dart-define=FIREBASE_ANDROID_APP_ID=1:<sender>:android:<hash> \
  --dart-define=FIREBASE_IOS_APP_ID=1:<sender>:ios:<hash> \
  --dart-define=FIREBASE_MESSAGING_SENDER_ID=<sender-id> \
  --dart-define=FIREBASE_PROJECT_ID=<project-id> \
  --dart-define=FIREBASE_STORAGE_BUCKET=<project-id>.firebasestorage.app \
  --dart-define=FIREBASE_IOS_BUNDLE_ID=<ios-bundle-id>
```

Supported defines (all optional; a platform is enabled only when its API key,
app ID, sender ID and project ID are all non-empty):

| Define | Notes |
|---|---|
| `FIREBASE_API_KEY` | Shared fallback for both platforms. |
| `FIREBASE_ANDROID_API_KEY` | Overrides `FIREBASE_API_KEY` on Android. |
| `FIREBASE_IOS_API_KEY` | Overrides `FIREBASE_API_KEY` on iOS. |
| `FIREBASE_ANDROID_APP_ID` | Required on Android. |
| `FIREBASE_IOS_APP_ID` | Required on iOS. |
| `FIREBASE_MESSAGING_SENDER_ID` | Required on both. |
| `FIREBASE_PROJECT_ID` | Required on both. |
| `FIREBASE_STORAGE_BUCKET` | Optional. |
| `FIREBASE_IOS_BUNDLE_ID` | Optional; defaults to the app's bundle ID. |

> **Do not overwrite `openim_common/lib/src/controller/firebase_options.dart`
> with FlutterFire CLI output** unless you also keep the `isConfigured` /
> `currentPlatform` API. The committed stub is the stable integration point;
> prefer `--dart-define`, or copy the generated values into the constants in
> that file locally (it is ignored by git, and can be marked
> `git update-index --skip-worktree`).

With values present, `FCMPushService` initializes Firebase, requests
notification permission, registers/refreshes the FCM token through
`/third/fcm_update_token` (via `OpenIM.iMManager.updateFcmToken`) and deletes
the token on logout — unchanged from the previously hardcoded setup.

Without values, `FCMPushService.initialize()` logs once and returns; login,
logout and badge calls are silent no-ops. Nothing touches Firebase, Google
Play Services or platform channels.

### 5. Backend FCM service account

The Zig backend can deliver pushes directly over FCM HTTP v1 (see
`src/modules/push/vendor.zig`). In Firebase console:
**Project settings → Service accounts → Generate new private key**. Store the
JSON outside the repository (mounted secret or env var) and configure the
backend (`config/config.yaml` `[push]`):

```ini
[push]
# Path to the service-account JSON (preferred) or a single-line JSON document.
fcm_service_account_json: "/run/secrets/fcm-service-account.json"
fcm_project_id: "<project-id>"
```

`deploy/config/docker.yaml` maps these to
`ZIM_FCM_SERVICE_ACCOUNT_JSON` / `ZIM_FCM_PROJECT_ID`. Never commit the
service-account JSON: it is a real server secret (unlike the client API key).

### 6. APNs key (iOS push)

1. Apple Developer portal → **Certificates, Identifiers & Profiles → Keys** →
   create an **APNs** key, download the `.p8` (one-time download).
2. Firebase console → **Project settings → Cloud Messaging → Apple app
   configuration** → upload the `.p8` with its Key ID and your Team ID.
3. For the backend's direct APNs path, configure:

```ini
[push]
apns_key_path: "/run/secrets/AuthKey_XXXXXXXXXX.p8"
apns_key_id: "XXXXXXXXXX"
apns_team_id: "YYYYYYYYYY"
apns_topic: "io.openim.flutter.enterprise"
apns_use_sandbox: false
```

Use `apns_use_sandbox: true` for development builds signed with a sandbox
APNs environment.

## Google login

Google login uses `flutter_appauth` + OAuth client IDs, **not** the Firebase
config files. It keeps working when Firebase is disabled. To configure it:

- Google Cloud console → **APIs & Services → Credentials** → OAuth client IDs
  for Android and iOS.
- Inject the IDs at build time (empty values disable Google login; the login
  page then hides the third-party buttons):

  ```bash
  flutter run \
    --dart-define=GOOGLE_ANDROID_CLIENT_ID=<reverse-client-id> \
    --dart-define=GOOGLE_IOS_CLIENT_ID=<reverse-client-id>
  ```

- Android: provide the same client ID to Gradle via the
  `GOOGLE_ANDROID_CLIENT_ID` environment variable or
  `google.android.clientId` in `android/local.properties`. The
  `appAuthRedirectScheme` manifest placeholder is derived from it.
- iOS: replace the placeholder `CFBundleURLSchemes` entry in
  `ios/Runner/Info.plist` with
  `com.googleusercontent.apps.<your-ios-client-id>`.

If you later switch Google login to the Firebase Auth plugin, the Firebase
setup above becomes a prerequisite.

## Verification

```bash
cd ui/zimapp
flutter pub get
flutter analyze          # 0 errors
flutter test             # includes optional-integration tests
```

`test/config/optional_integrations_test.dart` asserts the disabled paths:
Pgyer returns `null` without a network call, and FCM initialization/login are
no-ops when `DefaultFirebaseOptions.isConfigured` is false.
