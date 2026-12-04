# Pull Request

## Summary

<!-- What changed and why? One logical change per PR. -->

## Type of change

- [ ] Bug fix
- [ ] New feature
- [ ] Protocol / compatibility change
- [ ] Refactor (no behavior change)
- [ ] Documentation / CI / tooling
- [ ] Security hardening

## Related issue

<!-- e.g. Closes #123. Security issues must not be linked publicly. -->

## How was this tested?

<!-- Commands, new tests, manual requests, client used. -->

## Checklist

- [ ] `cd src && zig build` succeeds
- [ ] `cd src && zig build test` passes (integration tests require PostgreSQL)
- [ ] `zig fmt --check build.zig main.zig core.zig tests.zig zent_db.zig zent_schemas.zig sdk_smoke.zig sdk_cluster_smoke.zig gob_probe.zig sdk/ modules/ proto/` passes
- [ ] `zmodu audit .` and `zmodu deadcode .` pass
- [ ] `bash scripts/ci.sh` passes locally (or the relevant gates are explained)
- [ ] New behavior has a unit, contract or PostgreSQL integration test
- [ ] Persistence changes were run twice and checked for leaks / ordering effects
- [ ] No SQL string interpolation (all values use `$N`)
- [ ] Allocator ownership is explicit (request arena vs global; `TxClient` uses `zent_db.getAllocator()`)
- [ ] No `.go`, `go.mod` or `go.sum` added under `src/`
- [ ] No secrets, tokens, private keys or real credentials committed
- [ ] No generated artifacts (`zig-out/`, `.zig-cache/`, `build/`, `node_modules/`) committed
- [ ] Migrations are forward-only, numbered correctly and documented
- [ ] Documentation updated (`docs/`, README only for user-facing changes)
- [ ] `CHANGELOG.md` updated for user-visible changes
- [ ] Wire compatibility considered (OpenIM HTTP envelope, WS identifiers, camelCase fields)

## Configuration / migration impact

<!-- New config keys, env vars, migration numbers, deployment changes. Write "none" if not applicable. -->

## Breaking changes

<!-- Describe any behavior, protocol or API break. Write "none" if not applicable. -->

## Additional notes

<!-- Reviewer context, follow-ups, screenshots, benchmark results. -->
