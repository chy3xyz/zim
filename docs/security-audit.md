# Security audit

Date: 2026-12-04 · Scope: backend (`src/`), deploy assets (`deploy/`, Docker),
operations scripts, admin UI dependency tree. This is a **code and
configuration review**, not an external penetration test.

## 1. Method and evidence

| Activity | Result |
|----------|--------|
| Static review of auth/authz, RTC, admin, WS, webhooks, SQL | findings below |
| `grep` inventory of silent error handling | 95 `catch {}` in `src/modules` (excluding tests) |
| Dependency audit `pnpm audit --prod` in `ui/admin` (registry.npmjs.org) | **0 vulnerabilities** over 238 prod deps (was 2 high, 5 moderate, 1 low before the override bump) |
| `gitleaks detect` (v8, docker, `.gitleaks.toml`) | **11 findings** (frontend keys; build artifacts excluded) |
| `trivy fs` (vuln + misconfig, HIGH/CRITICAL) | **0 findings** (was 6 high: 2 dependency, 2 k8s, 2 Dockerfile) |
| `semgrep` | not installed in the sandbox; wrapper added |
| Shell syntax `bash -n` on ops scripts | pass (recorded in §8) |
| `zig build test` | runs unchanged; see final report |
| External penetration test / red team | **not performed** |

Severity is impact × exploitability for a production deployment. RTC findings
require the RTC endpoints to be enabled/reachable; the admin UI CVEs only
affect the admin bundle, not the Zig server.

## 2. Findings

### H-1 — RTC endpoints trust a user ID from the request body

Severity: **High** (when RTC is enabled) · Status: **fixed (backend)**

> **Remediation implemented (2026-12-04):** every RTC handler now resolves the
> actor with `helpers.getAuthenticatedUserID` (`resolveActor` rejects a
> mismatching body `userID`/`oldHostUserID` with 10005). Close/transfer/
> set_layout/record require host (`requireHost`); signal requires host or
> participant (`isRoomParticipant`); join/leave and the SFU token use the token
> identity. `create` also derives the host from the token. Signalling payloads
> are JSON-serialized instead of interpolated. Contract test:
> `handler contract: rtc body identity is never trusted` (non-host close/
> transfer/layout/record, non-participant signal, body spoofing, join/leave).

`src/modules/gateway/handlers/rtc.zig` has both good and incomplete identity
checks:

| Endpoint | Identity source | Effective check |
|----------|-----------------|-----------------|
| kick / mute / unmute / video on/off | token (`requireHost`) | host only ✅ |
| cancel | token + host check in persistence | host only ✅ |
| reject | token, must equal body `userID` | self only ✅ |
| accept | token, must equal body `userID` (current working tree) | self only ✅ |
| **close** | body `userID` passed to `closeMeeting` | compares to `host_user_id`, but the attacker supplies the host's ID ❌ |
| **transfer_host** | body `oldHostUserID` | SQL `WHERE host_user_id = $old`, but any token may claim to be the old host ❌ |
| **signal** | body `userID`, no participant check | any valid token can signal all participants, spoofing `fromUserID` ❌ |
| **join / leave** | body `userID` | can join/leave as another user; join mints an SFU token for that body identity ❌ |
| set_layout / record start / stop | no host check | any valid token can change layout or control recording ❌ |

Impact: an authenticated user who knows a `roomID` and host user ID (both are
routinely visible in call UIs) can close or hijack a meeting, inject signalling,
or start/stop recording. This is an authorization gap, not a transport issue.

Remediation (backend, not done here per ops-only scope):

1. Resolve `caller = helpers.getAuthenticatedUserID(ctx)` in every RTC handler.
2. Reject when a body `userID`/`oldHostUserID` is present and differs from the
   caller (the pattern already used by invite/reject/cancel).
3. Use `caller` for `closeMeeting`, `transferHost`, `addParticipant`,
   `removeParticipant`, and `sfuToken`; never accept it from the body.
4. For `signal`, require the caller to be a participant of the room.
5. For `set_layout`/record, require host via `requireHost`.
6. Add negative tests: non-host close/transfer/record returns forbidden;
   non-participant signal is rejected.

