# zmodu 分布式事件总线 vs PostgreSQL LISTEN/NOTIFY — 跨副本推送评估

> 状态：**评估 + 可编译原型**（默认行为不变，`[cluster] fanout = "postgres"`）。
> 版本口径：zmodu `v0.43.16`（本地 `~/zig_ws/zigmodu`）/ zent `v0.99.1` / Zig `0.17.1` / zim Phase 104（2026-12-10 复测）。
> 相关代码：`src/modules/ws_fanout.zig`（现状 + 调度）、`src/modules/ws_fanout_zmodu.zig`（新适配器）、
> `src/modules/config/model.zig` 的 `ClusterConfig`。
> 相关文档：[cluster-deployment.md](cluster-deployment.md)、[multi-region.md](multi-region.md)。

## 0. 结论（TL;DR）

**推荐：混合（hybrid），保持 `postgres` 为默认，把 zmodu 总线作为已落地的可选运输层。**

- 当前 1,082 msg/s 的真实峰值负载下，LISTEN/NOTIFY **不是瓶颈**：单副本 LISTEN 线程上限约
  4,000 通知/s（实测 0.25 ms/条的接收端回查），现有负载约 4 倍余量。
- zmodu 总线在同一台机器、3 副本拓扑下实测 **11,900 publish/s**（300 B，2 个对端，ReleaseFast），
  是接收端上限的 ~3 倍、当前负载的 ~11 倍；但它把每条跨副本消息的 **2 次 DB 往返降为 0**，并把
  “单线程 LISTEN”变成“每对端一个 fiber”。
- 因此：**不要为了吞吐现在就切**；切换的触发条件是明确的（见 §7 决策矩阵与 §8 触发阈值）：
  ① 持续跨副本 > ~2,000 msg/s/副本；② 大群扇出（>2,000 成员，NOTIFY 会被切成几十条串行处理）；
  ③ 扇出占满 DB 连接池 / 与业务查询抢主库；④ 需要把推送通道与主库故障解耦。
