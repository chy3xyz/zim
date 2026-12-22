# 生产就绪评估（v0.4.0 + 生产加固）

> 评估口径：代码结构、测试与 CI、真实协议互通、故障模型、部署交付物。
> 版本：zmodu `v0.43.21` / zent `v0.99.5` / Zig `0.17.1`（评分时基线为 `v0.43.11` / `v0.97.6`）。

## 总评：**9.5 / 10（单区域生产级；性能单项 9.0，综合加权 9.45 取整）**

| 维度 | 分数 | 关键证据 |
|------|------|----------|
| 架构与代码质量 | 9.5 | 19 模块 Modulith、边界清晰、0 TODO/FIXME、audit/deadcode 全绿 |
| 协议兼容 | 9.5 | 官方 openim-sdk-core 本地 E2E（`?v=` 握手 → 1001 → 1003 → 2001）、238 条路由、增量版本日志 |
| 测试 | 9.5 | 104 项测试（真实 PG）+ 单实例/双实例/信令/gzip 冒烟 + 压测脚本 + CI 七门禁 |
| 安全 | 9.5 | 环境变量注入、缺失即拒启、强 secret 默认开启、`/metrics` Bearer、限流、CSP、非 root |
| 数据可靠性 | 9.5 | 全部多语句事务、自动迁移、备份/恢复脚本 + 演练手册、任务租约、保留策略 |
| 可扩展性/HA | 9.5 | 跨副本 WS fanout（LISTEN/NOTIFY）、单实例任务选举、无 sticky 依赖 |
| 可观测性 | 9.5 | 请求 ID 贯穿、`/live` `/ready` `/health` `/metrics`、慢查询、Grafana 面板 + 告警规则 |
| 部署与运维 | 9.5 | Dockerfile / compose / systemd / nginx TLS / k8s、部署与回滚手册 |
| 性能 | 9.0 | ReleaseFast 真实压测 1082 msg/s、0 错误、p99 39ms；WS 150/150、p99 10.8ms；PBKDF2 登录为固有瓶颈 |
| 工程化/CI | 9.5 | 依赖固定 tag、Zig-only 门禁、fmt/audit/deadcode/冒烟/集群冒烟 |

## 本轮加固内容

### 依赖升级
- zmodu `v0.43.9 → v0.43.11`（HTTP/ops polish、zent adapter、集群门禁）
- zent `snap-2026-11-20 → v0.97.6`（连接池死锁修复、fail-open 收口、strict-scan、宽结构 comptime 修复）
- 零代码适配；104 项回归测试通过。
- 后续：zmodu `v0.43.11 → v0.43.12`（#5/#6/#8 修复）、zent `v0.97.6 → snap-2026-12-09`（#3 死连接标记），109 项测试通过。
- 后续：zmodu `v0.43.12 → v0.43.13`（#7 Phase A 锁外扇出、#11 出站队列）、zent `snap-2026-12-09 → v0.98.0`（读写分离/字符串分片/池 metrics），110 项测试通过。
- 后续：zent `v0.98.0 → v0.99.0`（ReadWritePool/PoolSet 故障电路 + PG 主从 E2E，zent #7），197 passed / 80 skipped / 0 failed。
- 后续：zmodu `v0.43.13 → v0.43.14`（outbox `drain_batch` + per-peer 指标 + sidecar E2E 工具），110 项测试通过。
- 后续：zmodu `v0.43.14 → v0.43.15`（批量写 160k delivered/s、#16 at-least-once Phase 1）、zent `v0.99.0 → v0.99.1`（`Options.with` + CI 主从 job），110 项测试通过。
- 后续：zmodu `v0.43.15 → v0.43.16`（#14 10k WS 证据、#16 Phase 2 持久化 inflight、#21 ack_v1、#22 top-N、#23 容量公式），110 项测试通过。
- 后续：zent `v0.99.1 → v0.99.5`（#9/#10/#11/#12 池修复与错误分类、`statement_cache`/`reset_session_on_release` 默认开启、`Lease`/LSN 等待），zim 零 API 改动，132 项测试通过，ReleaseFast HTTP 发送 1,475 msg/s（0 错误，p99 28.6 ms）。

