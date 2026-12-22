# ZIM 性能基准

> 记录日期：2026-08-05。环境：macOS darwin/arm64（Apple Silicon），PostgreSQL 17（localhost），Debug 构建。
> 命令：`zig build bench && ./zig-out/bin/zim-bench`（进程内压测，PG 集成，每项 200 次迭代）。

## 结果

| 操作 | 吞吐 | 单次延迟 |
|------|------|----------|
| 登录（login） | 4 ops/s | ~229ms |
| 好友申请（friend request） | 1429 ops/s | ~0.7ms |
| 建群（group create） | 1942 ops/s | ~0.5ms |
| 发消息（message send） | 866 ops/s | ~1.2ms |

## 说明

- **login 极慢是预期**：每次登录做 PBKDF2-HMAC-SHA256 密码验证（安全哈希的固有代价）；实际生产登录频率低，可接受。优化方向：若需高吞吐可评估 argon2 参数调优或登录缓存，但会降低安全性，不建议。
- **message send** 含事务（消息插入 + 全部群成员会话同步，B6/Phase 51 后群消息会遍历成员 upsert）—— 大群（100+ 成员）发送会随成员数线性增长，优化方向：批量 upsert（多行 INSERT）。
- Debug 构建（无优化）—— ReleaseFast 预计提升数倍。

## ReleaseFast 对比（2026-08-06，zig build -Doptimize=ReleaseFast）

| 操作 | Debug | ReleaseFast | 倍率 |
|------|-------|-------------|------|
| 登录 | 4 ops/s | 75 ops/s | ~19x（PBKDF2 在优化构建下大幅加速） |
| 好友申请 | 1429 ops/s | 2597 ops/s | ~1.8x |
| 建群 | 1942 ops/s | 1770 ops/s | ~0.9x（200 次迭代噪声） |
| 发消息 | 866 ops/s | 664 ops/s | ~0.8x（同批噪声，建议更多迭代复测） |

> 生产应使用 ReleaseFast 构建（`zig build -Doptimize=ReleaseFast`），登录吞吐 19 倍提升是主要收益。

## Phase 87 复测（2026-11-21，zent TxClient 事务全量切换后）

| 操作 | 旧基线 (08-06) | 本轮两轮 | 结论 |
|------|---------------|----------|------|
| 登录 | 75 ops/s | 78 / 75 ops/s | 持平 |
| 好友申请 | 2597 ops/s | 1942 / 2667 ops/s | 持平（首轮噪声，次轮与基线一致） |
| 建群 | 1770 ops/s | 2632 / 2740 ops/s | **+49~55%** |
| 发消息 | 664 ops/s | 1111 / 1070 ops/s | **+61~67%**（旧值系噪声低估） |

- 发消息含事务（消息插入 + 会话同步，全部跑 zent TxClient 事务连接）——迁移后**零回归**，
  msg/group 提升来自批量会话 upsert + 机器状态波动下的稳定复测（基线文档当时已标注
  664 为噪声，建议复测）。
- 回归口径沿用：任一操作吞吐下降 >30% 需检查最近改动。

## 回归对比

以本表为基线：若某操作吞吐显著下降（>30%），检查最近改动是否引入查询膨胀/锁竞争（如事务范围扩大、N+1 查询）。

## 生产加固后基线（2026-12-02，zmodu v0.43.11 / zent v0.97.6）

> 环境：macOS Apple Silicon，PostgreSQL 17（localhost），**ReleaseFast**。
> 工具：`scripts/load_test.py`（真实 HTTP + WS，非进程内）。
> 配置：20 用户 / 10 对好友，20 并发线程，10s。

| 指标 | 结果 |
|------|------|
| HTTP `POST /msg/send_msg` 吞吐 | **1082 msg/s** |
| HTTP 错误率 | **0**（10,834 请求） |
| HTTP p50 / p95 / p99 | 17.3 ms / 29.4 ms / 39.4 ms |
| WS 握手 + 1001（150 连接 @15/s） | **150/150 成功**，0 错误 |
| WS 握手 p50 / p95 / p99 | 1.8 ms / 6.2 ms / 10.8 ms |

### 本轮性能修复

