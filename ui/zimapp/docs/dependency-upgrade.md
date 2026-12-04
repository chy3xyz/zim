# Dependency upgrade

The full write-up for the December 2026 Flutter dependency upgrade (baseline,
upgraded versions, platform checks, remaining outdated packages and rollback)
lives in the repository-level docs:

- [`docs/dependency-upgrade.md`](../../../docs/dependency-upgrade.md)

Quick pointers for this package:

- `versions.yaml` is the central constraint source; `dart run tool/sync_versions.dart`
  must report “No changes” after editing pubspecs.
- `livekit_client` stays pinned to 2.6.4 and `pin_code_fields` to 8.x (reasons in
  the doc).
- `android/app/build.gradle` now uses `desugar_jdk_libs:2.1.4`, required by
  `flutter_local_notifications` 20.x.