- **上游进度（2026-12-09，zmodu v0.43.13）**：
  - [#5](https://github.com/chy3xyz/zmodu/issues/5) / [#6](https://github.com/chy3xyz/zmodu/issues/6) /
    [#8](https://github.com/chy3xyz/zmodu/issues/8) **已修复（v0.43.12）**：共享密钥派生、`reuse_address`、
    DNS 拨号/发现。
  - [#7](https://github.com/chy3xyz/zmodu/issues/7) **Phase A 已落地**：`Node.refs` 快照 + 锁外写；
    实测 8 writers 7.7k → **12.0k publish/s**，max 延迟 759 ms → **33 ms**。`publish` 仍同步写，
    完整 per-peer 异步队列见 #11。
  - [#11](https://github.com/chy3xyz/zmodu/issues/11) **B/C/D 已落地（可选）**：`queue_capacity` 出站有界队列、
    `drop_oldest`/`drop_newest`/`disconnect`、bus 队列/丢弃 Prometheus 指标、投递语义文档。
    zim 已启用 `capacity=1024, drop_oldest`；500 条突发全部送达，20k 紧循环按设计丢旧帧。
  - [#12](https://github.com/chy3xyz/zmodu/issues/12) 官方路径为 **sidecar TLS/mTLS**，内置 TLS 仍 deferred；
    [#13](https://github.com/chy3xyz/zmodu/issues/13) 拨号重解析已落地，gossip DNS/SRV/成员联动仍未；
    [#14](https://github.com/chy3xyz/zmodu/issues/14) 容量契约文档已补，10k/50k 全量压测待做。
- **上游 issue 收官（2026-12-10，v0.43.16）**：
  zmodu [#15](https://github.com/chy3xyz/zmodu/issues/15)/[#17](https://github.com/chy3xyz/zmodu/issues/17)
  **v0.43.15 关闭**（`sendFramedBatch` 合并写 → 官方 harness 20k×300B、queue≥count **160k delivered/s、dropped=0**；
  sidecar `zig-offline/` + curl retry，上游 E2E 绿）；
  [#16](https://github.com/chy3xyz/zmodu/issues/16)/**[#21](https://github.com/chy3xyz/zmodu/issues/21)**
  **v0.43.16 关闭**（Phase 2：`durable_inflight_path` 持久化 inflight + `zmodu.SourceSeqGate` 接收幂等；
  `ack_v1` 能力协商 + 降级计数——zim 复测 mixed mesh “no ack_v1 → 立即 at-most-once、inflight=0”）；
  [#22](https://github.com/chy3xyz/zmodu/issues/22)/[#23](https://github.com/chy3xyz/zmodu/issues/23)
  **v0.43.16 关闭**（per-peer 指标 top-N by pressure + `bus_peer_metrics_omitted`；
  容量公式 `queue_capacity ≥ msg/s × backlog_s` + harness `--queue`/`QUEUE_MATRIX`——
  本机 matrix：queue 1024/4096/16384 在 20k 紧循环下按容量丢帧，queue=0 auto-size 160k/s）；
  **[#14](https://github.com/chy3xyz/zmodu/issues/14) 关闭**（10k WS：OrbStack 容器内
  **10,000/10,000 握手 + 1,060,000 帧 @1 msg/s×120s，0 错误**，握手 p99 **1.36ms**，
  RSS ≈ **2.98 GiB** / 10k fd，`connections_rejected_total=0`——zim x86_64 复现）。
  仅 #12（内置 TLS）保持 blocked（sidecar 为官方路径 + `allow_plaintext_cluster` 闸门）。
  zent [#7](https://github.com/chy3xyz/zent/issues/7)（**v0.99.0 已交付**：ReadWritePool/PoolSet
  副本/分片 circuit + 标签指标 + PG primary/replica E2E；zim 复测 197 passed / 80 skipped / 0 failed）。

## 1. 现状：`ws_fanout.zig` 的 LISTEN/NOTIFY 路径

机制（源码事实）：

| 项 | 现状 |
|----|------|
| 通道 | `zim_ws_push`（`ws_fanout.zig` 的 `const channel`） |
| 负载 | `{o:origin, c:conversationID, s:serverMsgID, n:isNotification, u:[userID]}`，**不含消息体** |
| 分片 | 120 个 userID/条（`users_per_notify`），PG NOTIFY 上限 8,000 B |
| 发送 | 每条一次 `SELECT pg_notify('zim_ws_push', $1)`（`publishOne`），走连接池 |
| 接收 | **单线程** `poll()`（1 s tick）→ `PQnotifies` 循环 → `handleNotification` |
| 接收端成本 | 每条通知一次 `SELECT ... FROM messages WHERE server_msg_id = $1`（`handleNotification`，迁移 022 有索引）+ 逐 user `hasLocalClient` + protobuf 推送 |
| 语义 | fire-and-forget（at-most-once）：LISTEN 断线窗口内的通知直接丢失；客户端重连后用 `GetMaxSeq` 补齐 |
| 依赖 | 只需要共享 PostgreSQL；无新端口、无新密钥 |

### 1.1 实测成本（本机，localhost，psql 循环 1,000 次，含 psql 自身 ~0.1 ms 开销）

| 操作 | 平均 |
|------|------|
| `SELECT i`（纯往返基线） | 0.117 ms |
| `SELECT pg_notify('chan', <300 B>)`（有活跃 LISTEN） | 0.124 ms |
| `SELECT ... FROM messages WHERE server_msg_id = $1`（接收端回查） | 0.253 ms |

即一条跨副本消息 = **发送端 ~0.12 ms + 每个接收副本 ~0.25 ms** 的阻塞 DB 工作，外加两次连接池
借还。300 B 的通知里 ~7 µs 是 PG 通知队列本身的开销，**成本几乎全在往返**。

### 1.2 并发瓶颈（按严重度）

1. **接收端单线程 + 每条一次 DB 查询**（`worker()` 的 poll 循环）。所有来源、所有会话的通知在
   一个线程里串行：0.25 ms/条 → **~4,000 条/s/副本**上限，且互相队头阻塞。单聊是 1 条通知/消息，
   所以这就是单副本跨副本单聊的硬上限；5,000 人大群一条消息 = 42 条通知 ≈ 10 ms 的全局阻塞。
2. **发送端 2 次 DB 往返/条**（notify + 接收端回查），占用与业务查询相同的连接池
   （`[database] max_conns`，本机 20、`deploy/config/cluster.yaml` 24）。1,000 msg/s 时约 2,000 次额外往返/s。
3. **主库耦合**：通知的排队/唤醒在主库上；主库抖动直接变成推送抖动，主库故障则推送全停
   （消息仍在库里，客户端重连可补齐）。
4. 8 KB 上限导致的“二次读取”是结构性的，不是实现问题——只要还用 NOTIFY 就必须回查。

## 2. zmodu 提供了什么（源码核对）

| 组件 | 规模 | 作用 |
|------|------|------|
| `core/DistributedEventBus.zig` | 6,141 行 | 跨节点 pub/sub（TCP + 可选 HMAC + 握手身份绑定） |
| `core/cluster/ClusterBootstrap.zig` | 1,347 行 | 门面：PeerDiscovery → Bus → Membership → Raft 一次性装配 |
| `core/ClusterMembership.zig` | 1,939 行 | gossip 成员表 / 健康状态（跑在 bus topic 上） |
| `core/cluster/RaftElection.zig` + `RaftTransport.zig` | 5,467 + 3,546 行 | 选主 + 复制（本评估**不使用**） |
| `core/cluster/NetworkTransport.zig` | 417 行 | 4 B 大端长度前缀分帧，`MAX_MESSAGE_SIZE = 1 MiB` |
| `core/cluster/PeerDiscovery.zig` | 387 行 | 静态 `"<id>@<host>:<port>"` 解析 |
| `core/eventbus/{WAL,DLQ,Partitioner}.zig` | — | 本地 WAL、失败死信、一致性哈希分区 |
| `messaging/MessageQueue.zig` | 254 行 | **不是** broker 客户端：`in_memory`/`nats` 只发布，`Consumer.subscribe` 只记 topic 名，**不适用** |
| `src/soak_cluster.zig` | 2,138 行 | 3 节点 soak：稳态**零丢帧/零重复**（按 writer 校验 seq 连续） |

### 2.1 传输与线上格式

```text
[4 B BE len][mac: 32][json]      配置了凭据
[4 B BE len][json]               无凭据（dev，start() 会 warn）
```

- **TCP only**（`std.Io.net`），无 QUIC、**无 TLS**：`docs/reference/DISTRIBUTED.md` §5 明确
  “plaintext + per-frame HMAC-SHA256，机密性不做”，要求集群端口位于可信 L2 / VPC，跨域必须 sidecar mTLS。
- **帧上限 1 MiB**，在缓冲前检查（`max_frame_size = NetworkTransport.MAX_MESSAGE_SIZE`）。
- 每条连接一次 **challenge-response 握手**（1 RTT，双向身份绑定），之后每帧 HMAC + 严格递增 `seq`
  → 重放门（`acceptSeq`）；`source` 从“自称”变成“连接事实证明”。
- 凭据三档：`cluster_secret`（共享 key，可冒充任意节点）/ `own_key + peer_keys`（按节点身份，推荐）/
  无凭据（dev）。支持运行期轮换（双 key 窗口）与撤销。
- ⚠️ **`cluster_secret` 对 bus 单独不可用**：它只把 bus 切到“已认证”路径，握手实际用 `own_key`
  签名、`peer_keys[id]` 验签（`bindInbound`/`bindOutbound`），只有共享 key 时 bus 会打印
  “credentials configured but no `own_key`: every inbound handshake will be refused”并**拒绝所有连接**。
  `ClusterBootstrap` 在 `cluster_secret` 模式下也只向 bus 转发 `setClusterSecret`（`own_key`/`peer_keys`
  仅在没有 `cluster_secret` 时转发）——即共享密钥集群的 bus 面是接不通的，这是上游的一个缺口。
  原型因此从共享 secret **派生**每节点密钥（见 §5.3），单配置项即可拿到身份绑定。

### 2.2 成员、失败与资源边界

| 项 | 值 / 行为 |
|----|-----------|
| 成员发现 | `PeerDiscovery` 静态列表；`ClusterMembership` gossip 可补充，但**跨主机发现无 DNS 解析**（框架已知限制：发现到的节点被记为 `127.0.0.1`+端口）→ 生产用静态 peers |
| 心跳 | 5 s（`heartbeat_interval_ms`） |
| 入站空闲上限 | 30 s（`inbound_idle_timeout_ms`，每个阻塞读） |
| 出站写上限 | 5 s（`outbound_send_timeout_ms`，原型改为 500 ms） |
| 连接超时 | 5 s（`connect_timeout_ms`） |
| 失败处理 | 连续 8 次写失败 → 该 peer 隔离（关 socket、后续 publish 跳过）+ 可进 DLQ；DLQ 重投 1 s/轮 |
| 自动重连 | **没有**：断线后条目保留 `socket == null`，`connectToNode` 对已注册 id 直接返回 → 必须 `disconnectNode` + 重连（原型 supervisor 5 s 扫一次） |
| 并发模型 | accept / 每连接 / 心跳各一个 fiber；`publish` 在**调用线程**同步扇出 |
| 发布锁 | **一把全局 `nodes_lock` 覆盖整轮扇出**（含阻塞写），文档明确这是正确性优先的取舍 |
| 有序性 | 单连接内 FIFO（seq 在写锁内打戳）；跨发送者无序（与 NOTIFY 相同） |
| 交付语义 | 默认 at-most-once；WAL 只做本地崩溃回放，DLQ 是进程内/本地 SQLite，**不是**跨节点至少一次 |
| 平台 | 集群面 POSIX-only（Windows 不编译） |
| 升级 | 滚动升级**无协商**（旧版本裸帧会被新版本拒绝） |

### 2.3 API 面（原型用到的全部）

```zig
var bus = try zmodu.DistributedEventBus.init(allocator, io, "zim-a"); // !Self，需稳定存储
bus.setClusterSecret(key32);                 // 或 setOwnKey + setPeerKey（按节点身份）
try bus.subscribe("zim.ws.push", onEvent);   // fn (NetworkEvent) void
try bus.start(17000);                        // 绑定 0.0.0.0:port（无 SO_REUSEADDR）
try bus.connectToNode("zim-b", addr);        // addr: std.Io.net.IpAddress
try bus.publish("zim.ws.push", json);        // 同步序列化 + 同步扇出
var snap = try bus.snapshotNodes(alloc);     // 安全遍历（复制）；defer snap.deinit()
bus.disconnectNode("zim-b");
bus.deinit();                                // stop() 会等 accept/连接 fiber
```

**`ClusterConfig`（`DistributedEventBus.zig:2834`，描述性结构体）**只需要：
`node_id: []const u8`、`listen_port: u16`、`seed_nodes: []SeedNode{ id, host, port }`、
`heartbeat_interval_ms: u32 = 5000` —— 即“我是谁、在哪个端口听、对端是谁”。它不被 `start()` 直接消费
（`start(port)` 只收端口，peers 靠 `connectToNode` 逐个建立），所以 zim 适配器只需解析 peers 后调用。

`ClusterBootstrap` 的 `BootstrapConfig`（真装配面）：`node_id`、`port`、`peers`
（`"<id>@<host>:<port>"`，多节点必须带 id，否则 `error.PeerIdRequired`）、`raft_cluster_size`、
`transport`、`cluster_secret` / `own_key` / `peer_keys`、`allow_*` 显式豁免、`snapshot_*`。
**原型只用裸 bus + 静态 peers**：不启用 Raft/Membership（zim 的租约选举已在 `zim_leases` 上解决）。

## 3. 微基准（本机 macOS 15.7.7 / x86_64，ReleaseFast，loopback，无凭据）

两个/三个 bus 在同一进程、真实 TCP、一个订阅者；`publish` → 对端回调的**单向**延迟。

| 拓扑 | payload | 并发 writer | publish/s | 平均单向 | 最大 |
|------|---------|------------|-----------|----------|------|
| 2 节点（1 对端） | 300 B | 1 | 31,800 | 0.14 ms | 6.6 ms |
| 2 节点 | 300 B | 4 | 31,900 | 0.31 ms | 60 ms |
| 2 节点 | 300 B | 8 | 32,600 | 0.41 ms | 217 ms |
| 3 节点（2 对端） | 300 B | 1 | **11,900** | 0.21 ms | 7.3 ms |
| 2 节点 | 4 KB | 1 | 11,500 | 0.20 ms | 13.5 ms |
| 3 节点 | 4 KB | 4 | 7,200 | 0.55 ms | 1,216 ms |
| 2 节点 | 32 KB | 1 | 2,200 | 0.68 ms | 28.4 ms |

读法：

- **单条 publish ≈ 30–40 µs/对端**（300 B）。3 副本即 2 次写，吞吐减半——这是“同步扇出 + 全局锁”的
  直接结果，不是网络带宽。
- **加 writer 不提吞吐，只抬尾部**：31.8k → 32.6k（1→8 writer），但 max 从 6.6 ms 涨到 217 ms。
  即 `nodes_lock` 把并发压成串行，队头阻塞体现在延迟而非吞吐。
- 与 zim 需求对照：当前真实峰值 1,082 msg/s（`docs/benchmark.md`）；3 副本总线余量 ~11×。
- 与 LISTEN 路径对照：接收端 4,000 条/s 上限 → 总线是 ~3×，且没有 DB 往返。

> 口径提醒：数字是 loopback + 无凭据（无 HMAC）。开 HMAC 后每帧多一次 SHA-256（~1 µs/300 B），
> 跨主机还要加 RTT；结论的量级不变。

### 3.1 v0.43.13 复测：#7 Phase A + #11 outbound queue

3 节点（2 对端），300 B，20,000 events，ReleaseFast：

| 模式 | writers | publish/s | 送达 | max |
|---|---|---|---|---|
| sync（默认） | 1 | 7,137 | 20,000/20,000 | 10.2 ms |
| sync | 8 | 12,038 | 20,000/20,000 | 33.2 ms |
| sync | 32 | 12,573 | 20,000/20,000 | 46.0 ms |
| outbox 1024 `drop_oldest` | 1 | 5,113 | 9,187/20,000（紧循环溢出） | 270 ms |
| outbox | 8 | 14,008 | 2,351/20,000 | 181 ms |
| outbox | 32 | 17,682 | 1,454/20,000 | 153 ms |
| outbox，500 条突发 | 1 | 21,810 | 500/500 | 58 ms |

读法：Phase A 后 sync 路径 8 writers 从 7.7k 提升到 **12.0k/s**、max 延迟 **759 → 33 ms**；outbox 让 publish
进一步解耦（17.7k/s），但**共享 drain 的送达上限约 6k/s/peer**（500 条突发实测），紧循环 20k 会按
`drop_oldest` 丢帧（设计如此，客户端 `GetMaxSeq` 补齐）。zim 当前 ~1k msg/s 在送达能力内；
10k msg/s 仍需 per-peer drain / 批量发送（#11/#7 后续）。

### 3.2 v0.43.14 `drain_batch` 复测（#15）

`drain_batch=64` 已落地（`OutboundConfig.drain_batch`，默认 1、上限 1024），框架专测通过；zim 在
zmodu fanout 启用 `queue_capacity=1024, drop_oldest, drain_batch=64`。但 loopback 微基准里**送达吞吐没有改善**：

| 模式 | peers | writers | publish/s | delivered | 备注 |
|---|---|---|---|---|---|
| outbox b=1 | 2 | 1 | 5,113 | 9,187/20,000 | 旧结果 |
| outbox b=64 | 2 | 1/8/32 | 3,499 / 11,158 / 13,701 | 9,600 / 2,560 / 1,536 | 紧循环，队列 1024 |
| outbox b=64 | 1 | 1 | 10,308 | 9,771/20,000 | 单 peer 也约 6k/s |

读法：当时看到的“约 6k/s”其实是 **1024 队列在 20k 紧循环下持续丢帧**后的**送达**吞吐，不是 drain
的物理上限；v0.43.15 的批量写 + queue≥count harness 已澄清（§3.3）。`snapshotPeerOutboxes` /
per-peer Prometheus 指标的单元专测通过，zim `/metrics` 已输出 `zim_ws_fanout_peer_*`。

### 3.3 v0.43.15 批量写 + #16 可靠投递复测

**#15 官方 harness**（`zig build bench-bus-fanout -Doptimize=ReleaseFast -- --batch 64 --count 20000`，
2 loopback peers，300 B，outbox 自动 ≥ count）：

| 模式 | published | delivered | dropped | delivered/s |
|---|---|---|---|---|
| batch=1 | 20,000（11 ms） | 20,000/20,000 | 0 | **160,000/s** |
| batch=64 | 20,000（10 ms） | 20,000/20,000 | 0 | **161,290/s** |

即 #15 的 ≥9.5k delivered/s 门槛已过（**160k/s**），且 `sendFramedBatch` 把多帧合并成一次 `writeFull`；
慢 peer 发送失败即结束本轮 batch，不再放大到 `batch × send_timeout`。zim 仍用 `queue_capacity=1024`
（1k msg/s ≈ 1s 缓冲）；20k 紧循环会丢帧是队列容量设计，不是 drain 上限。

**#16 at-least-once Phase 1**：`OutboundConfig.delivery = .at_least_once` + `ack_timeout_ms` /
`max_inflight` / `max_retries`；独立两节点检查（真实 TCP + 密钥）`RELIABLE ACK PASS hits=1 inflight=0`，
框架 `at_least_once` 专测 2/2 通过。默认仍 `at_most_once`；zim 未启用（IM 推送用 GetMaxSeq 补齐），
保留为需要强提醒时的 opt-in。

**#17 sidecar**：v0.43.15 Dockerfile 支持 `zig-offline/` tarball 与 curl retry，上游 E2E 已绿；本机
Docker build 的 55MB Zig 下载仍被网络截断，未能独立复跑（环境限制）。

## 4. 换成 zmodu 总线会改变什么

| 维度 | LISTEN/NOTIFY 现状 | zmodu 总线 | 变化 |
|------|-------------------|-----------|------|
| 每条跨副本消息的 DB 往返 | 2 次（notify + 回查） | **0** | 主库负载、连接池占用直接消失 |
| 负载体 | ≤ 8 KB，必须回查消息体 | ≤ 1 MiB，**消息体内联** | 64 KB 的消息、大群扇出一次装下 |
| 接收并发 | 1 个 LISTEN 线程（全来源串行） | 每对端 1 个 fiber | 无跨对端队头阻塞 |
| 推送延迟（p50） | ~0.4–1 ms（notify 往返 + 回查） | 0.14–0.28 ms（实测单向） | 小幅改善（亚毫秒级） |
| 通知顺序 | PG 提交序（单发送者内） | 单连接 FIFO（seq） | 等价 |
| 断线恢复 | LISTEN 重连（2 s 退避），窗口内丢失 | supervisor 5 s 重连，窗口内丢失 | 等价 |
| 依赖 | 共享 PG（已有） | **新端口 + 静态 peers + 密钥** | 运维成本上升 |
| 机密性 | PG 连接已有 TLS/认证 | 明文 + HMAC（需可信 L2） | 安全面扩大 |
| 主库故障 | 推送停 | 推送继续（消息写入仍停） | 隔离更好 |

**净收益的准确表述**：不是“更快”，而是**把推送通道从主库上摘下来**，并把大群扇出的串行成本
（42 条通知 × 0.25 ms）换成 3 个帧（× 30 µs）。延迟改善是顺带的、亚毫秒级。

## 5. 原型：`[cluster] fanout`（默认 `postgres`，行为不变）

### 5.1 配置（`config/config.yaml`）

```ini
[cluster]
fanout: "postgres"        # postgres | zmodu
node_id: ""               # 空 → [gateway] instance_id → 生成 zim-<hex>
port: 17000               # 总线监听端口（与 10000/10001 分开）
peers: ""                 # "<id>@<host>:<port>",逗号分隔；id 必填
secret: ""                # 64 hex = 32 B；空 = 裸帧（dev，启动 warn）
reconnect_ms: 5000        # supervisor 重连扫描
send_timeout_ms: 500      # 每对端写上限（总线默认 5000，太长）
```

`model.zig` 的 `ClusterConfig` 是同一组字段（默认值一致）；INI 解析与 legacy 缩进 YAML 回退都支持。

### 5.2 调度（`ws_fanout.zig`）

```zig
pub fn init() !void {
    const cfg = config_mod.getConfig();
    if (std.mem.eql(u8, cfg.cluster.fanout, "zmodu")) {
        zmodu_fanout.init(allocator, cfg) catch |err| {   // 任何失败 → 回退 postgres
            core.logJson(.{ .event = "ws_fanout_zmodu_init_failed", ... .fallback = "postgres" });
            return initPostgres();
        };
        g_mode = .zmodu; g_enabled = true; return;
    }
    ... // "postgres"（默认）/ 未知值 warn 后按 postgres
}
```

`publishMessage/publishNotification/publishKick` 按 `g_mode` 分流；`msg` 参数是本次新增的
**可选消息体**（`?sdkws.MsgData`），`postgres` 分支忽略它（8 KB 装不下），`zmodu` 分支内联。

### 5.3 适配器（`ws_fanout_zmodu.zig`，619 行，其中 ~90 行是测试）

- 线上格式（topic `zim.ws.push`，短键省带宽）：

```json
{"c":"si_a_b","s":"<serverMsgID>","n":false,"u":["b"],
 "m":{"sendID":"a","recvID":"b","groupID":"","clientMsgID":"..","serverMsgID":"..",
      "content":"{...}","seq":7,"sendTime":1700000000000,"contentType":101,"sessionType":1}}
```

- `m` 缺失时**回退到 `server_msg_id` 回查**（与 NOTIFY 路径逐字段一致）——滚动升级/旧发布者仍可投递。
- `onEvent` 跳过 `source_node == 本节点`（`publish` 也会派发给本地订阅者；发布方已经本地推过）。
- 2000 个 userID/帧（`users_per_frame`），300 B 的 ID ≈ 72 KB，加 64 KB 正文仍远低于 1 MiB。
- 身份：`[cluster] node_id` → `[gateway] instance_id` → 生成；peers 解析拒绝没有 `@id` 的条目。
- 密钥：一个 64-hex 主密钥 → 每节点派生 `key(node) = HMAC-SHA256(master, "zim-bus:" ++ node)`，
  本节点 `setOwnKey(key(self))`、每个对端 `setPeerKey(id, key(id))`。两边对同一 id 派生出同一
  密钥，因此握手成立，而**持有某个派生密钥无法冒充另一个节点**（共享帧 MAC 做不到这一点）。
  非法 64-hex **不会**静默降级——`init` 返回 `error.InvalidClusterSecret`，由调用方回退 postgres；
  配了多节点 peers 却没配 secret 时返回 `error.ClusterSecretRequired`（拒绝裸帧上线）。
  轮换主密钥 = 全副本协调更新（或用 bus 的 `rotateOwnKey`/`rotatePeerKey` 双 key 窗口）。
- supervisor：5 s 扫一次 `snapshotNodes`，对 `connected == false` 的 peer 先 `disconnectNode` 再
  `connectToNode`（总线本身不重连）。
- 关闭：`g_running=false` → join supervisor → `bus.deinit()`（内部等 fiber）。

### 5.4 已执行的验证

| 验证 | 结果 |
|------|------|
| `zig build` | ✅ 零错误 |
| `zig build test` | ✅ 107/107（新增 3 个纯解析/线格式用例 + 1 个引入块） |
| `zig fmt --check` | ✅ |
| 真实启动（临时配置：fanout=zmodu，端口 17055/17060/17061） | ✅ `ws_fanout_ready {"transport":"zmodu","port":17055}`，`Stopping module: ws_fanout` 干净退出 |
| 总线跨线程/跨节点投递 | ✅ 微基准 20,000 条全量送达（§3） |
| **2 副本真实 WS 端到端** | ✅ rx 的 WS 连 A，tx 经 **B** 的 `POST /msg/send_msg` 发消息 → A 收到 `reqIdentifier=2001` 推送且 protobuf 内含 rx（`errCode=0`，163 B） |
| supervisor 重连 | ✅ B 先 `ConnectionRefused`（A 尚未 bind）→ 5 s 内重试成功（`lsof` 双向 ESTABLISHED） |
| 鉴权 | ✅ 双方 `setOwnKey` + `setPeerKey` 后握手成功；无 `own_key` 时 bus 明确拒绝（见 §2.1） |
| 失败回退 | ✅ 非法 secret → `ws_fanout_zmodu_init_failed {fallback:"postgres"}` → LISTEN/NOTIFY 正常启动 |

## 6. 风险与代价

| # | 风险 | 影响 | 缓解 |
|---|------|------|------|
| R1 | **无 TLS**（明文 + HMAC），且无凭据时任何人可发布 | 集群端口可达即可注入/伪造（`source` 可任意） | 只放在 VPC/可信 L2；配置 `secret`（或 `own_key`/`peer_keys`）；k8s NetworkPolicy；跨域用 sidecar mTLS |
| R2 | **publish 仍同步写**（#7 Phase A 已锁外扇出；#11 outbox 可选） | 默认同步路径下 publish 与 socket 写耦合；outbox 模式已解耦 | 原型 500 ms 超时 + 8 次隔离；zim 启用 `queue_capacity=1024, drain_batch=64`；v0.43.15 批量写 160k delivered/s |
| R3 | ~~监听端口无 `SO_REUSEADDR`~~ **已修复 v0.43.12（#6）** | 重启/滚动发布期间不再 `AddressInUse` | 固定端口 `stop`→`start` 实测通过 |
| R4 | **无自动重连** | 对端断线期间跨副本推送丢失（与 NOTIFY 窗口等价） | supervisor 5 s 重连；客户端 `GetMaxSeq` 补齐 |
| R5 | **切换不是滚动兼容** | `postgres`/`zmodu` 混跑时，两种传输各推一半，另一半客户端收不到 | 切换 = **全副本协调重启**；或后续加“双发布”过渡模式 |
| R6 | at-most-once，DLQ 是进程内 | 与现状同语义，不引入新的丢失类别 | 保持 `GetMaxSeq` 补齐；如需强一致另做 PGMQ 回执 |
| R7 | 停机可能等 fiber（入站读上限 30 s） | 优雅停机最长 +30 s（心跳 5 s 通常更快返回） | systemd `TimeoutStopSec=40`；或调低 `inbound_idle_timeout_ms` |
| R8 | 新增运维面：端口、peers、密钥轮换、身份 id 稳定性 | 配错 = 推送静默失效（有日志） | 启动即校验（多节点无 secret 直接拒绝启动；非法 secret 回退 postgres 并打日志）；`/health` 增 `fanout` 字段（建议） |
| R9 | 平台：集群面 POSIX-only | 不能跑 Windows 副本 | zim 生产本就是 Linux |
| R10 | 框架耦合 6k 行子系统 + 无版本协商 | 升级需全量协调 | 只在触发阈值后启用；保留 `postgres` 回退 |
| R11 | ~~bus 的共享 secret 模式单独不可用~~ **已修复 v0.43.12（#5）** | `setClusterSecret` 派生 per-node key，`ClusterBootstrap` 始终转发 A-1 | 真实两节点握手 + 投递实测通过；原型继续使用显式派生密钥以保持布局稳定 |
| R12 | ~~共享 drain 送达上限~~ **已修复 v0.43.15（#15）** | `sendFramedBatch` 合并写，官方 harness 160k delivered/s、dropped=0；慢 peer 发送失败即结束本轮 batch | zim 仍用 `queue_capacity=1024`（~1k msg/s 足够）；20k 紧循环的丢帧是队列容量设计 |

资源占用：每对端 1 条长连接（2 副本 → 1 条；3 副本 → 2 条），1 MiB 最大帧缓冲按需增长，
心跳 5 s/条（~40 B），supervisor 1 线程，publish 零额外线程。

## 7. 决策矩阵（5 = 最好）

| 维度 | postgres NOTIFY（现状） | zmodu 总线 | PGMQ 体内联（第三方案） | 说明 |
|------|:----------------------:|:----------:|:----------------------:|------|
| 推送延迟 | 3 | 4 | 3 | 总线实测 0.14–0.28 ms；NOTIFY ≈ 0.4–1 ms |
| 主库卸载 | 1 | **5** | 2 | 总线 0 往返；PGMQ 仍要写队列 |
| 负载上限 | 2（8 KB，需回查） | **5**（1 MiB，内联） | 4（队列消息无 8 KB 限制） | 大群/大消息 |
| 接收并发 | 1（单线程） | **5**（每对端 fiber） | 2（仍需消费者） | |
| 顺序语义 | 4 | 4 | 3 | 都靠客户端 seq 收敛 |
| 运维简单度 | **5**（零新增） | 2（端口/peers/密钥） | 4（PG 内，但多一张表 + 消费者） | |
| 安全面 | **5**（复用 PG TLS/认证） | 2（明文 + HMAC，需可信网） | 5 | |
| 故障隔离 | 1（主库抖动=推送抖动） | **5** | 2 | |
| 吞吐天花板 | 2（~4k/s/副本） | **4**（~12k/s，2 对端） | 3 | |
| 实现/维护风险 | **5**（已跑了 6 个 phase） | 3（新依赖 + R2/R3/R5） | 3 | |
| 迁移成本 | **5**（0） | 4（配置开关，已实现） | 2 | |
| **加权 A（扩展优先）** | 2.05 | **4.45** | 2.80 | 见下方权重 A |
| **加权 B（风险/运维优先）** | **3.90** | 3.10 | 3.55 | 见下方权重 B |

权重 A（扩展优先）：延迟 15%、DB 卸载 25%、负载上限 15%、接收并发 15%、顺序 5%、运维 5%、
安全 5%、隔离 10%、吞吐天花板 5%。权重 B（风险/运维优先）：运维 25%、安全 20%、实现风险 20%、
延迟 10%、DB 卸载 10%、天花板 5%、隔离 5%、负载上限 5%。

结论：**按“今天的负载与团队成本”打分（B），现状仍是最优；按“跨副本吞吐成为瓶颈时”打分（A），
总线明显更优。** 这就是 hybrid 的理由。

## 8. 触发阈值（什么时候切）

任何一条成立即可评估切换（都可用 `/metrics` + PG `pg_stat_statements` 观测）：

1. 跨副本推送持续 > **2,000 条/s/副本**（LISTEN 线程 4k/s 的 50%），或 `ws_fanout` 相关
   `db_slow_query`（≥200 ms）开始出现。
2. 出现 **≥2,000 人** 的群且活跃（一条群消息 = ≥17 条通知串行处理）。
3. 连接池在推送高峰被挤占（`PoolExhausted` 或鉴权 503），且定位到 `pg_notify`/回查。
4. 需要“主库维护窗口内推送不停”（多区域/读写分离的前置条件，见 [multi-region.md](multi-region.md)）。

未触发时：**保持 `postgres`**，不要付 R1–R11 的成本。

## 9. 上线计划

| 步骤 | 内容 | 门禁 |
|------|------|------|
| 0 | （上游）`ListenOptions.reuse_address` 或绑定重试；per-peer 发送队列（解 R2/R3）；`ClusterBootstrap` 共享密钥模式转发 bus 的 `own_key`/`peer_keys`（解 R11） | zmodu PR/本地补丁 |
| 1 | 本原型（默认 postgres）+ 指标：`ws_fanout_publish_total/failed`、`peer_connected`、`deliver_latency_ms` | `scripts/ci.sh` 7 门禁绿 |
| 2 | 预发 3 副本 `fanout=zmodu`，跑 `scripts/cluster_ws_fanout.py` + `load_test.py`（含 2,000 人群） | 跨副本投递 100%，p99 不劣于 NOTIFY |
| 3 | 生产灰度（如需要）：先只让 1 个副本做**发布方**（其余仍 LISTEN）不可行（R5）→ 必须**全量协调重启**；因此灰度只能在预发完成验证 | 回滚 = 改回 `postgres` + 全量重启 |
| 4 | 观察 1 周：DB 往返计数下降、推送 p99、peer 断线次数 | 无回归再固化 |

回滚：`[cluster] fanout = "postgres"` + 全副本重启（配置热加载不覆盖该字段——`ws_fanout.init`
只在启动时读一次，属于“需重启”的配置项，与连接池/端口同类）。

## 10. 后续可选工作

- **双发布过渡模式**（`fanout = "both"`）：同时 NOTIFY + 总线，接收端按 `server_msg_id` 去重
  → 解决 R5，代价是双倍带宽/DB 往返，仅用于迁移窗口。
- **PGMQ 体内联**：NOTIFY 只发 id，消息体进 PGMQ，接收端 consume。零新端口，但仍是主库写。
- **`/health` 与 `/metrics` 暴露 fanout 模式与 peer 连接数**（运维可观测）。
- **上游建议**：`DistributedEventBus` 增加 `reuse_address`、绑定重试、per-peer 异步发送队列、
  以及 `publishAsync`（当前 `publish` 同步扇出，调用线程承担全部延迟）。

## 附：原型改动清单

| 文件 | 改动 |
|------|------|
| `src/modules/ws_fanout_zmodu.zig` | **新增** 适配器（init/订阅/发布/重连/回退 + 3 个纯单元测试） |
| `src/modules/ws_fanout.zig` | `[cluster] fanout` 分流；`publish*` 增加 `?sdkws.MsgData` 参数；失败回退 postgres |
| `src/modules/config/model.zig` | `ClusterConfig`（fanout/node_id/port/peers/secret/reconnect_ms/send_timeout_ms） |
| `src/modules/config/service.zig` | 默认值 + INI/legacy 两路解析 |
| `src/modules/config.zig` | 导出 `ClusterConfig` |
| `src/main.zig` | 6 处 `publishMessage/publishNotification` 传入 `msg_data`（postgres 分支忽略） |
| `src/tests.zig` | 引入适配器测试（107/107） |
| `config/config.yaml` | 新增 `[cluster]` 段（默认 `postgres`，行为不变） |
| `docs/README.md` | 文档索引新增本页 |