1. **legacy 连接池 8 → 64**（`db_postgres.MAX_POOL`）；池满时 `acquire` 改为 `Thread.yield`，不再空转烧 CPU。
2. **`exec` 去掉进程级互斥**：每条语句独占池连接，不再串行化所有写路径。
3. **zent 池 4 → 32**（`max_conns/2`，当时上限 32；当前代码上限为 16）：鉴权 token 查询走 zent，旧池在 700 req/s 时出现 `PoolExhausted`。
4. **鉴权 DB 错误不再映射为 401**：池/数据库故障返回 503，避免高负载下把用户全部登出。
5. **Token 验证缓存（10s TTL）**：每个 token 的鉴权查询从"每请求一次"降为"每 10 秒一次"；`forceLogout` 立即清空缓存。鉴权查询不再占用 zent 池热路径。

修复前同场景：690 msg/s、410 个错误（383 个 401 + 31 个 PoolExhausted）；修复后 **1082 msg/s、0 错误**。

> 说明：本机单进程在 200 并发 WS 时约有 160–180 条成功，属于 macOS 进程 fd/IO 上限，不是协议错误（150 连接稳定 0 失败）。生产用 systemd `LimitNOFILE=65536` / 容器 ulimit，并在目标 Linux 环境用 1.5× 目标连接数复测。

## 30s 稳定性压测（RSS 观测，2026-12-02）

- 20 线程持续发消息 30s：**32,983 条，0 错误，1,099 msg/s**，p50 17ms / p95 29ms / p99 36ms。
- 同时保持 50 条 WS 连接（`/ready` + 1001）：0 错误，p99 8.4ms。
- 进程 RSS：启动后 6.7 MB → 压测后 15.8 MB（+8 MB，含连接池/缓存预热）。
- 结论：30s 持续负载无错误、无线性增长迹象；生产前仍需按目标连接数做 ≥24h soak。

## 10 分钟 soak（2026-12-04）

> 环境：macOS 15.7.7 / Intel Core i9-9880H（x86_64）/ 16 GiB / PostgreSQL 18.3（localhost）
> 构建：**ReleaseFast**（`zig build -Doptimize=ReleaseFast`，zig 0.17.1，commit `0132c39`）
> 工具：`scripts/soak.sh`（真实 HTTP + WS，`--reuse-users` 稳定用户集）
> 产物：`/tmp/zim-soak-10min.csv`、`/tmp/zim-soak-10min.json`、`/tmp/zim-soak-10min.runs.jsonl`
> 服务日志：`/tmp/zim-soak-server.log`（324 MB，1.93M 行）

### 命令

```bash
cd src && ulimit -n 4096 && ./zig-out/bin/zim > /tmp/zim-soak-server.log 2>&1 &
SOAK_PID=$(pgrep -f zig-out/bin/zim)

SOAK_SECONDS=600 SOAK_USERS=20 SOAK_CONNS=100 SOAK_PID="$SOAK_PID" \
  SOAK_CSV=/tmp/zim-soak-10min.csv scripts/soak.sh
```

### 结果（soak PASS）

| 指标 | 结果 |
|------|------|
| 窗口 / 迭代 | 600 s / 11 次（每次 30 s 发送 + 连接阶段） |
| HTTP 发送 | **383,511 条**，**0 错误** |
| HTTP 吞吐 | **1,161.9 msg/s**（330.1 s 发送时间） |
| HTTP 延迟 | p50 7.26 ms（6.63–8.58）/ p95 11.16 ms（9.78–13.50）/ p99 中位 46.56 ms，**最差 66.06 ms** |
| WS 握手 + 1001 | **1,100/1,100 成功，0 错误**；p50 1.36 ms / p95 13.77 ms / p99 中位 33.02 ms（单次最差 164.62 ms） |
| RSS | 基线 6.7 MB → 首分钟 20.5 MB（预热）→ 峰值 23.4 MB → 结束 20.9 MB |
| RSS 增长 | 全窗口 +14.1 MB（预热为主）；**预热后 20,488 → 20,888 KB = +400 KB / 6 min ≈ +3.9 MB/h** |
| FD / 队列深度 | 56 个 fd（压测后）/ 0（pgmq 未安装，指标为空） |
| CPU | 稳态 95–106%（单核 + IO 饱和；`ps` 最后一条 1125.8% 为进程生命周期统计伪值） |

- **无泄漏迹象**：RSS 在首分钟后基本走平（20.4–23.4 MB 区间波动），没有逐分钟线性增长；FD 稳定在 56。10 分钟窗口只能排除快速泄漏，**不能替代 24h 资格验证**。
- **吞吐稳定**：每轮 1,014–1,314 msg/s，p99 无随时间恶化趋势（首轮 37.9 ms，末轮 40.4 ms，最差 66.06 ms）。