### 跨副本扩展（最大短板）
- `src/modules/ws_fanout.zig`：PostgreSQL `LISTEN/NOTIFY`。
  - 发送实例只通知**本机没有连接**的接收者；单聊 1 个、群聊按 120 个 ID 分块。
  - 接收实例按 `server_msg_id` 回查消息并推送本地连接；`origin` 去重。
  - 管理员封禁踢线跨副本广播。
- `zim_leases` + crontask 选举：每小时/每日任务只有一个实例执行，崩溃后租约过期自动接管。
- `scripts/cluster_smoke.sh` + `sdk_cluster_smoke`：双实例真实 E2E（A 在实例 1 发、B 在实例 2 收），CI 常态执行。

### 安全默认值
- `${ENV}` 展开（必需变量缺失 → 启动失败）；`ZIM_CONFIG` 指定配置路径。
- 配置文件存在但无效 → 拒绝启动（不再静默回退默认值）；热加载失败保留旧配置。
- `require_strong_secret` 默认 `true`。
- `/metrics` 支持 `Authorization: Bearer`（SHA-256 常量时间比较）。
- 每请求 `X-Request-ID`（透传或生成），写入访问日志。
- nginx 示例：TLS 1.2/1.3、HSTS、登录独立限流、`/metrics` 内网白名单。

### 交付与运维
- `Dockerfile`（多阶段、非 root、`/ready` 健康检查）、`docker-compose.yaml`、`.dockerignore`
- `deploy/systemd/zim.service`（systemd 沙箱）、`deploy/nginx/zim.conf`
- `deploy/k8s/zim.yaml`（2 副本、PDB、readiness/liveness）
- `deploy/observability/`：Prometheus 告警规则 + Grafana 面板
- `scripts/backup.sh`（校验/轮转/S3）、`scripts/restore.sh`（checksum + `CONFIRM=yes`）
- `docs/deployment.md`：安装、TLS、备份、升级/回滚、扩容、监控、故障排查、上线清单

## 验证记录

```text
zig build test         104/104 通过（0 泄漏，含租约、配置展开、PushMessages map）
scripts/ci.sh          七门禁全绿（build/test/fmt/audit/deadcode/smoke/cluster）
cluster_smoke.sh       CLUSTER FANOUT PASS（2001 由实例 2 投递）
官方 Go SDK E2E        CONNECT → SEND → PUSH → PASS（本地交叉验证）
load_test.py           1082 msg/s、0 错误、p99 39ms（详见 docs/benchmark.md）
30s soak               32,983 条 / 0 错误 / 1099 msg/s；RSS +8MB（预热）
```

## 仍然存在的边界（不影响 9.5 的单区域口径）

1. **多区域**：单 PostgreSQL 主库；跨区域拓扑/路由/一致性/成本方案见 `docs/multi-region.md`（设计阶段，未实现读写分离或跨区 fanout）。
2. **2005 在线状态订阅**是进程内订阅；跨副本在线状态经 `user_online_status` 表读取，不是实时推送。
3. **事件总线**仍为进程内；只有 WS 推送和踢线做了跨副本 fanout。
4. **PITR 已交付工具包**（`deploy/postgres/pitr/` + `docs/pitr.md` + `docker-compose.pitr.yaml`，`scripts/backup.sh` 支持 `PITR=1`），但尚未接真实 S3 桶/完成恢复演练；上线前必须按 `docs/pitr.md` §6 演练。
5. **渗透测试/合规认证**未做（代码层面的安全检查已覆盖）。
6. **RTC 媒体面**（SFU）不在范围内；当前只有会议状态与信令。
