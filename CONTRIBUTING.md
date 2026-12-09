# Contributing to zim

Thanks for taking the time to contribute. zim is a single-process, OpenIM-compatible
IM server written in Zig. This guide covers the development environment, the
rules that keep the codebase safe, and the review process.

By participating you agree to the [Code of Conduct](CODE_OF_CONDUCT.md).

## Development environment

| Requirement | Version / notes |
|-------------|-----------------|
| Zig | **0.17.1** (pinned in `src/build.zig.zon`) |
| PostgreSQL | **14+** (CI uses 16; 14–18 are expected to work) |
| libpq | Development headers (`libpq-dev`, `brew install libpq`) |
| Python | 3.9+ for the WebSocket/signal smoke probes |
| Flutter (optional) | Stable channel for `ui/zimapp` changes |

The two framework dependencies are **path dependencies**, not packages:

```text
zim/                       # this repository
../zig_ws/zigmodu/         # zmodu v0.43.12  (repo: chy3xyz/zmodu)
../zig_ws/zent/            # zent snap-2026-12-09   (repo: chy3xyz/zent)
```

Clone them next to the repo before building:

```bash
git clone https://github.com/chy3xyz/zim.git
cd zim
mkdir -p ../zig_ws
git clone --branch v0.43.12 https://github.com/chy3xyz/zmodu.git ../zig_ws/zigmodu
git clone --branch snap-2026-12-09  https://github.com/chy3xyz/zent.git  ../zig_ws/zent
```

CI pins the same tags (`.github/workflows/ci.yml`). If you bump either
dependency, update `src/build.zig.zon` usage, the CI refs, the `Dockerfile`
build args, the startup banner in `src/main.zig`, and the version references in
the docs in the same pull request.

### Database

```bash
createuser -s n0x
createdb -O n0x zim
# Defaults live in config/config.yaml; override host/user/password as needed.
```

Migrations in `migrations/` are applied automatically at startup and tracked in
`schema_migrations`; a failed migration aborts startup. Integration tests skip
cleanly when PostgreSQL is unreachable, so `zig build test` is still useful
without a database — but a persistence change must be tested against a real
PostgreSQL instance.

## Build, test and bench

```bash
cd src

zig build                          # debug build
zig build -Doptimize=ReleaseFast   # production build
zig build run                      # build and run

zig build test                     # 104 tests (integration tests skip without PG)

zig build bench                    # in-process benchmark, requires PostgreSQL
./zig-out/bin/zim-bench

# Full local gate: build → test → fmt → audit → deadcode → smoke/WS/gzip/SDK
# → signal scoping → two-instance fanout
cd .. && bash scripts/ci.sh

# Optional 60-second soak inside the gate
RUN_SOAK=1 bash scripts/ci.sh
```

Smoke probes can also be run against an already-running server:

```bash
python3 scripts/ws_smoke.py 10000 10001
python3 scripts/ws_gzip_smoke.py 10000 10001
./src/zig-out/bin/sdk_smoke 10000 10001
python3 scripts/signal_smoke.py
bash scripts/cluster_smoke.sh
```

`zmodu audit` and `zmodu deadcode` are required by CI. Build the CLI once if it
is not on your `PATH`:

```bash
cd ../zig_ws/zigmodu/tools/zmodu && zig build
# binary: ../zig_ws/zigmodu/tools/zmodu/zig-out/bin/zmodu
```

`scripts/ci.sh` prefers `.zmodu-build/bin/zmodu` and otherwise falls back to
`zmodu` on `PATH`.

## Ground rules

1. **Zig-only backend.** No `.go`, `go.mod` or `go.sum` under `src/`. Go in
   `_ref/` is reference material only and must never become a build or runtime
   dependency.
2. **Respect module boundaries.** Every module declares its dependencies through
   `zmodu.api.Module.dependencies`, includes `comptime { core.validateModule(@This()); }`,
   and exposes a typed service instead of reaching into another module's
   persistence. Prefer events (`core.emit` / `event_bus`) over new cross-module
   imports when the interaction is asynchronous.
3. **Dual-path persistence.** Migrated methods prefer zent
   (`zent_db.getClient()` / `getDriver()`) and keep the legacy `db_postgres`
   branch as a fallback. Do not remove a fallback in the same change that adds a
   zent path. Selection rules are in [docs/zent-migration.md](docs/zent-migration.md):
   SQL-computed columns → `drv.exec`; single-table CRUD → typed builders; DTO
   reads → `sql_scan`.
