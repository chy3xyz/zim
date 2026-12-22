# 竞品对比与定位（同类 IM 服务器）

> 版本口径：zmodu `v0.43.19` / zent `v0.99.5` / Zig `0.17.1` / zim v0.4.0+
> 数据：全部为本机实测（见 [benchmark.md](benchmark.md)、[cluster-deployment.md](cluster-deployment.md)、
> [zmodu-cluster-evaluation.md](zmodu-cluster-evaluation.md)）；竞品数字为**公开宣称/社区口径**，测试条件各不相同，
> 只做量级对比，不做逐项精确对照。

## 1. 同口径实测（zim）

| 指标 | 实测值 | 测试口径 |
|---|---|---|
| 单实例吞吐 | **1,602.5 msg/s**（单聊；Phase 125 ReleaseFast），0 错误，p99 14.4ms；群聊 20 人群 183.9 msg/s ≈ 3,678 会话行 upsert/s | 全业务链路：事务 + 会话 upsert + seq + 扇出 + 通知 + 离线队列 |
| 单实例连接 | **10k/10k WS**（zmodu 容器 harness）；macOS 全栈实测 1,253 握手/s | 带真实负载：每连接 1 msg/s × 120s，1.06M 帧 |
| 握手延迟 | p50/p99 **0.83/1.36 ms** | 10k WS 容器 harness |
| 总线扇出 | **160k delivered/s、0 drop** | zmodu v0.43.15+ 批量写（2 peers，300B，queue≥count） |
| PG 写成本 | ~7ms CPU/条 | 单主库 ~1.1k msg/s 上限（实测） |
| 服务 RSS | 空闲 ~7MB；1.1k msg/s soak 峰值 23MB | 10 分钟无泄漏 |
| 全栈每 WS 连接 | ~146KB（4k 并发实测） | 含 auth/registry/会话上下文 |
| 可靠性 | 110 集成/契约测试、7 门禁 CI、238 路由 | — |

## 2. 竞品量级对比（公开口径）

| 产品 | 语言/形态 | 公开口径 | 与 zim 对比 |
|---|---|---|---|
| **OpenIM (Go)** | 10+ 微服务：MongoDB+Redis+Kafka+MinIO | 数千 msg/s 量级（集群） | **同口径下持平或更好**；zim 单二进制 + 单 PG |
| **goim (B站)** | Go 三层（comet/logic/job） | 生产百万长连接（多节点）；纯推送 100k+/s | 原始连接/推送数更高；**不含全业务链路**，运维面大 |
| **EMQX (Erlang)** | MQTT broker | 单节点宣称 1M+ 连接（~50KB/连接） | 空闲连接口径；无 IM 业务链路 |
| **WhatsApp 时代 Erlang** | 自研 | 单服务器 2M+ 连接 | FreeBSD + 大型机 + 极致调优，不可比 |
| **Centrifugo (Go)** | 推送为主 | 数万 msg/s | 推送口径 |
| **uWebSockets (C++)** | WS 库 | 极高吞吐/低延迟 | 是库不是 IM 产品 |
| **zim（我们）** | **单二进制 + 单 PostgreSQL** | 1.1k msg/s 全链路；10k WS/实例（容器）；160k 扇出 | **第一梯队**（全业务链路口径下） |

## 3. 逐项定位

### 强项（实测支撑）

1. **全业务链路口径下的单节点吞吐**：1.1k msg/s 包含 IM 的全部语义（持久化、
   会话维护、seq、多副本扇出、通知、离线队列）。多数竞品的公开数字要么是纯推送
   （goim comet、Centrifugo），要么依赖一整个存储集群（OpenIM 的 MongoDB+Kafka）。
2. **握手延迟**：p99 1.36ms，长连接服务的第一梯队水平。
3. **总线扇出**：160k delivered/s、0 drop——直接服务于 IM 语义（会话分组、
   per-peer 队列、指标），不是通用 pub/sub 的裸数字。
4. **运维复杂度**：单二进制 + 单 PostgreSQL vs 10+ 微服务 + 4 个存储组件。
   同等功能下部署面小一个数量级；CPU/内存直接换业务价值。
5. **服务内存效率**：核心 RSS ~7MB 空闲、23MB @1.1k msg/s（无 GC，无运行时）。
   Go/Erlang 同场景几百 MB 起。
