# Security Policy

zim handles authentication, private messages, group membership, RTC meeting
control and administrative operations. We take security reports seriously and
appreciate responsible disclosure.

## Supported versions

| Version | Supported | Notes |
|---------|-----------|-------|
| `0.4.x` / `main` | ✅ | Security fixes land on `main` and the latest `0.4.x` tag |
| `< 0.4.0` | ❌ | Pre-production snapshots; upgrade before deploying |

zim is pre-1.0. Until a stable release line exists, only the latest release and
`main` receive security fixes; we do not backport to older minor versions.

## Reporting a vulnerability

**Do not open a public issue, discussion or pull request for a security bug.**

Preferred channel: **GitHub Security Advisories** —
[Report a vulnerability](https://github.com/chy3xyz/zim/security/advisories/new).
This creates a private thread with the maintainers, supports CVE assignment and
lets us coordinate a fix and disclosure.

If you cannot use GitHub, contact the maintainer through the address listed on
the repository owner's GitHub profile. <!-- Maintainers: add a monitored
security@ address here before a public launch. -->

Please include:

- affected version/commit and component (HTTP, WebSocket, RTC, admin, object
  storage, push, webhook, deployment asset);
- a minimal reproduction or proof of concept, including the request/frame and
  required privileges;
- impact assessment (confidentiality, integrity, availability; cross-user or
  cross-tenant?);
- any suggested remediation;
- whether you intend to disclose publicly and on what timeline.

Do not include live production secrets, personal data or third-party user
content. Redact tokens and phone numbers/emails.

## Response targets

| Stage | Target |
|-------|--------|
| Acknowledgment | within **72 hours** |
| Initial triage and severity | within **7 days** |
| Critical/High fix or mitigation | within **30 days** |
| Medium/Low fix | next scheduled release (typically ≤ 90 days) |
| Coordinated disclosure | **90 days** after triage, or sooner by mutual agreement |

These are best-effort targets for a small maintainer team, not contractual
SLAs. We will keep you informed of delays and credit reporters who want
attribution.

## Scope

In scope:

- **Authentication and sessions** — JWT issuance/validation, token storage,
  login policies, force-logout, verification codes, password reset/change,
  PBKDF2 handling and legacy-hash upgrade.
- **Authorization** — cross-user access in user/friend/group/message/
  conversation/organization/admin/RTC handlers; admin role gates; host-only RTC
  actions.
- **WebSocket** — handshake authentication, `?v=` parsing, protobuf/gzip frame
  handling, rate limits, kick/logout semantics, cross-replica fanout.
- **RTC** — meeting state, participant roster, signalling relay, SFU token
  issuance and the `/rtc-meeting/sfu/webhook` shared-secret endpoint.
- **Admin surface** — `/admin/*`, `/block/*`, `/application/*`, `/default/*`,
  notification-account APIs and the `X-Admin-Secret` gate.
- **Object storage** — SigV4 presigning, bucket/key handling, public endpoint
  overrides and credential exposure.
- **Webhooks** — `BeforeSendMsg` payload handling and after-event delivery
  (secret leakage, SSRF, JSON injection).
- **Data layer** — SQL injection, transaction/seq races that corrupt data,
  migration safety.
- **Deployment assets** — `Dockerfile`, `deploy/` (systemd, nginx, k8s,
  observability, PITR), backup/restore scripts and CI workflows.
- **Crashes and memory safety** reachable by an unauthenticated or ordinary
  authenticated client (panics, use-after-free, unbounded allocation).

Out of scope:

- Volumetric DDoS and network-level attacks against your infrastructure.
- Vulnerabilities in upstream [zmodu](https://github.com/chy3xyz/zmodu) or
  [zent](https://github.com/chy3xyz/zent) that are not reachable through zim —
  please report those upstream and copy us if zim is affected.
- Issues that require a compromised host, root access, or an already-leaked
  admin/JWT secret (still report them if the secret is exposed by zim itself).
- Social engineering, spam content, and reports that only reproduce against a
  deliberately insecure development configuration (`require_strong_secret:
  false`, plaintext ports exposed to the internet, shipped placeholder keys).
- Third-party services (LiveKit, RustFS/S3, FCM, APNs) outside zim's code.

## Security-relevant defaults

- Passwords: PBKDF2-HMAC-SHA256 (100k iterations) through
  `zmodu.security.PasswordEncoder`; legacy MD5 hashes are upgraded on login.
- Tokens: HMAC-SHA256 JWTs persisted in `auth_tokens` with expiry; validation is
  cached for 10 seconds and `forceLogout` invalidates immediately.
- Login rate limit: 5 failures / 15 minutes / user. Verification codes: 60 s
  resend window, one-time consumption. Credential endpoints (`/account/register`,
  `/account/code/send`, `/account/code/verify`, `/account/password/reset`) share
  a per-IP fixed-window limit (`[auth] ip_rate_limit`, default 60 per
  `ip_rate_window_seconds`; 429 envelope over limit; direct deployments fall
  back to the TCP peer address).
- CORS: `[gateway] cors_origins` defaults to `*`; set a comma-separated origin
  allowlist in browser deployments (preflights from other origins return 403).
- WebSocket: token-authenticated handshake, 30 handshakes/s/IP (configurable),
  binary wire-type validation.
- Admin: single-track admin token since Phase 121 — the token owner must hold
  the admin role (`admin_accounts` row or legacy `users.app_manager_level == 1`;
  robot accounts with level 2 are excluded). `X-Admin-Secret` is deprecated
  and ignored; the separate `[admin] secret` only bootstraps tokens via
  `/admin/login` and `/auth/get_admin_token` (constant-time compare).
- Configuration: `${ENV}` expansion fails startup on missing required values;
  invalid config refuses startup; hot-reload keeps the old config on failure.
- `[jwt] require_strong_secret: true` rejects shipped/weak secrets. Rotate
  `ZIM_JWT_SECRET` and object-storage credentials before deployment.
- SQL is parameterized across modules; admin/RTC identity is derived from the
  token, not the request body.
- HTTP responses carry CSP (`default-src 'none'`), HSTS, frame/type protections
  and a request ID. `/metrics` supports a Bearer token.
- Container/deploy assets run as non-root with read-only roots, dropped
  capabilities and seccomp where applicable.

## Known limitations (as of 0.4.0)

These are documented rather than hidden; see
[docs/security-audit.md](docs/security-audit.md) for evidence and remediation
status.

- `/account/register`, `/account/code/verify` and `/account/password/reset`
  rely on edge rate limiting (nginx) rather than an app-level per-IP limiter.
- CORS allows any origin. The API uses header tokens (not cookies), so this is
  not a token-theft primitive by itself, but restrict origins if browser clients
  are first-class.
- TLS is expected to terminate at nginx/LB; zim itself speaks plaintext on
  10000/10001. Never expose those ports directly to the internet.
- The admin UI stores its admin secret client-side; serve it from a separate
  origin with a strict CSP and ideally an IP allowlist.
- Token revocation has a ≤10 s cache window unless `forceLogout` is used.
- No external penetration test or RTC authorization fuzzing has been performed;
  an external test is tracked in [docs/ROADMAP.md](docs/ROADMAP.md).

## Disclosure policy

We follow coordinated disclosure. We will:

1. confirm the report and agree on a severity and remediation plan;
2. prepare a fix, tests and a security advisory;
3. credit the reporter (unless anonymity is requested);
4. publish the advisory after a fix is available, or after the agreed 90-day
   window, whichever comes first.

Please give us a reasonable opportunity to fix the issue before publishing.
We will not pursue legal action against good-faith research that respects this
policy and avoids privacy violations, service disruption and data destruction.