### 日志中发现的真实缺陷（未修改代码）

soak 的 HTTP/WS 错误计数为 0，但服务日志出现 **383,523 条** `ws_fanout_publish_failed` + 同数量 `db_exec_failed`（`err` 为空），10 分钟写满 **324 MB** 日志：

- `src/modules/ws_fanout.zig:127` 用 `execParams("SELECT pg_notify('zim_ws_push', $1)")` 发布跨副本事件；
- `src/modules/db_postgres/persistence.zig:178-190` 的 `execParamsOn` 只接受 `PGRES_COMMAND_OK`，而 `SELECT` 返回 `PGRES_TUPLES_OK`，因此每次发布都返回 `ExecFailed`，NOTIFY 实际从未执行。

影响：单实例消息投递（push 模块）不受影响，soak 仍 PASS；但**跨副本 WS fanout 在 HEAD 上是失效的**，`scripts/cluster_smoke.sh` 所断言的 LISTEN/NOTIFY 路径需要修复后复测。这是本轮 soak 发现的功能性缺陷（跨副本路径），不是内存泄漏，也不是吞吐回归。

其他日志计数（均非 soak 失败）：1,018 条 `users_pkey` 重复（`--reuse-users` 每轮重注册的预期行为）、3 条 `pgmq` 扩展缺失（指标查询）、1 条 `db_slow_exec` 211 ms、0 条 `db_slow_query`。

### 24h soak 未执行

由于时间/环境限制（单机共享 PostgreSQL，且需 24h 连续窗口），**本轮没有运行 24 小时 soak**；上面的 10 分钟结果不能作为 24h 稳定性/泄漏资格结论。24h 命令（默认窗口 86,400 s，建议独立数据库与磁盘余量）：

```bash
cd src && ulimit -n 8192 && ./zig-out/bin/zim > /tmp/zim-soak-server.log 2>&1 &
SOAK_PID=$(pgrep -f zig-out/bin/zim) SOAK_USERS=50 SOAK_CONNS=300 \
  scripts/soak.sh
```

生产环境应通过 systemd `LimitNOFILE=65536` / 容器 ulimit 提供 fd 余量，并按 `docs/soak.md` 的监控表观察 RSS 斜率、p99、队列深度与 WAL/磁盘。

## 10 分钟 soak 发现并修复：跨副本 fanout 实际未发送

- 10 分钟 soak（383,511 条、0 错误、1,161.9 msg/s、RSS 预热后基本持平）期间发现 `ws_fanout_publish_failed` 刷屏：
  `SELECT pg_notify(...)` 返回 `PGRES_TUPLES_OK`，而 `execParamsOn` 只接受 `PGRES_COMMAND_OK`，导致跨副本 NOTIFY 从未执行（单实例推送不受影响）。
- 修复：`ws_fanout.publishOne` 改用 `queryParams` 并释放结果行。
- 复测：`scripts/cluster_smoke.sh` → `CLUSTER FANOUT PASS`，两个实例日志中 fanout 错误为 0。

## 连接池等待修复：spin → futex（2026-12-08，Phase 95）

`db_postgres` 的 `acquire()` 原为 `tryLock + Thread.yield` 忙等：池满时调用线程烧 CPU，数据库工作反而被饿死。改为 `std.Io` futex 停车（`slot_waiters` 计数 + `release` 唤醒一个）后，同一台机器、同一客户端、`max_conns: 10`、30 users / 30 threads、10 s、ReleaseFast：

| 版本 | 发送 | ops/s | p50 | p99 |
|---|---|---|---|---|
| 旧 spin 池 | 161 | **14.6** | 2,108 ms | 5,970 ms |
| 新 futex 池 | 10,794 | **1,077.7** | 26 ms | 63 ms |

`max_conns: 20` 同条件（10 s）：1,089 ops/s、0 错误、p99 70 ms。连接池不再要求 `max_conns` 大于并发数才能不崩：30 并发 / 10 连接也能排队完成，吞吐接近 1k msg/s。

环境：macOS 15 x86_64、PostgreSQL 18.3（本机）、ReleaseFast、`scripts/load_test.py`；旧值在同一台机器上通过 `git show HEAD:src/modules/db_postgres/persistence.zig` 临时还原后测得（不是 Docker/cpuset 那组 46 ops/s 的数据）。

## WS 连接容量与全栈实测（2026-12-10，Phase 104–105）