> The Phase 84/87 work correctly moved host checks into SQL and added
> `requireHost` to kick/mute/video/cancel. The current working tree also binds
> accept/reject to the token identity. The remaining handlers above still use
> body identity.

### H-2 — Shipped default secrets can pass the "strong secret" gate

Severity: **High if deployed unchanged** · Status: **fixed in code / rotation is ops**

> **Remediation implemented (2026-12-04):** `config.isWeakJwtSecret` rejects
> every shipped value (`zim-local-admin-2026-7f3c9a2e4b1d`, `zim-secret`,
> `zim-secret-change-in-production`, `change-me-in-production`) and the whole
> `zim-*` namespace; the repository local-dev secret was rotated. New
> `config.isWeakObjectStorageSecret` flags the shipped `zim` / `zim-secret`
> bucket credentials when `require_strong_secret = true` (startup warns with a
> clear event). `deploy/config/docker.yaml` and `deploy/k8s/zim.yaml` now read
> bucket credentials from `ZIM_S3_ACCESS_KEY` / `ZIM_S3_SECRET_KEY` instead of
> hardcoded values. Unit test: `security: weak JWT + object-storage secret
> predicates`. Operators must still rotate live secrets and keep
> `ZIM_JWT_SECRET` different from the admin credential (M-5).

- `config/config.yaml` sets `[jwt] secret: "zim-local-admin-2026-7f3c9a2e4b1d"`.
  `require_strong_secret: true` rejects only a short list and secrets < 16
  chars (`src/modules/config/root.zig: isWeakJwtSecret`). This value is 32
  chars and not on the list, so a production process started from the repo
  config accepts a **publicly known signing secret**. That secret also gates
  admin APIs (`X-Admin-Secret`) and seeds the `admin` account when enabled.
- `config/config.yaml`, `deploy/config/docker.yaml`, and `deploy/k8s/zim.yaml`
  ship object-storage credentials `access_key: zim` / `secret_key: zim-secret`.
  If the bucket is reachable, these are valid credentials.

Remediation:

1. Rotate the JWT secret: `openssl rand -hex 32`; set via `ZIM_JWT_SECRET` /
   secret manager. Rotating invalidates all sessions (expected).
2. Change object-storage credentials and reference them via `${ZIM_S3_*}`;
   never ship real values in the repo templates.
3. Extend `isWeakJwtSecret` to reject the shipped `zim-local-admin-*` prefix
   and any value matching the repository config, or make the sample config
   refuse to start until the placeholder is replaced.
4. Keep the admin `X-Admin-Secret` different from the JWT signing secret
   (today they are the same value by design — a leak of either grants both).

### H-3 — Admin UI dependency CVEs (high)

Severity: **High (scanner)** / Medium in practice · Status: **fixed (2026-12-04)**

> **Remediation implemented (2026-12-04):** `pnpm.overrides` pins
> `lodash@^4.18.1`, `path-to-regexp@2.4.0 → 3.3.0` (pro-layout only; express /
> umi stay on their own majors), `@babel/runtime@>=7.26.10`, `moment@>=2.31.0`,
> `uuid@9 → ^11.1.1`, `es5-ext@>=0.10.63`, `yaml@1 → ^1.10.3`; direct deps
> bumped (`lodash`, `moment`, `uuid`; `@types/uuid` dropped — uuid 11 ships
> types). `pnpm audit --prod` is now **0 vulnerabilities** (was 2 high, 5
> moderate, 1 low over 238 prod deps). `pnpm build` and the Docker image build
> (`node:20.11.0-alpine3.19` + frozen lockfile) pass. Pre-existing, unrelated
> `tsc` errors in three UI files are unchanged (see §8).

`pnpm audit --prod` (2026-12-04, `ui/admin`):

