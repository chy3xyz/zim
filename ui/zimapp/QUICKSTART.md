# zimapp Quickstart

`zimapp` is the bundled Flutter client for the **zim** server in this
repository. It talks to zim through the pure-Dart [`zim_sdk`](zim_sdk) package:

| Service | Default address |
|---------|-----------------|
| HTTP API | `http://<host>:10000` |
| WebSocket | `ws://<host>:10001` |

This is not the multi-service OpenIM deployment: HTTP and WebSocket are served
by one process, with no separate auth/chat/robot ports. The backend also serves
`/health`, `/ready` and `/metrics` from the same HTTP listener.

## 1. Start the zim backend

From the repository root:

```bash
cd src
zig build
./zig-out/bin/zim        # HTTP :10000, WebSocket :10001
# or: zig build run
```

Verify it is up:

```bash
curl -fsS http://localhost:10000/health
```

The server needs PostgreSQL. It applies `migrations/` automatically at startup;
connection settings live in [`config/config.yaml`](../../config/config.yaml)
(`[database]`, `[gateway]`, `[jwt]`, ...). Environment variables can be expanded
with `${VAR}` / `${?VAR}`, and `ZIM_CONFIG` selects another config file.

Docker alternative (PostgreSQL + zim):

```bash
export POSTGRES_PASSWORD=... ZIM_JWT_SECRET=... ZIM_METRICS_TOKEN=...
docker compose up -d --build
curl -fsS http://localhost:10000/ready
```

The admin console in [`../admin`](../admin) is a separate web app; it is not
required to use zimapp.

## 2. Install Flutter dependencies

```bash
cd ui/zimapp
flutter pub get
```

The workspace contains local packages (`zim_common`, `zim_sdk`, ...). Use the
Flutter version pinned by CI (3.35.x, Dart 3.6+).