### 配置项（新增）

| 配置 | 默认 | 作用 |
|---|---|---|
| `[gateway] ws_max_connections` | 20000 | 并发 WS 硬上限，超限 HTTP 503（`over_limit_response=.unavailable`） |
| `[gateway] ws_buffer_pool` | 0 | 共享 4KiB 读缓冲池；**默认 0**（per-connection alloc）——zmodu `BufferPool.acquire` 可取消锁在争用下会 `error.Canceled`，WS 读循环视任何池错误为致命（见 zmodu #25） |

### 全栈 10k WS 实测（macOS 本机，Intel i9，ReleaseFast）

10,000 个独立 token 用户（直接 INSERT `users` + `auth_tokens`，无 HTTP 注册/PBKDF2），
asyncio 客户端顺序握手（RFC6455 + `?sendID&token&platformID=1`）：

| 指标 | 值 |
|---|---|
| 握手速率 | **1,253/s**（8s 完成 10,000 次握手，101 全成功） |
| 存活（60s hold） | 受每 IP 握手限流影响（默认 30/s）——限流放开后验证 |
| 每 WS 连接 RSS | **~146 KB**（597MB / 4,079 并发，全栈含 auth/registry/上下文） |

### 已知平台限制

- **macOS 原生**：并发连接 ~4,095 封顶（zmodu dispatch 层，zmodu harness 同样 4,095/10,000；
  见 zmodu #24，shedding 静默无日志）。
- **Linux（OrbStack 容器，zmodu ws-capacity harness）**：**10,000/10,000、0 错误**，
  握手 p50/p99 **0.83/1.36 ms**，RSS ≈ **2.98 GiB / 10k fd**（≈300KB/连接），
  `connections_rejected_total=0`。**生产以 Linux + ws_uring 为主路径**（zmodu
  `use_ws_uring` 消除 per-connection fiber）。
- 100 万用户（≈100k 在线）容量规划见 [competitive-analysis.md](competitive-analysis.md).

### P4 lite：多 comet 负载 + 优雅下线（macOS 本机，Debug 构建）

`scripts/comet_load_smoke.sh`（1 logic + 2 zim-comet，确定性门禁冒烟，非极限压测）：
40 用户跨双 comet 并行握手 **831/s**（24 用户轮次 1471/s）、40/40 GetMaxSeq 经
comet→logic 往返、跨 comet 消息送达、comet1 SIGTERM 优雅下线后 comet2 存活 +
难民用户重连成功，logic 侧 handled 计数与预期一致（40+2 补帧）。登录并行 8 线程
40 用户 14.4s（Debug PBKDF2 为固有成本，ReleaseFast 约快一个数量级）。50k+/多机
横向容量仍以 Linux ws-capacity 证据为准（zmodu #14）。

### zent v0.99.5 适配复测（2026-12-21，ReleaseFast）

`scripts/load_test.py --users 20 --seconds 6 --conns 20 --ws-rate 10`（zent v0.99.5
默认 `statement_cache=true` + `reset_session_on_release=true`）：

| 指标 | 结果 |
|------|------|
| HTTP `POST /msg/send_msg` 吞吐 | **1,475 msg/s** |
| HTTP 错误 | **0**（8,854 请求） |
| HTTP p50 / p95 / p99 | 6.19 ms / 9.46 ms / 28.64 ms |
| WS 握手 + 1001 | 20/20，0 错误 |

A/B：`reset_session_on_release=false` 1,575 msg/s / p99 20.65 ms，约 6% 差距——zim
保留上游默认（租借连接释放即清会话状态）换取安全隔离；相对 Phase 92 的 1,082 msg/s
基线提升约 36%，无回归。

### Phase 124：消息热路径减往返 + 一键基准（2026-12-22，ReleaseFast）

三项热路径改动（单聊发送的同步 SQL 往返 9 → 5）：
- `sendOn` 把 `seq_conversations` upsert 与 `messages` INSERT 融合为单条
  数据修改 CTE（`WITH seq_alloc AS (INSERT ... RETURNING max_seq) INSERT ... SELECT ... FROM seq_alloc`）；
- 单聊会话同步由两次单行 upsert 合并为一条多行 upsert（发送者 + 接收者）；
- 单聊校验的双向黑名单 + 好友检查由 3 条 SQL 合并为 1 条 `EXISTS` 查询。