| Severity | Package | Advisory | Path |
|----------|---------|----------|------|
| high | `path-to-regexp@2.4.0` | CVE-2024-45296 (ReDoS) | `@ant-design/pro-components > pro-layout` |
| high | `lodash@4.17.21` | CVE-2026-4800 (template code injection) | `@ant-design/icons`, `pro-*`, `reactcss` |
| moderate ×5 | babel, es5-ext, yaml, uuid, moment, lodash | various | transitive |
| low ×1 | es5-ext | ReDoS | transitive |

The admin bundle is not the public IM API, but a compromised admin session is
high impact. Remediation: upgrade Ant Design Pro / lockfile, add
`pnpm.overrides` for `lodash` and `path-to-regexp`, re-run `pnpm audit` and the
admin build. Re-scan after every lockfile change.

### H-4 — Hardcoded client keys in the Flutter app

Severity: **High (credential exposure)** · Status: **fixed in source
(2026-12-05)**; rotation of previously published third-party keys remains an
operator/upstream action

`gitleaks` found 11 source findings (build artifacts/Podfile.lock excluded),
plus a tracked Android demo keystore that was not reported because it is binary:

| File | Finding | Status |
|------|---------|--------|
| `ui/zimapp/openim_common/lib/src/config.dart` | `defaultWebKey`, `defaultWebServerKey` | fixed: `String.fromEnvironment('AMAP_WEB_KEY'/'AMAP_WEB_SERVER_KEY')`, empty defaults; runtime `DataSp` override retained |
| `ui/zimapp/openim_common/lib/src/config_volo.dart` | stale Volo variant with the same keys | deleted (obsolete port-10002 setup) |
| `ui/zimapp/openim_common/lib/src/config.dart.backup` | stale copy with the keys | deleted |
| `ui/zimapp/openim_common/lib/src/config.dart` | Google/GitHub demo OAuth client IDs | fixed: `String.fromEnvironment('GOOGLE_ANDROID_CLIENT_ID'/'GOOGLE_IOS_CLIENT_ID'/'GITHUB_CLIENT_ID')`, empty defaults |
| `ui/zimapp/android/app/build.gradle` | demo Google `appAuthRedirectScheme` + tracked demo release keystore/passwords | fixed: scheme comes from `GOOGLE_ANDROID_CLIENT_ID`/`local.properties` (placeholder `zim.oauth`); signing reads `android/key.properties` (ignored), demo keystore removed |
| `ui/zimapp/ios/Runner/Info.plist` | demo Google reverse-client URL scheme | fixed: non-functional placeholder `zim.oauth`, documented replacement |
| `ui/zimapp/shell/gen_release.sh` | `PGYER_API_KEY` / `PGYER_APP_KEY` | fixed: env vars, no defaults |
| `ui/zimapp/openim_common/lib/src/apis.dart` | Pgyer `_api_key` | fixed: `--dart-define` |
| `ui/zimapp/openim_common/lib/src/controller/firebase_options.dart` | Firebase API key | fixed: credential-free stub |
| `ui/zimapp/android/app/google-services.json` | Firebase API key | fixed: untracked + gitignored; demo copy removed |
| `ui/zimapp/ios/Runner/GoogleService-Info.plist` | Firebase API key | fixed: untracked + gitignored; demo copy removed |
| `ui/zimapp/firebase.json` | Firebase project ids | fixed: untracked + gitignored; demo copy removed |

The Flutter client now ships **no** vendor credentials or OpenIM demo keys.
Optional integrations are configured per deployment:

- OAuth client IDs and AMap keys via `--dart-define` (see
  `ui/zimapp/QUICKSTART.md`); empty values disable the feature. The login page
  hides third-party buttons when no provider is configured and reports
  "third-party login is not configured" if a login is attempted anyway
  (`test/config/third_party_oauth_test.dart`).
- Firebase/Pgyer as described in `ui/zimapp/docs/firebase-setup.md` (no-ops
  when unconfigured).
- Android release signing via `android/key.properties`; the previously tracked
  `android/app/openim` demo keystore is removed. Native product identity is now
  `com.zim.im` (Android `applicationId`/`namespace`, iOS/macOS bundle id), so
  installs of the old `io.openim.flutter.enterprise` build are **separate apps**:
  the ZIM build installs alongside them and does not migrate their local data.
  A fresh install is required (see `docs/branding.md`).