6. **工程成熟度**：110 项集成/契约测试、七门禁 CI、确定性性能（无 GC 停顿）、
   编译期边界校验、PITR、任务租约。

### 差距（诚实清单）

1. **单节点连接数**：macOS 原生实测封顶 ~4,095（zmodu dispatch 层限制，
   [zmodu#24](https://github.com/chy3xyz/zmodu/issues/24)）；Linux 容器 10k/10k。
   Erlang/Go 极致实现每节点 10 万–百万连接（空闲口径）。**生产路径是 Linux +
   `ws_uring`（无 per-connection fiber），10k/实例为已验证目标形态**。
2. **每连接内存**：全栈 ~146KB、容器 harness ~300KB，vs goim/EMQX 的 10–50KB。
   优化点已知：`ws_buffer_pool_max`（zmodu BufferPool acquire 竞态修复前保持关）、
   裁剪每连接上下文。
3. **单 PG 写上限 1.1k msg/s**：分片路由（zent `StringShardRouter`/`PoolSet` 已可用）
   接线后按会话哈希水平扩展；这是 100 万用户前唯一的 zim 工程项。
4. **连接/业务未分层**：goim 式 comet（纯连接）+ logic（业务）分离未做；
   一体架构在 10 万 WS 内够用，超过需要拆层。

### 口径警示（比较前必读）

- **"100 万连接"类数字**：多为空闲 TCP/MQTT 连接（每条 ~50KB、0 msg/s）。
  我们的 10k 是每条 1 msg/s 持续 2 分钟的全协议负载——**口径更重**。
- **"百万 msg/s"类数字**：多为无持久化的内存推送。我们的 1.1k 包含写库/扇出/通知。
- 竞品数字基本是厂商/社区宣称，环境不可复现；我们的数字全部脚本化可复现
  （`scripts/load_test.py`、`ws-capacity-orbstack.sh`、`bench-bus-fanout`）。

## 4. 100 万用户容量规划（基于实测）

假设：10% 在线（100k WS）、0.05–0.1 msg/s/在线用户 → **峰值 3–6k msg/s、
15–30k pushes/s 扇出**。

| 角色 | 台数 | 规格 | 依据 |
|---|---|---|---|
| 网关（zim 实例） | **10–12** | 8 vCPU / 16 GB / 100GB NVMe | 10k WS/实例 + 20% 余量；每实例 30 条 DB 连接 |
| DB 分片（主+从 ×3–5） | **6–10** | 16 vCPU / 64 GB / 2TB NVMe | 每主库 ~1.1k msg/s；3–5 分片覆盖 3–6k msg/s |
| PgBouncer | 1–2 | 4 / 8 | transaction pooling；PG `max_connections ≥ 800` |
| LB/nginx（TLS） | 2 | 4 / 8 | least_conn + WS upgrade |
| 监控 | 1–2 | 4 / 8 | Prometheus/Grafana + 告警 |
| 对象存储 | S3 兼容 | — | 媒体 + WAL-G PITR |

**消息存储**：1M 用户 × 50 msg/天 ≈ 25GB/天 → 分区 + 保留清理 + PITR。

**扇出**：3–6k msg/s × 5 = 15–30k pushes/s → **zmodu 总线模式**
（LISTEN 上限 ~4k/s/副本）；12 节点全互连 = 每实例 11 peers < top-32 指标上限。

### 必备工程项（100 万用户前）

1. **分片接线**：`StringShardRouter`/`PoolSet` 按会话哈希 → 3–5 个 PG 分片
   （组件已可用，需接入 zent_db）；
2. **读写分离**：`ReadWritePool`（token/资料/会话列表走副本）；
3. **Linux 全栈 10k WS + 24h soak**（zmodu harness 已验证 10k；全栈未）；
4. **PgBouncer / max_connections**（12 实例 × 30 条 + 分片 + 后台）。

## 5. 升级路径

```
1M 注册 / 50k 在线 / 1–2k msg/s   → 6 网关 + 1 分片（单主）      ← 起步
1M 注册 / 100k 在线 / 3–6k msg/s  → 12 网关 + 3–5 分片 + 读写分离  ← 标准配置
>10k msg/s / 百人大群 / 多区域    → 20 网关 + 5–8 分片 + zmodu 总线 + PGMQ
```

每个阶段用 `scripts/load_test.py`（HTTP+WS 全链路）和
`scripts/ws-capacity-orbstack.sh`（Linux 连接容量）验证后再扩。