新增 `scripts/bench_http.sh [USERS] [DURATION] [THREADS] [CONNS] [WS_RATE]`：
自动 ReleaseFast 构建、临时配置（禁用 per-IP 注册限流、独立端口 10100/10101）
启动隔离实例并跑 `load_test.py`，结束清理进程；复现命令见脚本头部。

| 场景（`bench_http.sh` 参数） | 吞吐 | 错误 | p50 / p95 / p99 | WS |
|---|---|---|---|---|
| Phase 123 基线（20 用户 / 6s / 10 线程 / 20 连接） | 1,475 msg/s | 0 / 8,854 | 6.19 / 9.46 / 28.64 ms | 20/20 |
| **Phase 124 同参数**（`20 6 10 20 10`） | **1,596.6 msg/s**（+8.2%） | 0 / 9,586 | 5.81 / 8.93 / **16.23 ms** | 20/20 |
| 加压饱和（`40 10 40 40 10`） | **1,781.8 msg/s** | 0 / 17,857 | 19.53 / 35.29 / 107.16 ms | 40/40 |
| 4.4 分钟耐久（`20 262 10 20 10`，脚本 `SECONDS` 变量名 bug 意外触发；已改 `DURATION`） | **1,503.1 msg/s** | 0 / 393,825 | 5.78 / 8.28 / 38.81 ms | 20/20 |

结论：10 线程下 +8.2% 吞吐、p99 降 43%；40 线程压到单主库饱和约 **1.78k msg/s**
（p99 升至 107 ms，属队列等待），瓶颈仍是单 PostgreSQL 写事务/WAL；再上量级需按
[zent-sharding-plan.md](zent-sharding-plan.md) 接线分片（3–5 分片 ≈ 3–5×）。4.4 分钟
长跑 0 错误、无异常日志，但仍不替代 24h soak 资格验证。注：`load_test.py` 的
`--threads` 缺省为 `--users/2`（20 用户 = 10 发送线程），上文已按实际参数标注。

### Phase 125：第二波热路径 + 读路径 N+1 收敛（2026-12-22，ReleaseFast）

- **认证/日志/订阅热路径**：`authMiddleware` 校验 token 后把调用者写入请求属性
  `auth_user_id`，`helpers.getAuthenticatedUserID` 直接读取（每请求 1 次 token 缓存查询，
  不再二次解析）；bot `.message_sent` 订阅对无 `bot_` 负载直接跳过 JSON 解析；
  `main.onMessageSent` 删除每消息 `[EventBus] Message sent` info 日志。
- **群消息热路径**：发送校验 `groups LEFT JOIN group_members` 单查询 `sendGuard`
  （3→1，保持 NotFound/Banned/Dismissed/Muted/NotMember/SenderMuted 顺序）；会话扇出与
  WS/通知推送改用轻量 `getMemberIds`（只取 user_id，无 users JOIN）。
- **会话/好友/JSSDK 读路径**：`get_sorted_conversation_list` 冒泡改 `std.mem.sort`，
  群资料+人数一次 `getGroupWithMemberCount`（替换每群 2 查询）；好友指定资料用
  `StringHashMap` 索引 + `getUsersByIds` 单条 `IN` 批量查询（去 O(N·M) 与 N 次
  `getUser`）；JSSDK 单聊用户批量预取。
- **顺带修复既有 bug**：`parseGroupRow` 把带 COUNT 列的 `get`/`getJoinedGroups` 行
  按无 COUNT 布局解析，导致 `create_time`/`updated_at`/`member_count` 错位——统一把
  COUNT 放行尾并按可选第 18 列解析，新增回归测试。

| 场景（`bench_http.sh`） | 吞吐 | 错误 | p50 / p95 / p99 | WS |
|---|---|---|---|---|
| 单聊（20 用户 / 6s / 10 线程 / 20 连接） | **1,602.5 msg/s**（Phase 124: 1,596.6） | 0 / 9,619 | 5.92 / 8.67 / **14.41 ms** | 20/20 |
| 群聊（`MODE=group`，20 人群 / 10s / 10 线程） | **183.9 msg/s** ≈ **3,678 会话行 upsert/s** | 0 / 1,846 | 39.21 / 153.25 / 229.42 ms | 20/20 |

群聊每条消息向 20 个成员会话做多行 upsert（20× 写放大），10 线程下单主库队列等待明显
（p99 229 ms）；单聊 p99 从 16.23→14.41 ms。群聊模式为后续 zent 分片/批量调优提供基线。