Previously published demo keys must still be treated as compromised: rotate
the Pgyer keys and restrict Firebase keys by package name/bundle ID and API.
Google/GitHub client IDs are public identifiers, but the corresponding OAuth
clients should be recreated for production deployments.

### H-5 — IaC scanner findings (trivy)

Severity: **High (scanner)** · Status: **fixed (2026-12-04)**

> **Remediation implemented (2026-12-04):** `trivy fs` (vuln + misconfig,
> HIGH/CRITICAL) reports **0 findings** (was 6 high: 2 dependency CVEs, 2 k8s,
> 2 Dockerfile).
>
> - `deploy/k8s/zim.yaml`: `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`,
>   `capabilities.drop: [ALL]`, pod+container `seccompProfile: RuntimeDefault`,
>   `runAsNonRoot/runAsUser/runAsGroup/fsGroup: 10001`, `automountServiceAccountToken: false`.
>   Writable `emptyDir` volumes are mounted at `/var/lib/zim/logs` and `/tmp`
>   (JSON log file + 0600 curl `--config` files) under the read-only root.
>   The config object is now a `Secret` (same `config.yaml` file) so the
>   `password`/`secret`/`token` keys are not flagged as ConfigMap secrets;
>   values remain `${ENV}` placeholders resolved from `zim-secrets`.
> - `ui/admin/Dockerfile`: runtime switched to `nginxinc/nginx-unprivileged:1.27-alpine`
>   (uid 101, `USER 101`, nginx listens on 8080); builder pinned to
>   `node:20.11.0-alpine3.19` with `pnpm install --frozen-lockfile`.
>   `node_modules/` + `dist/` added to `ui/admin/.dockerignore`.
> - `deploy/postgres/pitr/Dockerfile`: `USER postgres`; the archive directory
>   is pre-created/chowned in the image so a fresh named volume inherits
>   ownership. The entrypoint only chowns when started as root (legacy
>   compose overrides); root-owned **bind** mounts must be chowned on the host
>   (documented error message).
> - Root `Dockerfile`: runtime base pinned to `debian:12.12-slim`. `curl` is
>   retained solely for the container `HEALTHCHECK` (debian-slim has no other
>   HTTP client); the image has no HIGH/CRITICAL misconfiguration finding.
>
> Both admin and PITR images build successfully with the new Dockerfiles.

The original findings are kept below for the record.

| Target | Finding | Assessment |
|--------|---------|------------|
| `deploy/k8s/zim.yaml` | container lacks `readOnlyRootFilesystem: true` | real hardening gap: zim writes `/var/lib/zim/logs`; add read-only root + `emptyDir`/PVC for logs |
| `deploy/k8s/zim.yaml` ConfigMap | secret-looking keys (`password`, `secret`, `token`) | mixed: DB/JWT/metrics values are `${ENV}` placeholders, but `object_storage.secret_key: zim-secret` is a real hardcoded default (H-2); move it to the Secret |
| `deploy/postgres/pitr/Dockerfile` | no non-root `USER` | accepted: official `postgres` entrypoint starts as root to chown PGDATA then drops to `postgres`; document rather than break volume init |
| `ui/admin/Dockerfile` | last `USER` is root | real: switch runtime stage to nginx-unprivileged or add `USER nginx` |

Add `readOnlyRootFilesystem` + a writable log volume to the k8s manifest, and
fix the admin image user; keep the ConfigMap false positive documented in the
trivy baseline.

### M-1 — Admin operator identity is caller-supplied

Severity: **Medium** · Status: **fixed (backend)**

> **Remediation implemented (2026-12-04):** `/block/add` derives the operator
> from the token (`requireAdminCaller`); a body `operatorUserID` that differs
> is rejected with 10005, and the persisted/audit value is the real caller
> (`admin_block_user` JSON log includes operator + target).