4. **Parameterized SQL only.** Every value binds through `$N`. Never interpolate
   user input into SQL, including `ORDER BY`/`IN` lists. The full surface was
   audited; keep it that way.
5. **Allocator discipline.** Request-scoped results go to
   `core.getAllocator()` (the per-request arena); persistent state goes to
   `core.getGlobalAllocator()` and must be freed. Every event payload must be
   freed by its emitter (`defer core.getAllocator().free(payload)`). A
   `TxClient` must use the same allocator as entity cleanup
   (`zent_db.getAllocator()`), or `deinitRow` will free across allocators.
6. **Transactions for multi-statement writes.** New multi-statement operations
   belong in a single `TxClient` transaction. Conversation upserts must keep the
   `GREATEST` monotonic guards for `max_seq`, `group_at_type` and read seq.
7. **Native HTTP handlers.** New routes use `http.Context` directly
   (`ctx.bindJson`, `ctx.sendOk`, `ctx.sendFail`), are declared in the domain
   `*_routes` list in `src/modules/gateway/handlers.zig`, and return camelCase
   fields matching the OpenIM SDK. Reuse the helpers in
   `src/modules/gateway/handlers/helpers.zig` for identity checks.
8. **Migrations.** Add `migrations/NNN_name.sql` with the next number. They auto-apply
   at startup; keep them idempotent where practical (`IF NOT EXISTS`) and
   forward-only.
9. **Tests for behavior changes.** Add a unit test, a Testkit contract test, or a
   PostgreSQL integration test in `src/tests.zig` (or the module's own test
   block). Persistence changes should be exercised through the real service
   layer, not only SQL. Run the suite twice when touching persistence — the
   first run can mask ordering-dependent leaks.
10. **Documentation.** Update the relevant file under `docs/` and add a
    [CHANGELOG.md](CHANGELOG.md) entry for user-visible changes. Internal
    engineering history belongs in [AGENTS.md](AGENTS.md), not the README.

## Code style

- `zig fmt` is mandatory. CI checks the exact file list used by
  `scripts/ci.sh` (`build.zig`, `main.zig`, `core.zig`, `tests.zig`,
  `zent_*.zig`, `sdk_smoke.zig`, `sdk_cluster_smoke.zig`, `gob_probe.zig`,
  `sdk/`, `modules/`, `proto/`).
- Prefer explicit error returns over silent `catch {}`. Persistence-path
  failures should be logged via `core.logJson` and, when correctness depends on
  them, propagated.
- Keep logs structured and machine-readable: `core.logJson(.{ .event = "...", ... })`.
  Do not log secrets, tokens or full message content.
- No new global mutable state without synchronization. Cross-replica state goes
  through PostgreSQL; in-process caches need a documented invalidation path.
- Keep JSON field names aligned with OpenIM (`userID`, `faceURL`, `conversationID`,
  `sendID`, `recvID`, `groupID`, `appMangerLevel`, …).

## Commit and pull request conventions

- Use [Conventional Commits](https://www.conventionalcommits.org/):
  `feat:`, `fix:`, `docs:`, `test:`, `refactor:`, `perf:`, `ci:`, `chore:`.
  A scope is welcome (`fix(rtc): ...`).
- Keep **one logical change per PR**. Split refactors from behavior changes.
- PRs must include: what changed, why, how it was tested, and any migration or
  configuration impact. Use the PR template checklist.
- **No CLA is required.** Contributions are accepted under the repository's
  [MIT license](LICENSE). DCO sign-off (`git commit -s`) is welcome but not
  currently enforced.
- Do not commit secrets, tokens, private keys, `.env` files or real FCM/APNs/S3
  credentials. The shipped `config/config.yaml` is a development placeholder.
- Do not commit generated artifacts (`zig-out/`, `.zig-cache/`, Flutter `build/`,
  `node_modules/`).

## Review process

1. CI must be green: backend build/test/fmt/audit/deadcode/smoke, Docker build,
   Flutter analyze/tests/E2E.
2. At least one maintainer review is required. Reviews focus on correctness,
   ownership/lifetime, transaction boundaries, wire compatibility and test
   coverage.
3. A maintainer merges with squash-merge unless the commits are intentionally
   structured. The PR description becomes the merge commit body.
4. Security issues must **not** go through public PRs/issues; follow
   [SECURITY.md](SECURITY.md).

## Reporting bugs

Include the zim commit, Zig/zmodu/zent versions, PostgreSQL version, deployment
mode (binary/Docker/k8s), a minimal reproduction, and the JSON log lines around
the failure (stderr or `[log] file`). Use the issue templates under
`.github/ISSUE_TEMPLATE/`.
