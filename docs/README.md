# Documentation

This is the index for zim's design, operations and compatibility documentation.
The top-level [README](../README.md) is the quick start; this page goes deeper.

Some documents were written during development and are in Chinese. They remain
authoritative for their subject. English translations and corrections are
welcome — see [CONTRIBUTING.md](../CONTRIBUTING.md).

## Start here

| Document | Language | What it covers |
|----------|----------|----------------|
| [README](../README.md) | EN / [ZH](../README_CN.md) | Overview, features, quick start, compatibility, performance |
| [CHANGELOG](../CHANGELOG.md) | EN | Release history and user-facing changes |
| [ROADMAP](ROADMAP.md) | EN | Remaining work, exit criteria and known gaps |
| [CONTRIBUTING](../CONTRIBUTING.md) | EN | Environment, ground rules, tests, commit/PR process |
| [Code of Conduct](../CODE_OF_CONDUCT.md) | EN | Community standards and enforcement |
| [Modulith architecture](modulith-architecture.md) | EN | Module boundaries, event bus, data ownership, request lifecycle |

## Operations

| Document | Language | What it covers |
|----------|----------|----------------|
| [Deployment](deployment.md) | ZH | Build, configuration, TLS, database sizing, upgrades, rollback, monitoring |
| [PITR](pitr.md) | EN | WAL-G base backups + continuous archiving, restore runbook and drill |
| [24-hour soak](soak.md) | EN | Soak methodology, knobs, pass criteria, failure triage |
| [Multi-region design](multi-region.md) | EN | Single-writer topology, read replicas, regional routing, cost model |
| [zmodu cluster bus evaluation](zmodu-cluster-evaluation.md) | ZH | Cross-replica fanout: LISTEN/NOTIFY vs zmodu `DistributedEventBus`, measured numbers, `[cluster] fanout` switch, decision matrix |
| [Competitive analysis](competitive-analysis.md) | ZH | Positioning vs OpenIM/goim/EMQX: same-protocol measurements, honest gap list, 1M-user capacity plan |
| [Observability assets](../deploy/observability) | — | Prometheus alert rules and Grafana dashboard |

## Testing and quality

| Document | Language | What it covers |
|----------|----------|----------------|
| [Benchmark](benchmark.md) | ZH | In-process benchmarks, ReleaseFast comparisons, load test and 10-minute soak results |
| [Production readiness](production-readiness.md) | ZH | Scorecard, evidence and remaining boundaries (9.5/10 single-region) |
| [Completeness assessment](completeness.md) | ZH | OpenIM feature coverage by product scope |

## Security

| Document | Language | What it covers |
|----------|----------|----------------|
| [Security policy](../SECURITY.md) | EN | Supported versions, private reporting, scope, response targets, disclosure |
| [Security audit](security-audit.md) | EN | Code/config review, findings and remediations, scanner results, known gaps |
| [Security remediation log](security-remediation.md) | ZH | Historical record of data-integrity and memory-safety fixes |

## Data layer and migrations

| Document | Language | What it covers |
|----------|----------|----------------|
| [zent migration](zent-migration.md) | ZH | Dual-path persistence pattern, typed vs raw selection rules, transaction allocator rules, migration status |
| [Multi-tenancy plan](multi-tenancy-plan.md) | ZH | Enterprise/WeCom-like tenant model, isolation modes, auth/data/runtime design, phased future extension |

| [sqlx migration assessment](sqlx-migration-assessment.md) | ZH | Historical evaluation of moving from the libpq wrapper to zmodu sqlx (not adopted) |
| [zigmodu sqlx patch](zigmodu-sqlx-patch.md) | ZH | Historical patch notes for a pre-release toolchain incompatibility (fixed upstream) |
| [Structured logger patch](structured-logger-patch.md) | ZH | Historical patch notes; zim now logs through `core.logJson` |

## RTC

| Document | Language | What it covers |
|----------|----------|----------------|
| [RTC signalling](rtc-signalling.md) | EN | 1004 call-control frames, room scoping, invite/accept/reject/cancel flow |
| [RTC client](rtc-client.md) | EN | Flutter client integration, LiveKit media service, file map |
| [RTC media plan](rtc-media-plan.md) | ZH | SFU/media-plane plan, scope and estimates (media server is external) |

## Flutter client

| Document | Language | What it covers |
|----------|----------|----------------|
| [Flutter app README](../ui/zimapp/README.md) | ZH / EN | Build/run the bundled client, backend endpoints, packaging |
| [Flutter feature map](flutter-feature-map.md) | ZH | Screen-by-screen implementation status of `ui/zimapp` |
| [Flutter UI](flutter-ui.md) | EN | Design tokens, shared components, motion and accessibility |
| [Flutter optimization plan](flutter-optimization-plan.md) | ZH | Measured baseline, refactor plan and performance work |
| [Flutter improvement plan](flutter-improvement-plan.md) | ZH | Quality assessment and `chat_logic` decomposition plan |
| [Admin console README](../ui/admin/README.md) | EN | Configure, run and build the web console |

## Historical assessments

These documents are snapshots from earlier milestones. They are kept for
context and should not be read as current status; the [ROADMAP](ROADMAP.md) and
[completeness assessment](completeness.md) are the live views.

| Document | Date | Subject |
|----------|------|---------|
| [Go alignment assessment](go-alignment-assessment.md) | 2026-05 | Early business-logic comparison with the Go server |
| [Go vs Zig gap analysis](go-zig-gap-analysis.md) | 2026-05 | Early feature-gap inventory |
| [Improvement plan](improvement-plan.md) | 2026-07 | Baseline from zmodu v0.14.17 |

## Conventions

- **Wire contracts** are defined by the OpenIM protos and client behavior, not
  by internal Zig structs. When a document and the code disagree, the code plus
  a contract test wins; please open an issue or PR.
- **Numbers** (routes, tests, versions, throughput) are expected to be current
  at release time. Each release updates the README, this index, the CHANGELOG
  and `docs/production-readiness.md`.
- **Language** does not indicate quality. Chinese documents are first-class;
  English translations are tracked as documentation work.
- **Internal engineering history** lives in [AGENTS.md](../AGENTS.md). It is a
  development journal, not a user manual.