`POST /block/add` accepts `operatorUserID` in the body and persists it as the
audit actor (`src/modules/gateway/handlers/adminapi.zig`). The caller itself is
authorized (valid token + app-manager + `X-Admin-Secret`), and admin operations
are cross-user by design, but the audit trail can name any operator.

Cross-user admin semantics: every admin route intentionally skips
`ensureRequestUser` (the target is another user), and the only gate is
token + `app_manager_level > 0` + `X-Admin-Secret == [jwt] secret`. There is no
per-target authorization or approval workflow. That is acceptable only if the
admin secret is treated as a root credential; if it leaks, the holder can block,
unblock, toggle registration, and manage defaults for every user. See H-2/M-5.

Remediation: derive `operator_user_id` from the token (`getAuthenticatedUserID`)
and ignore the body field; keep the body field for backward compatibility but
never trust it. Add an audit log entry with the real caller and target, and
consider a separate admin credential / IP allowlist.

### M-2 — Silent `catch {}` can hide persistence failures

Severity: **Medium** · Status: **fixed for persistence paths**

> **Remediation implemented (2026-12-04):** persistence-path `catch {}` now
> logs via `core.logJson` and, where a failure changes correctness, returns the
> error: token storage (login/register), verification-code consumption
> (fail-closed on delete), friend/black cleanup, tag-member writes, collect
> deletion, message `has_read_seq` advance, queue purge, schema-migration
> bookkeeping. Best-effort paths (WS sends, temp-file cleanup, rollback,
> notification fan-out) intentionally keep their silent/soft-fail behavior.

Most sites are legitimate best-effort (WS close, temp-file cleanup, rollback),
and some are already annotated `// audit: ignore b10`. The risky ones are
persistence paths:

- `auth/service.zig`: four `storeToken(...) catch {}` calls. Login can return a
  token that was never stored, so the next request 401s; the failure is
  invisible in logs.
- `friend/persistence.zig`: block cleanup / second-direction delete failures
  are swallowed.
- `office/persistence.zig`: tag-member writes/deletes and some moment updates.
- `conversation/persistence.zig` / `message/persistence.zig`: seq/touch updates.
- `gateway/root.zig`: health-check registration failures (health silently
  loses a component).
- `crontask/root.zig`: table bootstrap failure.

Remediation: convert persistence-path `catch {}` to `catch |err|
core.logJson(.{ .event = "...", .level = "warn", .err = @errorName(err) })`
while preserving the best-effort return value; for token storage, fail login or
log at error level. Keep the intentional socket/temp/rollback ignores.

### M-3 — Secrets and tokens in `curl` argv

Severity: **Medium** · Status: **fixed**

> **Remediation implemented (2026-12-04):** FCM/APNs (`push/vendor.zig`), SFU
> admin JWTs (`gateway/rtc_sfu.zig`), and webhook delivery
> (`crontask/service.zig`) pass credential headers through a 0600
> `curl --config <path>` file (`core.writeCurlHeaderConfig`, deleted after the
> child exits). Timeouts, error mapping and request bodies are unchanged;
> tokens no longer appear in `/proc/<pid>/cmdline` or `ps`.

`std.process.run` passes headers as command-line arguments:

- `src/modules/push/vendor.zig`: `Authorization: Bearer <FCM access token>` and
  APNs JWT headers.
- `src/modules/gateway/rtc_sfu.zig`: `Authorization: Bearer <SFU admin JWT>`.
- `src/modules/crontask/service.zig`: `X-Webhook-Secret: <webhook secret>`.

On Linux, `/proc/<pid>/cmdline` is readable by the same user/container (and by
root); `ps` shows it on macOS. A compromised co-tenant or a support shell can
capture live tokens. Remediation: use `curl --config -` with the header on
stdin, `--header @file` (mode 0600), or replace subprocess curl with zmodu's
HTTP client. Short token TTLs limit the window; APNs/FCM tokens are short-lived,
the webhook secret is long-lived.

### M-4 — Registration/verification endpoints lack app-level rate limits

Severity: **Medium** · Status: open