The native identity is **ZIM**: Android/iOS/macOS id `com.zim.im`, display name
`ZIM`, URL scheme `zim://`, iOS app group `group.com.zim.im`. Those values are
compiled into the native projects, so a build from an older checkout (which used
`io.openim.flutter.enterprise`) is a different app — see the migration note in
[README.md](README.md#product-identity-zim).

## 3. Point the app at your server

There are two supported paths:

1. **First launch** — when no server config is stored, the splash screen opens
   the **Server Config** page automatically.
2. **Later** — double-tap the logo on the login page to reopen the same page.

On the Server Config page:

| Field | Value |
|-------|-------|
| Server Address | host name or IP, e.g. `192.168.1.10`, `localhost`, `10.0.2.2` |
| App Address | `http://<host>:10000` |
| SDK API Address | `http://<host>:10000` |
| SDK WS Address | `ws://<host>:10001` |

Pressing **Save** persists the values, re-initialises the SDK, clears the login
certificate and returns to the login page.

Host to use:

- **Android emulator**: `10.0.2.2` (the emulator's alias for the host machine)
- **iOS simulator / desktop / web**: `localhost` or `127.0.0.1`
- **Physical device**: the host machine's LAN IP, reachable from the phone

The compiled-in defaults live in
[`zim_common/lib/src/config.dart`](zim_common/lib/src/config.dart)
(`_defaultHost`, `imApiUrl`, `imWsUrl`). Values saved from the Server Config page
(`DataSp.getServerConfig()`) take precedence. Change the defaults if you ship an
app that should connect to a fixed deployment, otherwise leave them and use the
config page. `--dart-define=ZIM_SERVER_HOST=<host-or-url>` overrides the
compiled-in host without editing source (a bare host or a full URL such as
`http://10.0.2.2:10000` both work); `--dart-define=ZIM_WS_HOST=ws://...`
overrides the WebSocket URL.

## 4. Register and log in

1. Open the app and complete the Server Config page if it appears.
2. On the login page use the **Phone**, **Email** or **Account** tab.
3. Tap **Register now** to create a user (normal users are stored in
   PostgreSQL by zim; the only seeded account is the admin-console user).
4. Log in with the same credentials. zim returns an IM token, and the app opens
   the WebSocket connection to `ws://<host>:10001`.

The admin account used by the admin console is seeded separately by the backend
from the `[jwt] secret`; it is not needed for normal app login.

## 5. Optional build-time integrations

All optional integrations are **disabled by default** and fail open: no
credential means no network call and no disabled button.

| Integration | Build-time setting |
|-------------|--------------------|
| Google login | `--dart-define=GOOGLE_ANDROID_CLIENT_ID=<reverse-client-id>` and/or `--dart-define=GOOGLE_IOS_CLIENT_ID=<reverse-client-id>` |
| GitHub login | `--dart-define=GITHUB_CLIENT_ID=<github-oauth-app-id>` (optionally `GITHUB_OAUTH_SCHEME`) |
| Location picker (AMap) | `--dart-define=AMAP_WEB_KEY=... --dart-define=AMAP_WEB_SERVER_KEY=...` |
| Firebase / FCM | see [docs/firebase-setup.md](docs/firebase-setup.md) |
| Pgyer update check | see [docs/firebase-setup.md](docs/firebase-setup.md) |

Example:

```bash
flutter run \
  --dart-define=GOOGLE_ANDROID_CLIENT_ID=1234567890-abc.apps.googleusercontent.com \
  --dart-define=GITHUB_CLIENT_ID=Iv1.abcdef123456
```

When no OAuth client ID is present the third-party section is hidden on the
login page; if a login is attempted programmatically the UI shows a clear
"not configured" message instead of crashing. Google login additionally needs
the matching redirect scheme in `android/app/build.gradle`
(`GOOGLE_ANDROID_CLIENT_ID` environment variable or
`google.android.clientId` in `android/local.properties`) and in
`ios/Runner/Info.plist` (`CFBundleURLSchemes`). The checked-in values are
non-functional placeholders — replace them with your own.

## 6. Run and verify

```bash
flutter devices
flutter run
```

Static checks and unit/widget tests:

```bash
cd ui/zimapp
flutter analyze          # 0 errors gate in CI
flutter test
```

The SDK has its own tests:

```bash
cd ui/zimapp/zim_sdk
flutter test
```

`zim_sdk/test/backend_integration_test.dart` exercises the real HTTP + WS path
(register → login → friend → send → conversation sync → read receipt) and skips
cleanly when the backend is not running. Start zim first to run it:

```bash
flutter test test/backend_integration_test.dart
```

## 7. Release builds

Android release signing is **not** checked into the repository. Copy
`android/key.properties.example` to `android/key.properties`, point `storeFile`
at your own keystore, and set the passwords. Without that file, release builds
fall back to the debug key (local testing only; never publish such an artifact).

```bash
flutter build apk --release
# iOS: open ios/Runner.xcworkspace, configure signing, then:
flutter build ipa --release
```

## Troubleshooting

- **Connection refused / timeout** — check `curl http://<host>:10000/health`
  from the same network as the device, and make sure `10000` and `10001` are
  reachable (firewall / security group). On an Android emulator use `10.0.2.2`,
  not `localhost`.
- **`address already in use` or reset connections** — a stale zim process may
  still own the port. Stop it (`pkill -f zig-out/bin/zim`) before starting a new
  one; SO_REUSEPORT can otherwise route new connections to the old process.
- **401 after switching servers** — the saved token belongs to the previous
  deployment. Saving the Server Config page clears it; log in again.
- **Third-party buttons missing** — no OAuth client ID was injected. Rebuild
  with the `--dart-define` values above.
- **Location button says "not configured"** — set `AMAP_WEB_KEY` and
  `AMAP_WEB_SERVER_KEY`, or enter them through `DataSp` before using the map.
- **HTTP works, WebSocket does not** — some proxies terminate plain `ws://`.
  Put zim behind TLS (see [`deploy/nginx/zim.conf`](../../deploy/nginx/zim.conf))
  and use `wss://` on the Server Config page.