- `/account/login`: per-user 5 failures / 15 min + nginx 5 r/s per IP ✅
- `/account/code/send`: 60s per target ✅
- WS handshake: 30/s per IP (configurable) ✅
- `/account/register`, `/account/code/verify`, `/account/password/reset`:
  no per-IP app-level limiter; nginx `zim_api` is 50 r/s per IP. Registration
  with an account (no phone/email) bypasses verification entirely by design.
- No global HTTP budget beyond the module runtime `max_qps` (5000) and nginx.

Remediation: add a per-IP token bucket for `/account/*` in the gateway (or rely
on nginx/WAF in deployments that always front zim), and enable the admin
`allow_register` toggle in closed deployments. Consider CAPTCHA/email
verification for account-only signup.

### M-5 — TLS is terminated at the edge; the backend is plaintext

Severity: **Medium (deployment-dependent)** · Status: documented

`deploy/nginx/zim.conf` is strong: TLS 1.2/1.3, HSTS, `/metrics` restricted to
private ranges, login rate limit, WS upgrade with 1h timeout. However:

- zim listens on `0.0.0.0:10000/10001` plaintext; Docker Compose publishes both
  ports to the host. If the host is public, tokens travel in clear text.
- Terminate TLS at nginx/LB and bind the backend to a private interface /
  firewall; never expose 10000/10001 directly.
- Admin UI's `X-Admin-Secret` (the JWT secret) is stored client-side; an XSS in
  the admin bundle exposes both signing and admin credentials. Serve the admin
  UI from a separate origin, add a strict CSP, and consider an IP allowlist.

### L-1 — Admin secret comparison is not constant-time

Status: **fixed (2026-12-04)**

> **Remediation implemented (2026-12-04):** new `core.secretEquals` (length
> folded into the result, loop never exits early) is the single comparison
> helper for the admin header, `/auth/get_admin_token`, `/metrics` bearer
> token, SFU webhook `X-SFU-Secret`, legacy MD5 password hashes and
> verification codes. A separate `[admin] secret` (empty default) now backs
> `X-Admin-Secret`, admin-token issuance and the seeded `admin` account; an
> empty value falls back to `[jwt] secret` and logs `admin_secret_fallback`
> at startup. Unit test:
> `security: constant-time secret compare + admin secret fallback`.

`std.mem.eql` compares byte-by-byte with early exit. Remote timing is hard due
to network noise, but the credential is high-value. Use a constant-time compare
(the metrics token handler already implements `secretEquals`).

### L-2 — Token revocation delay up to 10s

`auth` caches token validation for 10s; `forceLogout` invalidates immediately.
A token deleted directly in the database can remain valid for ≤10s. Acceptable
for logout/ban flows that use the API; document for incident response.

### L-3 — CORS allows any origin

`Access-Control-Allow-Origin: *` and echoes `Access-Control-Request-Headers`.
The API authenticates with a header token (not cookies), so a random website
cannot read a user's token from another origin; but any site can send requests
if it obtains a token. If browser clients are first-class, restrict to known
origins and keep credentials out of URLs.

### L-4 — PGMQ / push queue is optional but metrics can be public

`/metrics` is public unless `[metrics] token` is set; nginx restricts it to
private ranges. In Docker Compose without nginx, port 10000 exposes `/metrics`
to anyone who can reach it. Set a token in production and keep the port private.

## 3. Controls that are in place (verified)

| Control | Evidence |
|---------|----------|
| Auth middleware + public-path whitelist | `gateway.zig: authMiddleware`, `helpers.isPublicPath` |
| Cross-user protection on ~40 handlers | `helpers.ensureRequestUser` used across user/friend/group/message/conversation/JSSDK |
| Admin gate | token + `app_manager_level` + `X-Admin-Secret`; weak secret disables admin seed/token |
| Admin token persistence | `getAdminToken` stores the token (prior ghost-token bug fixed) |
| Password hashing | PBKDF2-HMAC-SHA256; legacy MD5 only for login, rehashed on change |
| SQL injection | parameterized queries across modules (Phase 16/39); no string-built user input found |
| Message ownership | recall/edit/delete constrain `sender_id`; physical delete scoped |
| WS protocol hardening | handshake token auth, per-IP handshake limit, binary frame wire-type validation |
| RTC host enforcement | every handler resolves the caller from the token; close/transfer/layout/record require host, signal requires host/participant, join/leave use token identity (H-1) |
| Secrets at rest | `${ENV}` expansion fails startup on missing required vars; config reload retains old config on failure |
| Transport headers | HSTS, `X-Content-Type-Options`, `Referrer-Policy`, CSP via middleware; nginx TLS 1.2/1.3 |
| Container hardening | non-root uid 10001, read-only config, no-new-privileges (systemd), cap drop (k8s) |
| Dependency pinning | Dockerfile/CI pin zmodu `v0.43.11`, zent `v0.97.6`, Zig `0.17.1`; pnpm lockfile |
| Backups | logical backup + verification; PITR package added (`docs/pitr.md`) |
| Audit trail | JSON logs, request IDs, slow queries; admin block rows store operator (see M-1) |

## 4. Checklist

| Area | Status | Notes |
|------|--------|-------|
| Authentication | ✅ | JWT + DB token store; 24h expiry; logout/force-logout |
| Authorization | ✅ | strong on HTTP business APIs; RTC actor is token-derived with host/participant checks (H-1 fixed) |
| Admin isolation | ✅ | token + app-manager + constant-time admin secret; separate `[admin] secret` supported (L-1); operator attribution from token (M-1) |
| Input validation | ✅ | JSON binding, explicit length checks; verify SMS/email codes |
| SQL injection | ✅ | parameterized queries |
| XSS/CSRF | ⚠️ | JSON API + CSP; admin UI still stores its credential client-side (M-5) |
| Secrets management | ✅ | env expansion + weak-secret denylist (H-2 fixed); curl argv fixed (M-3); frontend demo keys removed, OAuth/AMap/signing injected at build time (H-4 fixed in source) |
| Transport security | ⚠️ | nginx TLS good; backend plaintext must stay private (M-5) |
| Rate limiting | ⚠️ | login/code/WS covered; register/verify rely on nginx (M-4) |
| Dependency security | ✅ | admin UI 0 known vulns after overrides (H-3); backend deps pinned |
| Logging/monitoring | ✅ | JSON access/error/slow-query; metrics; alerts |
| Backup/recovery | ✅ | logical + PITR package; drill required (`docs/pitr.md`) |
| RTC media | ⚠️ | SFU token TTL 6h; media server is external; no E2EE |
| Supply chain | ✅ | pinned tags, lockfile, Zig-only CI gate |

## 5. Scanner results (this run)

Environment: macOS, 2026-12-04. `gitleaks`, `trivy`, `semgrep` were not
installed; Docker image pulls were unavailable in the sandbox, so only the
built-in fallback and the dependency audit completed.

| Scanner | Version | Result |
|---------|---------|--------|
| `pnpm audit --prod` | pnpm 9.12.1 | **0 vulnerabilities** (after overrides; was 2 high, 5 moderate, 1 low) |
| `gitleaks detect` | v8 (docker) | 11 findings (H-4); build caches excluded by `.gitleaks.toml` |
| `trivy fs` | latest (docker, 2026-12-04 re-run) | **0 high/critical**: 0 dependency CVEs, 0 k8s misconfig, 0 Dockerfile (was 6 high) |
| built-in secret regex | — | clean |
| semgrep | n/a | not run (not installed) |

The gitleaks run initially reported 99 findings, almost all duplicates inside
Flutter `.dill` build caches and `main.dart.js`. `.gitleaks.toml` excludes
generated artifacts and `Podfile.lock`; the remaining 11 are source findings.
`--max-target-megabytes 2` keeps the scan under two seconds instead of reading
972 MB of compiled output.

Re-run in CI or a workstation with the tools:

```bash
brew install gitleaks trivy
pipx install semgrep
scripts/security-scan.sh
# or use the container fallbacks (first run pulls images):
SECURITY_USE_DOCKER=1 scripts/security-scan.sh
```

## 6. Prioritized remediation

| Priority | Item | Owner |
|----------|------|-------|
| ✅ P0 | Fix RTC body-identity trust (H-1) — close/transfer/signal/join/record | backend |
| ✅ P0 | Rotate config JWT + object-storage secrets; extend weak-secret denylist (H-2) — code fixed; rotate live values | ops |
| ✅ P0 | Remove `config.dart.backup`/`config_volo.dart`, stop embedding client keys, externalize Android signing (H-4 code) | frontend |
| P0 | Rotate previously published Pgyer keys and OAuth/keystore material (H-4 ops) | ops |
| ✅ P1 | Update admin UI lockfile / overrides for lodash + path-to-regexp (H-3) | frontend |
| ✅ P1 | Derive admin operator from token (M-1) | backend |
| ✅ P1 | Log persistence-path `catch {}` failures (M-2) | backend |
| ✅ P1 | Add `readOnlyRootFilesystem` + log volume; fix admin image user (H-5) | ops |
| ✅ P2 | Move curl secrets to stdin/config (M-3) | backend |
| P2 | Add `/account/*` rate limits (M-4) | gateway/ops |
| ✅ P2 | Separate admin secret from JWT secret; constant-time compare (L-1) | backend |
| P2 | Restrict CORS origins if browser SDK is supported (L-3) | gateway |
| P3 | Set `/metrics` token in every production compose (L-4) | ops |
| P3 | Run external penetration test + RTC authz fuzzing | security |

## 7. How to run the scanners

```bash
# one command, fail on high/critical
scripts/security-scan.sh

# reports land in /tmp/zim-security-reports/<timestamp>/
# gitleaks.json, trivy.log, semgrep.json, frontend-audit.json
```

Individual commands:

```bash
gitleaks detect --source . --no-git --redact
trivy fs --scanners vuln,secret,misconfig --severity HIGH,CRITICAL .
semgrep scan --config auto --error src/
(cd ui/admin && pnpm audit --prod --registry https://registry.npmjs.org)
```

The audit registry mirror used by the local `.npmrc` (`registry.npmmirror.com`)
does not implement the audit endpoint (`ERR_PNPM_AUDIT_ENDPOINT_NOT_EXISTS`);
the script overrides `NPM_AUDIT_REGISTRY` to the public npm registry.

## 8. Verification and gaps

```text
bash -n scripts/security-scan.sh scripts/soak.sh scripts/backup.sh \
        scripts/ci.sh deploy/postgres/pitr/*.sh        # pass
python3 -m py_compile scripts/load_test.py              # pass
pnpm audit --prod (ui/admin)                            # 0 vulnerabilities (re-run 2026-12-04)
gitleaks detect --config .gitleaks.toml                 # 11 findings (H-4, frontend)
trivy fs --severity HIGH,CRITICAL                       # 0 high/critical (re-run 2026-12-04)
zig build / zig build test                              # 104/104 tests pass
dart analyze (ui/zimapp)                                # 0 errors, 0 warnings (143 infos)
flutter test (ui/zimapp)                                # 67/67 pass at audit time
```

> The Flutter/Dart suite has expanded since this audit (RTC, design-system and
> integration tests). Run `flutter test` or check the `frontend` CI job for the
> current count.

The admin `tsc --noEmit` retains three pre-existing type errors unrelated to
this change (`ContentType` export, `MessageType.GroupInfoUpdated`,
`Account.userID`); `pnpm build` and the Docker image build pass. They are
tracked for the frontend contract round.

Gaps in this audit:

- No 24h soak was executed as part of the audit (see `docs/soak.md`); a 60s
  `SOAK_SHORT=1` run is the CI smoke.
- No real S3 bucket / PITR drill was executed (see `docs/pitr.md`).
- No external penetration test, RTC authorization fuzzing, or mobile client
  review.
- Semgrep was not available in the sandbox; the wrapper supports local and
  Docker execution.
- Dependency CVEs and gitleaks findings reflect the tree on 2026-12-04; re-scan
  on every upgrade.
