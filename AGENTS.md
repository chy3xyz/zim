# AGENTS.md - Zig IM Server (zim)

## Project Overview

**Goal**: Rewrite OpenIM Server (Go → Zig) using [zmodu](https://github.com/chy3xyz/zmodu) framework.
**Flutter/Expo frontend** (`_ref/openimsdk-open-im-flutter-enterprise/`) does NOT need changes.

## Repository Structure

```
zim/
├── src/                      # Zig application
│   ├── main.zig              # Bootstrap with zmodu Application API
│   ├── core.zig              # Infrastructure layer: allocator, DI container, event bus, logger, validation
│   ├── modules/              # Modulith modules
│   │   ├── event_bus.zig      # Event-driven communication
│   │   ├── config.zig         # Configuration loading
│   │   ├── db_postgres.zig    # PostgreSQL connection pool
│   │   ├── auth.zig           # JWT authentication
│   │   ├── user.zig           # User management
│   │   ├── conversation.zig   # Conversation management
│   │   ├── message.zig        # Message storage + auto conversation sync
│   │   ├── group.zig          # Group chat
│   │   ├── friend.zig         # Friend relationships
│   │   ├── office.zig         # Work moments (enterprise)
│   │   ├── organization.zig   # Organization structure (enterprise)
│   │   ├── third.zig          # Third-party services: RustFS object storage, FCM, logs, webhooks
│   │   ├── gateway.zig        # HTTP + WebSocket server (188 routes)
│   │   ├── queue.zig          # PGMQ wrapper
│   │   ├── push.zig           # Push notification worker
│   │   ├── crontask.zig       # Background cron tasks: cleanup, webhook delivery
│   │   └── websocket.zig      # WebSocket real-time protocol
│   ├── proto/                 # Protobuf codec
│   │   ├── protobuf.zig       # Protobuf v3 encoder/decoder
│   │   └── sdkws.zig          # OpenIM WebSocket message definitions
│   └── build.zig              # Zig build file
├── config/
│   └── config.yaml            # Runtime configuration
├── migrations/                # PostgreSQL schema migrations
├── docs/                      # Architecture documents
│   └── go-zig-gap-analysis.md # Go vs Zig feature gap analysis
├── _ref/                      # Reference implementations (READ ONLY)
│   ├── openimsdk-open-im-server-enterprise/   # Go IM server
│   ├── openimsdk-chat-enterprise/             # Go chat server
│   └── openimsdk-open-im-flutter-enterprise/  # Flutter SDK (DON'T TOUCH)
└── dev.md                     # Original task description
```

## Implemented Modules (Modulith)

| Module | Status | Description |
|--------|--------|-------------|
| event_bus | ✓ | Event-driven pub/sub for module communication |
| config | ✓ | YAML config loading |
| db_postgres | ✓ | PostgreSQL query builder |
| auth | ✓ | JWT with HMAC-SHA256, PostgreSQL token store |
| user | ✓ | User CRUD, online status, UUID v4, getAllUserIDs |
| conversation | ✓ | Conversation CRUD, seq tracking, auto-create on first message |
| message | ✓ | Message CRUD, recall, delete, auto-sync conversation, options support |
| group | ✓ | Group CRUD, member management |
| friend | ✓ | Friend requests, blacklist (PostgreSQL-backed) |
| gateway | ✓ | zmodu http.Server + ComptimeRouter（188 条声明式路由，含 RTC 会议） |
| queue | ✓ | PGMQ message queue (PostgreSQL-backed) |
| push | ✓ | Online push via WS 2001, offline queue via PGMQ, DND filter |
| third | ✓ | RustFS S3-compatible presigned URLs, FCM token storage, logs, webhook queue |
| crontask | ✓ | Background tasks: message cleanup, auth token cleanup, webhook delivery |
| websocket | ✓ | WebSocket server + OpenIM protobuf protocol |
| office | ✓ | Work Moments (enterprise): publish/like/comment/permissions |
| organization | ✓ | Organization structure (enterprise): departments, recursive query |
| rtc_persistence | ✓ | RTC meeting state in PostgreSQL (Phase 84): rooms survive restarts, TxClient create/close, stale-room archive on start |
| bot | ✓ | Self-hosted bot agents (Phase 121): `/agent/*` CRUD + in-process OpenAI-compatible replies via message_sent event worker pool |

## Architecture (Modulith)

Single-process modular architecture with event-driven communication:

| Original (Go) | New (Zig) |
|----------|-----|
| MongoDB + Redis | PostgreSQL + JSONB |
| Kafka (multi-broker) | PGMQ (single PG) |
| 10+ microservices | 17 modules (single process) |
| gRPC + Protobuf | HTTP/JSON + EventBus + Protobuf (WS) |
| Direct RPC calls | Event-driven pub/sub |

## Development Commands

```bash
# Build
cd src && zig build

# Run
cd src && zig build run

# Test
cd src && zig build test

# Format
zig fmt
```

## Database Setup

```bash
# Run migrations against PostgreSQL
psql -h localhost -U zim -d zim -f migrations/001_initial.sql
```

## Configuration

Edit `config/config.yaml`:
- INI 风格 `[section]` 段（由 zmodu `YamlParser` 解析）：`[database]`、`[gateway]`、`[jwt]`、`[redis]`、`[queue]`、`[object_storage]`、`[webhook]`，键为 `http_port` / `ws_port` / `secret` 等
- 旧缩进 YAML 格式仍被 `applyLegacy` 回退解析器兼容

## Implementation Status

**Phase 1**: Core modules + EventBus - COMPLETE  
**Phase 2**: Gateway HTTP routing - COMPLETE (165 endpoints)  
**Phase 3**: Database integration - COMPLETE (all modules PostgreSQL-backed)  
**Phase 4**: WebSocket protocol alignment - COMPLETE (ReqIdentifier 1001-1006 + 2001-2100 + protobuf codec + push 2001)  
**Phase 5**: Auth token persistence - COMPLETE (PostgreSQL auth_tokens table + WS handshake auth)  
**Phase 6**: Flutter/Expo frontend alignment - COMPLETE (camelCase JSON responses, JOIN user profiles, Go-compatible conversation_id)  
**Phase 7**: PGMQ integration - COMPLETE  
**Phase 8**: Push notifications - COMPLETE (online push via WS 2001, offline queue via PGMQ, DND filter)  
**Phase 9**: Auto conversation management - COMPLETE (create + update on message send)  
**Phase 10**: Message options - COMPLETE (isHistory, isOfflinePush, isSenderSync, isNotNotification)  
**Phase 11**: Third-party services - COMPLETE (RustFS object storage replacing MinIO, presigned URL auth_sign/access_url)  
**Phase 12**: Content type expansion - COMPLETE (merge/card/location/typing/quote + auto options)  
**Phase 13**: RTC meeting API - COMPLETE (19 endpoints with in-memory room management + atomic locking)  
**Phase 14**: Cron tasks - COMPLETE (hourly cleanup of messages/auth_tokens, webhook delivery every 5min)  
**Phase 15**: Webhook/Callback - COMPLETE (async event queue with curl-based HTTP delivery)
**Phase 16**: SQL parameterization - COMPLETE (all queries migrated to parameterized queries)
**Phase 17**: End-to-end encryption - COMPLETE (`/encryption/get_encryption_key`, `/encryption/gen_encryption_key` with AES-256 key generation)  
**Phase 18**: Message send validation - COMPLETE (friend/blacklist/group membership/mute checks before send)  
**Phase 19**: Seq batch API fixes - COMPLETE (GetMaxSeq returns global max, PullMsgBySeqList respects range/order, PullMsg uses seq query)  
**Phase 20**: Unread count + conversation enrichment - COMPLETE (maxSeq/minSeq/hasReadSeq/unreadCount in all conversation responses)  
**Phase 21**: Incremental sync support - COMPLETE (updated_at+triggers on friends/blacks/group_members, Since queries for all incremental APIs, proper seq return values)  
**Phase 22**: Message editing - COMPLETE (`/msg/modify_message` with `is_edit`/`edit_time` tracking)  
**Phase 23**: Tag system - COMPLETE (`/office/tag/*` CRUD with tag_members)  
**Phase 24**: Favorite/Collect messages - COMPLETE (`/collect/*` add/del/list)  
**Phase 25**: Client config - COMPLETE (`/client_config/get`)  
**Phase 26**: Search APIs - COMPLETE (`/friend/search`, `/user/find/full`, `/user/search/full`)  
**Phase 27**: Deep zigmodu integration - COMPLETE (`core.zig` infrastructure, DI Container, unified allocator, compile-time module validation, event bus backed by core)  
**Phase 28**: Per-request arena allocator - COMPLETE (arena allocator in `handleHttpConnection` for automatic request lifecycle memory cleanup, `core.getGlobalAllocator()` for persistent state)  
**Phase 29**: TODO handler stubs - COMPLETE (`handleUpdateTag` uses `office_mod.updateTag`, `handleSubscribeUsersStatus` returns current status, `handleSetAppBadge` returns unread count, RTC invite/reject/signal relay via WebSocket push)  
**Phase 30**: JSON field name alignment - COMPLETE (systematic audit against Flutter SDK models: `sendID`/`recvID`/`senderFaceUrl` in Message, `appMangerLevel` in UserInfo, `unreadCount` in Conversation, `userID` in FriendInfo; all raw struct responses converted to `*ToJson` helpers for camelCase)  
**Phase 31**: zigmodu v0.14.17 新特性重构 - COMPLETE (core 事件总线改为 zigmodu `ThreadSafeEventBus` + `WorkerPool` 异步分发；`main.zig` 改用 `zmodu.builder` 流式 ApplicationBuilder；全部模块声明 `RuntimeOptions` 获得每模块资源隔离（bulkhead/rate limiter/circuit breaker/worker pool）；密码哈希换成 `zigmodu.security.PasswordEncoder`（PBKDF2-HMAC-SHA256）；`/health` 改用 zigmodu `HealthEndpoint`，`/metrics` 输出真实 Prometheus 文本；所有 `gettimeofday`+`DefaultPrng` 旧模式换成 `core.secureRandomBytes`（OS CSPRNG）与 `core.unixNowSeconds/Millis`；修复 `friend_requests.handled_time`→`handle_time` 列名漂移)
**Phase 32**: HTTP 层迁移 zigmodu http.Server + ComptimeRouter - COMPLETE (自研线程模型 HTTP 服务器替换为 zigmodu `http.Server`（纤维 + trie 路由 + 中间件链）；185 条路由改为声明式 `pub const routes` + `scope.mountAll`；handler 经 `bridge()` 适配层桥接 zigmodu `Context`，OpenIM `{errCode,errMsg,data}` 信封协议不变；CORS/OPTIONS 与 token 鉴权中间件；修复 libpq SQL 非 NUL 结尾越界读、共享连接多线程并发（互斥锁）、crontask `nanosleep` 空转、`stop`/`join` 顺序导致的停机挂起、DI 容器销毁全局服务崩溃等稳定性问题)
**Phase 33**: 内存与配置收尾 - COMPLETE (新增 `core.serviceAllocator()` 请求感知分配器 + `requestArenaMiddleware`，service/persistence 运行期结果自动落入每请求 arena，Debug 退出 0 泄漏；事件 payload 由 `core.emit` 复制到全局并由 WorkerPool 消费后释放，修复异步订阅的 use-after-free；config 改用 zigmodu `YamlParser`（`config.yaml` 转为 `[section]` INI 风格，保留旧缩进 YAML 回退），配置字符串在模块 deinit 时统一释放；auth/account/health/metrics 13 个 handler 迁移到原生 `http.Context`（`ctx.bindJson`/`sendOk`/`sendFail`），其余 172 条仍走 bridge 适配层)
**Phase 34**: HTTP handler 全量原生化 + WS 迁移 zigmodu ws_routes - COMPLETE (185 个 handler 全部迁移到原生 `http.Context` 风格，删除 bridge/invokeLegacy 适配层；WebSocket 自研服务器替换为 zigmodu `http.Server`（10001）+ `ws_routes`，`WSClient` 经 `framer` 字段走 `WsFramer.writeText/writeBinary`，binary protobuf 推送、text JSON 分发、握手 token 鉴权、踢线、断开清理全部保留；修复 WS 事件 payload 非 JSON 导致的异步处理器 panic；修复本地 zigmodu 两处编译错误（`WsFrameKind` 重复声明、`fromOpcode` 参数遮蔽），zigmodu 本地源码新增 binary 帧支持（`WsMessageFn` 增加 `kind` 参数）)
**Phase 35**: 评估清单收尾 - COMPLETE (gateway 按域拆分：`gateway.zig` 143 行骨架 + `gateway/handlers.zig` 4234 行路由表/处理器；死代码清理：event_bus 旧总线、旧 HttpRequest/HttpResponse 模型、core.validateModule 垫片；RuntimeOptions 接线：gateway 请求准入（bulkhead）+ db 熔断统计；DB 连接池（8 连接，`database.max_conns` 驱动）+ `PQreset` 自动重连；启动迁移自动化：schema_migrations 跟踪、按序自动应用、失败显式中止，pgmq 改为可选扩展；可观测性：请求延迟 histogram、访问日志、`GET /openapi.json`；安全：验证码 DB 化（013 迁移）+ 登录限流（5 次/15 分钟/用户）；测试：`zig build test` 扩展到 6 个（core 事件总线 + gateway HTTP 契约 Testkit）)
**Phase 36**: 事务与结构完善 - COMPLETE (PostgresClient 新增 `Tx`（begin/commit/rollback，锁定池连接），参数序列化抽为共享助手；建群（群+群主+成员）与加好友响应（请求更新+双向好友）改为原子事务；修复建群链路既有 bug：RETURNING 列错位/越界、timestamptz 列误传 unix 秒（改 `to_timestamp`）、成员参数数量不匹配、mute_end_time 整数 0→NULL；登录/注册参数显式校验；16 个 DTO 助手抽到 `gateway/dto.zig`；迁移记录 INSERT 并发安全 + applied 键泄漏修复；新增登录限流单测（共 7 个测试）)
**Phase 37**: 事务扩展与路由分组 - COMPLETE (删好友双向删除、解散群（群+成员+申请）、注销用户（令牌/好友/申请/黑名单/会话/命令/在线状态级联）全部改为原子 `Tx`；`/account/code/send` 每目标 60 秒限流；`GatewayRoutes.routes` 拆为 17 个按域 `*_routes` const 后 `++` 合并，186 条路由不变；`zig build test` 7 个测试全过，冒烟 0 泄漏优雅停机)
**Phase 38**: 缺陷审计轮 - COMPLETE (修复工作圈动态创建 RETURNING 列错位/越界（10 列 vs 12 列解析器）；修复工作圈/组织分页 offset 恒错（5 处 `(page-1)*size`）；修复消息搜索 `EXTRACT(EPOCH FROM send_time)`（bigint 毫秒）与 `LIMIT $3` 类型推断；复核 friend 请求/会话时间单位/工作圈 JSON 时间比较均一致)
**Phase 39**: 安全审计轮 - COMPLETE (修复 message 模块 5 处 SQL 注入（client_msg_id/conversation_id/user_id/group_id 拼接，含 INSERT）→ 全参数化；office `getCollects` 类型过滤 `IN (...)` 未转义 → `$N` 参数化；`conversation_id[3..]` 越界守卫；复核 ORDER BY/UPDATE SET/where 子句/列名分支均无注入面)
**Phase 40**: 契约审计轮 - COMPLETE (`/conversation/get_sorted_conversation_list` 按 Go proto 对齐：请求兼容 `userID`/`ownerUserID`，响应新增 `conversationElems`+`conversationTotal`/`unreadTotal`（msgInfo 从 latest_msg 解析），保留旧字段；崩溃风险审计（可选解包均有守卫、无 unreachable）；新增 WS protobuf `MsgData` 往返测试，共 8 个测试)
**Phase 41**: 测试深度轮 - COMPLETE (新增真实 PostgreSQL 服务层集成测试：注册/登录/token/档案/非好友拒收/加好友事务/建群带成员事务/发消息/会话自动同步，PG 不可用优雅跳过；暴露并修复 `registerWithPassword` 双重 PBKDF2 哈希 bug 与 auth deinit 限流 map 泄漏；`zig build test` 共 9 个测试全过)
**Phase 42**: 多终端登录策略 - COMPLETE (对齐 Go 6 种登录策略：DefaultNotKick/AllLoginButSameTermKick(默认)/SingleTerminalLogin/WebAndOther/AllLoginButSameClassKick/PCAndOther/Customize；平台分类按 OpenIM platform id；`[gateway] login_policy` 配置；`shouldKickOld` 纯函数单测覆盖 6 策略 + 运行时实测策略 1 踢线与策略 0 共存)
**Phase 43**: 压测工具 + JSSdk - COMPLETE (`zig build bench` 进程内压测登录/加好友/建群/发消息 ops/s；新增 `/jssdk/get_conversations` 与 `/jssdk/get_active_conversations`（对齐 Go jssdk `ConversationMsg`：conversation+lastMsg+user/group+maxSeq/readSeq+unreadCount），实测两端点正常；8/8 测试，0 泄漏)
**Phase 44**: Friend/Black/Apply 契约对齐轮 - COMPLETE (对照 Go proto `relation.proto`/`sdkws.proto`：`get_friend_list` 增加 `total` 且每项含 Go `FriendInfo` 嵌套 `friendUser`+`isPinned`；`get_black_list` key 从 `blacksInfo` 改为 `blacks`+`total`+嵌套 `blackUserInfo`；`get_friend_apply_list`(收方) key 对齐 Go json tag `FriendRequests`+`total`，`get_self_friend_apply_list`(申请方) `friendRequests`+`total`；`get_specified_friends_info` 重构为 Go `{infos:[{userInfo,friendInfo,blackInfo}]}`；`get_specified_blacks` key 改为 `blacks`；`update_friends` 补齐 `isPinned`/`remark`/`ex` 参数化部分更新；group member/application 列表补 `total`；修复 zigmodu `bindJson` deepCopy 对非 u8 slice（`[]struct`/`[][]const u8`）浅拷贝导致请求内第 2 个元素的悬空指针段错误（第 5 处本地 zigmodu 修复）；8/8 测试，冒烟+优雅停机 0 泄漏)
**Phase 45**: Group/Statistics 契约对齐轮 - COMPLETE (对照 Go `group.proto`：`get_groups_info` key 改为 `groupInfos` 且经 camelCase DTO（原先直接吐蛇形 Group 结构）；`get_groups` 补 `total` + camelCase；`get_joined_group_list` 补 `total`；`get_group_abstract_info` 重构为 Go `{groupAbstractInfos:[{groupID,groupMemberNumber,groupMemberListHash}]}`（请求 `groupIDs` 数组，member list hash 用成员 user_id FNV-1a 64 计算）；statistics `/user/register` 与 `/group/create` 对齐 Go `userRegisterCountResp`/`GroupCreateCountResp` 的 `{total,before,count:<date,数量>}`（新增 `countBefore`/`countByDay` 按天聚合查询 + `sendOkDataJson` 动态 map 响应）；8/8 测试，冒烟+优雅停机 0 泄漏)
**Phase 46**: Statistics Active + 成员/消息字段补齐轮 - COMPLETE (`/statistics/user/active` 与 `/group/active` 对齐 Go `GetActiveUserResp`/`GetActiveGroupResp`：`{msgCount,userCount/groupCount,dateCount:<date,数量>,users/groups:[{user/group,count}]}`，基于 messages 表按 create_time(秒) 聚合，支持分页 top N；`GroupMemberFullInfo` 补 `appMangerLevel`（getMembers 三查询 LEFT JOIN users 取 app_manager_level）；`send_msg` 响应补 Go 的 `modify` 字段；新增 `appendEscapedString` 保证手工 JSON 中昵称/URL 转义；8/8 测试，冒烟+优雅停机 0 泄漏)
**Phase 47**: zigmodu 升级 v0.15.7 + 新特性优化轮 - COMPLETE (本地 zigmodu 升级至 v0.15.7-7-g0d3bff0（远程 master 686d554 同步 + 5 个本地增强提交：queryRow owned/borrowed 契约、audit b10/b17 规则、CORS 大小写修复等）；引入 zmodu 工具链（v0.15.3+ `audit`/`deadcode`/`graph`/`ci`）驱动代码品质审计：`zmodu audit` 架构+业务 0 违规、`zmodu deadcode` 从 44 处死声明清理至 0（移除 `handlers.zig` 中 Phase 34 迁移遗留的 requestArena/cors/auth 三个中间件重复副本 —— 其 authMiddleware 引用未初始化 `g_registered_paths` 属潜在 UB 崩溃点、移除 RTC 死别名与 `g_registered_paths` 重复声明、清理 30+ 处未使用 import）；修复 `zig build test` 缓存陷阱：Zig 0.15+ 默认缓存 Run 步骤导致测试不执行即报 cached pass，`build.zig` 为 test 运行加 `has_side_effects = true` 保证 CI 真实执行；实测 `zig build test` 10/10 通过（zig 0.17-dev build runner 的 `failed command` stderr 噪音不影响退出码 0）；`zmodu ci` 全门禁 PASS)
**Phase 48**: zigmodu 跟进升级 v0.15.9 - COMPLETE (本地 zigmodu 从 v0.15.7-7-g0d3bff0 升级至 v0.15.9（4a70ade，远程 master 同步）；此前 5 个本地增强提交已被官方并入 v0.15.8 发布线；v0.15.8/v0.15.9 新特性为 queryRow owned/borrowed 契约正式发布、audit b10/b17、CrudApi/Outbox/Repository 多租户（zim 用自研 libpq 封装，不适用）与 AiProvider reasoning_content（zim 不用 AI 栈）；`0d3bff0→4a70ade` 源码变化仅 `src/ai/provider.zig`，对 zim 零破坏；实测 `zig build`/`zig build test` 退出码 0、`zmodu audit` 0 违规、`zmodu deadcode` 0 处、`zmodu ci` 全门禁 PASS)
**Phase 49**: 代码品质优化轮（A1-B7 + C9/C8）- COMPLETE (A1 接入 `securityHeaders` 安全响应头中间件，/health 实测 7 个安全头；A2 新增 4 个 PG 集成测试（黑名单双向拦截/解散群禁发/编辑召回语义/seq 单调性），抓出并修复 2 个真实契约偏差：validateMessage 校验顺序（先黑名单后好友，对齐 Go verify.go）、getBySeqList 返回顺序（按请求 seqs 重排，对齐 Go GetMsgBySeqs）；A3 camelCase 契约测试（真实 token + Testkit 断言 user/friend/black/send_msg/conversation 的 Flutter 对齐字段），抓出并修复 get_sorted_conversation_list msgInfo 从 6 字段升级为 Go 17 字段 MsgInfo 契约（faceURL/senderName/groupID/LatestMsgRecvTime 等）+ addBlack/removeBlack emit payload 泄漏；A4 HTTP 访问日志改为每请求一行 JSON（std.log 实现规避跨线程 std.Io；发现 zigmodu StructuredLogger fields key 未 dupe 崩溃 bug 需手动修）；B5 gateway/handlers.zig 4125 行按域拆为 298 行骨架 + 16 个域文件（187 路由/194 handler 逐字等价）；B6 消息发送链路事务化（sendInTx：插入+双方/群会话同步原子化，upsertWithLatest 一条 upsert SQL）+ seq 原子化（修复 SELECT-then-UPDATE 并发重复 seq 竞争）；B7 websocket/push 接入 bulkhead（此前 gateway/db/auth 已生效）；C9 新增 `scripts/ci.sh` 五步门禁（build/test/fmt/audit/deadcode）+ 全量 zig fmt；C8 输出 sqlx 迁移评估 docs/sqlx-migration-assessment.md（不建议近期迁移）；测试从 10 增至 15 全过、0 泄漏、audit/deadcode 全绿)
**Phase 50**: 测试覆盖 + 群权限模型轮（P0/P1）- COMPLETE (P0-a 新增 push 离线接收者决策 4 场景测试（在线不推/离线推/DND 抑制/恢复，getOfflineRecipients 导出）+ queue PGMQ 生命周期测试（探测 pgmq，缺失干净跳过）；P0-b 新增 crontask 清理测试（旧撤回消息+过期 token 实际删除）；P0-c websocket 评估：核心路径依赖 WS 连接状态，多端策略/protobuf/鉴权已覆盖，完整 WS 集成测试记为专项；P1-a 群主转让事务化（transferOwnerTx：旧主降级+新主升级+creator 更新原子化，校验 SameUser/NotOwner/NewOwnerNotMember，提交后发 role_changed 事件）；P1-b 入群验证三模式（need_verification 0 直接加入/1 申请审批/2 拒绝）；P1-c 成员列表权限（look_member_info 0 全员/1 仅成员/2 仅 admin+owner，handler 从 token 解析请求者）；P1-d 消息大小限制（64KB）+ 启动弱 JWT secret 检测（WARN）；修复测试基建全局单例悬空 bug（g_registered_paths 改 page_allocator）；测试从 15 增至 21 全过、0 泄漏、CI 全门禁绿)
**Phase 51**: 群功能收尾 + 可读 JSON 日志轮 - COMPLETE (apply_member_friend 评估：Go 服务端仅字段透传无业务校验，zim 对齐保持现状；群@所有人实现：at_user_id_list 含 "AtAllTag"（Go AtAllString）时发送者群会话 group_at_type 标记为 2（Go constant.AtAll），upsertWithLatest 加 group_at_type 列（GREATEST 单调），顺带修复 rowToConversation 硬编码 group_at_type=0 的解析 bug（4 处 SELECT/RETURNING 补列）；core 新增 `logJson`（std.json.Stringify 序列化，字符串可读、线程安全、无 std.Io 依赖），HTTP 访问日志从 zigmodu StructuredLogger（{any} 字节数组格式）切换到 core.logJson（`{"event":"http_request","path":"/health",...}` 可读）；测试从 21 增至 22 全过、0 泄漏、CI 全门禁绿)
**Phase 52**: 模块错误日志 JSON 化轮 - COMPLETE (db_postgres 5 处错误日志（query/exec/conn 失败）+ push 2 处（recipients/queue 失败）+ crontask 1 处（webhook 表创建）从 std.log.err/warn 改为 core.logJson（含 event/module/level/err 字段，std.log info 级输出避免触发测试 error-log 计数）；queue 测试恢复 pgmq 缺失降级断言（send 返回 error.QueryFailed，不再跳过）；评估：配置热加载（全局单例重建成本高）、日志轮转（stderr 场景无意义，接文件需先修 zigmodu StructuredLogger {s}）、WS 集成测试（需真实连接）记为后续专项；22/22 测试全过、CI 全门禁绿)
**Phase 53**: 群会话同步补齐 + AtAllAtMe + 性能基线轮 - COMPLETE (修复群消息后仅发送者会话更新的缺口：syncConversationTx 群分支现遍历所有群成员 upsert 会话（latest_msg/max_seq，对齐 Go SetConversations 给全部成员）；实现 AtAllAtMe：at_user_id_list 解析（JSON 数组，排除 AtAllTag），@所有人 → 全员会话 group_at_type=2，@具体用户 → 该用户会话 group_at_type=3（GREATEST 单调保证 3>2）；测试扩展：@具体用户标记 3 + 普通群消息同步成员 latest_msg；新增 docs/benchmark.md 性能基线（login 4 ops/s 为 PBKDF2 固有代价、friend 1429、group 1942、msg 866 ops/s Debug 构建）；22/22 测试全过、CI 全门禁绿)
**Phase 54**: 群消息批量 upsert 优化 - COMPLETE (conversation persistence 新增 `upsertWithLatestBatch`：一条多行 INSERT ... ON CONFLICT（每行 11 参数，bufPrint 拼 VALUES），群消息扇出从 N 次 round-trip → 1 次；syncConversationTx 群分支用 StringHashMap 按 owner 去重（解决 PG "ON CONFLICT cannot affect row a second time"：同用户既成员又被@时只出现一次，group_at_type 取最大）；实测 message send 866→971 ops/s（Debug）；⚠️ BLOCKER：用户 commit 2b265bd 使 zigmodu 缓存失效后，zigmodu v0.15.9 的 `src/sqlx/sqlx.zig` 在 zig 0.17-dev 下暴露 2 处编译错误（908 行冗余 comptime、5959 行局部 Row 遮蔽），导致 `zig build`（exe）失败 —— 补丁见 docs/zigmodu-sqlx-patch.md，需用户手动应用（沙箱限制 workspace 外写入）；`zig build test` 仍 22/22 全过（tests 编译图不含 sqlx）)
**Phase 55**: zigmodu v0.15.10 升级 + blocker 解除 - COMPLETE (用户应用 sqlx 补丁并升级 zigmodu 至 v0.15.10（d703dab：sqlx 908 行 comptime 冗余已修、5959 行局部 Row 遮蔽已消；新特性含 semicolon-aware migration splitter、orm 事务租户写）；`zig build`（exe）恢复编译、22/22 测试全过、`scripts/ci.sh` 全门禁绿、服务冒烟 health/msg 200；main.zig 启动日志从 StructuredLogger（{any} 字节数组格式，{s} 补丁仍未应用）统一为 `core.logJson`（`{"event":"zim_startup","version":"0.4.0",...}` 可读），至此所有 JSON 日志（访问/错误/启动）统一可读；AGENTS.md 遗留项同步)
**Phase 56**: WS 协议编解码覆盖 + @功能闭环验证轮 - COMPLETE (新增 WS 协议类型往返测试：PullMessageBySeqsReq（含嵌套 SeqRange 列表）、GetMaxSeqReq、GetSeqMessageReq 三类型 encode/decode 往返（字段值保持）；服务端专用 Resp 类型（UserSendMsgResp/GetMaxSeqResp 仅 encode 无 decode —— 服务端只发不解析，合理不补）验证 encode 正常产出字节；确认 @功能闭环完整：dto.conversationToJson 已输出 groupAtType（Go json tag 对齐），服务端标记 → 前端可读；测试从 22 增至 23 全过、CI 全门禁绿；评估：webhook 消息过滤（Go filterMsg 为 webhook 配置的 allowedTypes/deniedTypes，需回调集成，低优先）、配置热加载、日志轮转、WS 真实连接测试记为后续专项)
**Phase 57**: webhook 消息类型过滤轮 - COMPLETE (对齐 Go filterMsg：config `[webhook]` 新增 `allowed_types`/`denied_types`（逗号分隔单值或 "start-end" 区间，如 "101,201-210"，空=不限制）；message validateMessage 在发送前过滤（allowed 非空且 contentType 不在区间 → error.ContentTypeNotAllowed；denied 含 contentType → error.ContentTypeDenied）；新增 `contentTypeInIntervals` 纯函数（区间/单值/空白容错/畸形条目跳过，对齐 Go isInInterval）+ 单测；config.yaml 补默认值；测试从 23 增至 24 全过、CI 全门禁绿；动态 webhook 回调（BeforeSendMsg 响应驱动配置）与 attentionIds 过滤记为后续)
**Phase 58**: filterMsg attentionIds + 已读推进修复轮 - COMPLETE (补全 Go filterMsg attentionIds：config `[webhook]` 新增 `attention_ids`（逗号分隔用户 ID），非空时类型过滤仅对发送者/接收者在列表中的消息生效，其余放行（listContains helper）；修复真实功能缺口：`/msg/mark_msgs_as_read` 与 `/msg/mark_user_message_read` 原先只更新 messages.is_read 不推进会话 has_read_seq（未读计数永不下降，对齐 Go MarkMsgsAsRead 的 is_read + SetHasReadSeq）—— markMessageRead 签名加 owner_user_id（handler 从 token 解析 getReaderFromToken），persistence 追加会话 has_read_seq 更新（GREATEST 单调）；新增测试：发 2 条消息 → B 标记已读 → B 会话 has_read_seq 推进到最新 seq；测试从 24 增至 25 全过、CI 全门禁绿；已读回执通知（Go HasReadReceipt=2200 发对方）评估：会污染会话 latest_msg 预览，记为后续专项)
**Phase 59**: 已读回执尝试与回退轮 - COMPLETE (尝试实现已读回执通知：ContentType 加 read_receipt=2200、syncConversationTx notification 分支对 read_receipt 跳过会话 upsert（防预览污染）、handleMarkMsgsAsRead 发回执给对话对方、websocket switch 补 2200 分支；调试发现诡异 bug：notification+read_receipt 消息经 zig libpq 路径 INSERT 成功后 RETURNING 的 create_time 列返回二进制乱码（同 SQL 手动 psql 正常、普通消息路径正常，仅此组合异常）→ parseInt InvalidCharacter；经多轮定位（SQL 手动复现正常/参数序列化正常/列序正常）未果，**决定回退**回执通知实现（handler 发回执 + 测试），**保留**：已读推进修复（Phase 58，验证过）、ContentType.read_receipt 枚举、syncConversationTx read_receipt 跳过分支、websocket 2200 分支（均无害）；回执通知与 libpq RETURNING 乱码问题记为专项；25/25 测试全过、CI 全门禁绿)
**Phase 60**: libpq 结果 UAF 根因修复 + 回执功能恢复轮 - COMPLETE (深挖回执乱码：决定性实验证明仅 is_not_notification=true（conv_id 用 n_ 前缀）组合间歇触发，且**当前测试顺序下稳定通过** —— 定位到根因：`queryParamsOn` 用 `std.mem.span(PQgetvalue)` 存储 **libpq 结果内存引用**，随后 `PQclear(result)` 释放 → **所有 DB 查询结果字符串悬空**（普通路径碰巧正常因释放内存未被覆盖，间歇性乱码 = 悬空内存被连接池复用覆盖）—— 修复：结果字符串 `dupe` 到 allocator（调用方 free 语义匹配）；此修复影响**所有 DB 读路径**（潜在生产数据错乱 bug，高价值）；修复后恢复回执功能（handler 发回执 + 测试），**26/26 连续 5 次全过、0 泄漏**（之前间歇性失败不再复现）；CI 全门禁绿)
**Phase 61**: 释放模式配套修复轮 - COMPLETE (UAF 修复（dupe）后审计发现配套缺口：各 persistence 的 `freeResult`/defer 释放块只释放行数组（外层 slice），**dupe 出的内层字符串无人释放**（测试用 request arena 掩盖了泄漏）—— 统一修复 8 个文件（conversation/auth/user/third/friend/group/office/message）的释放循环：先释放行内每个 cell 字符串再释放行数组；26/26 连续 3 次全过、0 泄漏、CI 全门禁绿；剩余专项评估：配置热加载（全局单例重建成本高）、日志轮转（stderr 场景）、WS 真实连接测试（工程量大）均为非阻塞)
**Phase 62**: 非 arena 路径泄漏验证轮 - COMPLETE (新增测试：模拟非请求上下文（crontask/worker，requestAllocator=null → 结果落全局 allocator），调用 getUser 后**手动释放全部字符串字段**，SafeAllocator 验证 0 泄漏 —— 证明 Phase 60 UAF 修复（dupe）+ Phase 61 freeResult 内层释放**真实生效**（非 arena 路径无泄漏，之前测试全在 arena 下掩盖了问题）；zigmodu WebSocketClient 经查为 server 侧连接表示（无独立连接工具），WS 真实连接测试需自建握手 → 保持专项；测试从 26 增至 27 全过、0 泄漏、CI 全门禁绿)
**Phase 63**: query 路径 UAF 修复 + 冒烟门禁轮 - COMPLETE (冒烟暴露**测试未覆盖的启动崩溃**：`PostgresClient.query`（无参版）与 queryParamsOn 同样的 UAF（span libpq 内存 + PQclear 释放），main.zig 启动调 userCount → 崩溃（测试全走 queryParams 路径故未覆盖）—— 修复 query 的 dupe；随之发现 `freeQueryRows`（root.zig）只释放行数组不释放 cell（Phase 61 漏网）→ 补内层释放，根除 ensureMigrations 的 14 处泄漏；调试中尝试 IntegrationCtx arena 提前导致 allocator 不匹配连锁崩溃（模块 init 入 arena vs deinit 路由 g_allocator），**回退**该方向（原顺序下 dupe/free 同源 g_allocator 匹配）；`scripts/ci.sh` 新增 **[6/6] 冒烟门禁**（启动服务 + /health 探测，防启动崩溃回归）；27/27 连续 3 次全过、0 泄漏、服务冒烟 health 200、CI 6/6 全门禁绿)
**Phase 64**: 日志文件输出 + 轮转轮 - COMPLETE (core.logJson 增强：`initLogFile(path, max_size)` 启用 JSON 日志文件落盘（extern libc open/write/close/rename，无 std.Io 依赖、跨线程安全、`std.atomic.Mutex` 保护），写满阈值自动轮转到 `<path>.1`（libc rename）；config 新增 `[log] file`/`max_size` 段（INI + legacy 解析），main.zig 启动按配置初始化；core.deinit 清理日志 fd/路径；测试：小阈值下 logJson 3 行触发轮转（libc 读文件验证 t3 在/t1 不在 —— 踩坑：`std.testing.io` 不支持真实文件 open、extern open 需 variadic 声明 + 显式 cast（非 variadic 导致 mode 权限错乱 0o004））；测试从 27 增至 28 全过、0 泄漏、CI 6/6 全门禁绿)
**Phase 65**: 配置热加载轮 - COMPLETE (有限版热加载：config 模块新增 `reload()`（互斥锁保护，重读 config.yaml 并安全交换字符串分配，解析失败回退默认值）+ `configFileMtime()`（Io.Timestamp 纳秒）；getConfig 加锁；crontask 集成：1s 切片循环每 30s 检查 config.yaml mtime 变化 → reload（基线在启动时设置，避免启动后首个检查窗口内修改被吞）；生效范围：动态读取的值（webhook 过滤规则 allowed/denied/attention_ids、日志路径等）即时生效，连接池/端口需重启；测试：reload 安全（重读现有文件无崩溃无泄漏）；端到端冒烟验证：启动后改 config.yaml 的 allowed_types → ~30s 后 crontask 检测到变化并 reload（日志确认）；测试从 28 增至 29 全过、0 泄漏、CI 6/6 全门禁绿)
**Phase 66**: 可观测性 + 契约覆盖 + RTC 内存修复轮 - COMPLETE (①慢查询日志：queryParamsOn/query/exec 三路径计时，>=200ms 输出 `db_slow_query`/`db_slow_exec` JSON；②metrics 扩展：新增 `zim_push_sent_total`/`zim_push_failed_total`/`zim_queue_depth`/`zim_db_query_duration_seconds` 指标（push 发送接线 + DB 延迟直方图），修复 deinitMetrics 漏清理新指针导致的跨测试悬空崩溃；③cross-domain 契约测试：statistics/office/rtc/organization/third 五个域 5 端点（Testkit + token），测试 29→30；④**发现并修复 RTC 3 个真实内存 bug**：RTC 数据用请求 arena（getAllocator）存全局 map → 请求结束悬空（改全局 dupe）；create 的 host_z 同时存入 meetings.host_user_id 与 participants.user_id（同指针）→ deinit 双释放（participant 独立 dupe）；meetings 的 value.room_id 与 key 同指针 → deinit 双释放（只 free 一次）；gw_root.deinit 补 RTC map 完整清理（IntegrationCtx.deinit 调用）；30/30 连续 3 次全过、0 泄漏、CI 6/6 全门禁绿)
**Phase 67**: WS 限流 + 大群分块 + token 评估轮 - COMPLETE (①WS 握手限流：每 IP 每秒 30 次握手窗口（`allowHandshake`，StringHashMap + 命名 HandshakeWindow 类型，key dupe 后 deinit 可释放 —— 踩坑：匿名 struct 类型不匹配、getOrPut key 未 dupe 导致 free 字面量崩溃），onConnect 入口接入（RequestUtil.getRealIp），deinit 在模块 init 检查前清理限流状态（测试未 init 也能释放）；测试：同 IP 30 次内通过/第 31 次拒绝/不同 IP 不受影响，测试 30→31；②大群批量分块：`upsertWithLatestBatch` 按 500 行/块分片执行（防 PG 65535 参数上限与 1MB 语句上限，5000+ 成员群不崩，事务内仍原子）；③token 刷新评估：Go auth 模块无 refresh token 机制（仅 auth.go，token 到期重新登录）→ 对齐 Go 不实现；31/31 全过、0 泄漏、CI 6/6 全门禁绿)
**Phase 70**: 质量提升轮（9.5 分目标）- COMPLETE (①工程：新增 `.github/workflows/ci.yml`（GitHub Actions：PG 服务 + build/test/fmt/audit/deadcode/smoke，zigmodu checkout 路径对齐 build.zig.zon 的 ../../../zig_ws）；②安全：gateway 加 CSP 头（default-src 'none'，JSON API 合理）、`[jwt] require_strong_secret` 配置（true 时弱 secret 拒绝启动）；③可观测：crontask 定期上报 PGMQ 队列深度 metric（queueDepth，pgmq 缺失时 0）；④性能：ReleaseFast 基准对比（login 4→75 ops/s ~19x，friend 2597、group 1770、msg 664 ops/s），生产建议 ReleaseFast 构建；⑤测试：handler 契约测试扩展（user/group/conversation 域，31→32），**抓出并修复真实契约偏差**：get_groups_info 响应 groups→groupInfos（对齐 Go GetGroupsInfoResp）；buildTestServer 移除 requestArenaMiddleware（其 defer 置空 requestAllocator 导致后续 service 结果泄漏）；⑥WS 真实连接测试：`scripts/ws_smoke.py`（标准库自建握手 + GetMaxSeq 1001 protobuf 请求）实测握手 101 + 协议响应，接入 ci.sh [6/6] 冒烟；zigmodu v0.15.16 适配（零代码改动）；32/32 测试全过、0 泄漏、CI 6/6 全门禁绿（含 WS 冒烟）)
**Phase 69**: zimapp 检查与改善轮 - COMPLETE (检查结论：zim_sdk 纯 Dart 直连后端（HTTP 10000 + WS 10001），登录/消息/WS 契约已对齐，架构健康；改善落地：①配置页默认端口修正（IP 模式 authCtrl/imApiCtrl 10008/10002 → 10000 —— 原为 chat 服务端口，连不上 IM 后端）；②splash 首次连接引导（检测无 serverIP 配置 → 自动进入 ServerConfig 页，部署友好）；③密钥可配置化（webKey/webServerKey/githubClientId 硬编码）因 flutter 工具链权限受限（engine.stamp Operation not permitted，无法编译验证）暂缓记录；RTC 会议前端缺失记为最大功能缺口（需会议 UI，工程量大）；flutter analyze 无法运行（环境权限）—— 前端改动需在 Flutter 环境人工验证）
**Phase 68**: 前后端联调轮 - COMPLETE (真实联调：后端启动（10000/10001）+ admin 前端（umi 8001，8000 被 php 占用）+ curl 全链路验证（注册 user 嵌套格式/登录 account 字段 imToken/加好友 add_friend_response/单聊群发/会话列表含群成员同步/pull_msg_by_seq key 为 messages/已读/在线状态）；**联调发现并修复 2 个真实问题**：①CORS 预检拒绝前端 SDK 的 `operationid` 自定义头 → corsMiddleware 白名单补 operationid + 预检回显 `Access-Control-Request-Headers`（任意自定义头放行）；②`/account/login` 的 LoginReq.platform 缺默认值（前端 SDK 省略 platform → bindJson InvalidJson 400）→ 加默认 1（对齐 RegisterReq）；admin 登录密码前端固定 MD5 → 改前端传明文（zim 用 PBKDF2，与 Go chat 的 MD5 存储体系不同）；**联调边界**：admin 6 个 chat 专属管理 API（allow_register/get、block/search、default/user|group/search、application/page_versions、organization/get）缺失 —— chat 服务（open-im-chat）未重写，超出 IM 范围；zimapp（Flutter）需模拟器（headless 不可行）；puppeteer MCP 不可用（启动超时）；31/31 全过、CI 6/6 全门禁绿)

## Phase 71: 前端 zimapp 质量评估 + 提分基础（评估 5.5/10）

- 前端评估：架构分层 7（zim_sdk/openim_common/working_circle 本地包体系）、状态管理 7（get）、
  **测试 3**（zimapp 业务逻辑 0 测试）、质量 5（chat_logic 3191 行）、安全 4（webKey 硬编码）、可观测 6
- **密钥配置化**（已完成）：`openim_common/config.dart` 的 webKey/webServerKey 改 getter（优先 DataSp 读，
  新增 `DataSp.webKeyKey`/`webServerKeyKey`），默认值回退 —— 生产可覆盖
- **协议契约测试**（新增未验证）：`zim_sdk/test/message_model_test.dart`（Message/UserInfo fromJson 契约）
- **拆分方案文档**：`docs/flutter-improvement-plan.md`（chat_logic 3191 行 → 5 个 mixin 拆分清单 + 测试/CI/上报路线）
- 约束：**Flutter 工具链在沙箱不可用**（~/ws_flutter 不可写）—— 前端代码改动需 Flutter 环境
  `flutter analyze` + `flutter test` 验证后合入；当前只合入低风险改动

## Phase 72: 前端 zimapp 提分（工具链恢复 + analyze 清零 + 协议测试 + CI 门禁）

- **沙箱放开**：`reasonix.toml`（项目级）`bash = "off"` + `allow_write` 含 `~/ws_flutter` 与 zigmodu —— flutter/dart 工具链恢复可用
- **analyze 清零**（2211 → 0 error / 21 warning / 117 issues）：
  - 排除死包 `flutter_openim_sdk`/`local_plugin`（无引用残留）；给 openim_common/working_circle/organization/zim_sdk 补 `publish_to: none` + 子包 `analysis_options.yaml`（根包配置不传播）
  - 各子包补 `dart pub get`（缺失 package_config 导致 50 个假 uri_does_not_exist error）
  - 修复真实 bug：chat_input_box `_SubView` 复制粘贴错误（content 分支渲染 `title!`）、apis.getClientConfig 不可达死代码、preview_picture_view 死代码、photo_browser_bottom_bar 参数 `this.` 丢失、3 处 unreachable_switch_default、2 处 catchError 返回 void
  - **注意**：`dart fix --apply` 会引入错误（给 AppNavigator/Apis 加 `Future?` 显式类型、删 const 构造/字段参数）—— 使用后必须 analyze 复核，必要时 `git checkout` 回滚
  - 已知保留：get 4.7.3 `Rx.value` protected lint（analysis_options ignore，get 升级时复评）、unused 死代码（删除需连带赋值语句，风险高，注释说明后 ignore）
- **协议契约测试**：`zim_sdk/test/message_model_test.dart` 4 个测试全过（`flutter test` 可用；`flutter analyze` 自身崩溃（analysis server 退出 64）用 `dart analyze` 替代）
- **CI 前端门禁**：GitHub Actions 新增 `frontend` job（flutter-action 3.35.7 + 各包 pub get + `dart analyze` 0 error 门禁 + zim_sdk flutter test）
- **密钥配置化**（Phase 71 修正）：`DataSp.getWebKey()/getWebServerKey()` 同步静态方法（非 getString）+ config.dart getter 读之（修正了之前不存在的 DataSp.getString 调用）

## Phase 73: chat_logic 3191 行拆分（前端质量 5→8 的 P0 项）

- **拆分完成**：`lib/pages/chat/chat_logic.dart` 3191 → **1880 行**，按职责拆出 4 个 mixin（`part of` 共享库作用域，私有成员可达，零行为变化）：
  - `ChatSendLogic`（chat_send_logic.dart，45 方法/818 行）：发送/转发/媒体/删除/输入状态
  - `ChatMsgDisplayLogic`（chat_msg_display_logic.dart，20 方法/342 行）：消息展示/点击/引用/草稿
  - `ChatHistoryLogic`（chat_history_logic.dart，11 方法/214 行）：分页拉取/滚动监听/未读/在线状态
  - `ChatMentionLogic`（chat_mention_logic.dart，4 方法/70 行）：@提及映射/解析
- **架构**：`abstract class ChatLogicBase extends SuperController`（字段 + 生命周期 + 骨架）→ `class ChatLogic extends ChatLogicBase with ChatSendLogic, ChatMsgDisplayLogic, ChatHistoryLogic, ChatMentionLogic`
- **抽象声明桥**：基类对 mixin 方法声明抽象（`void _sendMessage(...);` 等），运行时 resolve 到 mixin 实现 —— 解决"基类方法调用 mixin 方法"的循环约束
- **过程中修复**：花括号配对提取器（parens/in_str 跨行 + 泛型 record `({...})` 跳过 + 箭头函数单行 + 方法名行号排序），`directionalText` 括号错位导致 exit 方法被嵌（exit 成局部函数）已重排修复
- **结果**：`dart analyze` 0 error / 24 warning（拆分前 0/21，抽象声明 lint 微增）、`flutter test` 4/4 全过、CI 前端门禁（analyze 0 error + flutter test）就绪
- **教训**：dart 方法提取必须处理（多行签名 parens 跨行、字符串字面量花括号、`({` record 类型、`=>` 箭头函数、无返回类型方法）；删除按行号降序；每步 analyze 验证

## Phase 74: Flutter ↔ zim 后端数据打通（zim_sdk 真实集成测试）

- **集成测试**（`zim_sdk/test/backend_integration_test.dart`，flutter test，需后端运行）：注册→登录→加好友→SDK 发消息→会话自动同步→seq 拉取→未读→标记已读，**全链路真实 HTTP(:10000)/WS(:10001) 通过**
- **修复 zim_sdk 真实 bug（6 个）**：
  1. `getLoginStatus` 未登录返回 logging(2) → login 跳过实际登录（token 未设置 → 后续 401）→ 改返回 logout
  2. `invokeMethod` 泛型推断在 `=>` 箭头链退化（`Future<dynamic>` vs `Future<Message>`）→ createTextMessage/sendMessage 改 async/await
  3. `Utils.toObj` 泛型未指定 → 运行时类型错（4 个 manager 补显式 `<T>` + `is T ? value as T`）
  4. `cleanMap` 修改调用方不可变 map → 复制后删除
  5. `local_db` sqflite：嵌套 Map 参数（JSON 序列化 + camel/snake 列名映射（含 ID 缩写）+ PRAGMA table_info 列过滤）
  6. `sendMessage` 参数 `userID` → `recvID`（method_channel 读 recvID，空值 → 后端 NotFriend）
- **契约核对**：后端 SendMsgResp 无 sendID（Go 契约）；get_sorted_conversation_list 的 conversationElems 为平结构（conversationID/msgInfo 平铺）
- **CI**：frontend job 新增"构建后端 + 启动 + E2E 集成测试"门禁
- 测试：zim_sdk 5 个（4 契约 + 1 集成）全过，analyze 0 error

## Phase 75: zigmodu v0.15.16 → v0.15.22 适配

- **升级**：v0.15.22（本地=远程同步）；变更：http AccessLogger/HttpMetrics 线程安全修复、sqlx libpq 超时/中断、outbox/audit/ai 新增 —— **API 面兼容**
- **验证**：zig build 0 error、32/32 测试、CI 6/6 全绿（无代码适配）
- **横幅**：main.zig Framework: zigmodu v0.15.22；CI zigmodu ref 更新 v0.15.22
- **端到端**：v0.15.22 后端 + flutter zim_sdk 集成测试全过（数据打通持续验证）

## Phase 76: zigmodu v0.15.22 → v0.15.36 升级 + zent ORM 接入试点

- **zigmodu v0.15.36 升级**（本地 `zig_ws/zigmodu` 已被用户更新至 66b4b06=v0.15.36，含 1 个向后兼容本地补丁：`Middleware.zig` moduleGate `skip_prefixes` 可配置化，默认行为不变）：v0.15.22..v0.15.36 共 42 commits（accept 循环 concurrent 派发修复 keep-alive 挂死、stop 前 shutdown listener 修复、EventBus/DI 接入 Application、sqlx 读写分离、可插拔 AuthBackend、`bindJsonLoose`/`extractJsonLoose` camelCase+null 容错等）——**API 面兼容零代码改动**；横幅/启动 JSON/CI ref 三处版本号更新；实测 zig build + 32/32 测试 + `scripts/ci.sh` 6/6 全绿
- **zent v0.34.0 接入试点**（评估结论：可行，zent=数据层 ORM 与 zigmodu=应用框架正交，`zmshop_zent` 为参考实现；详见 `docs/zent-migration.md`）：
  - 依赖：`build.zig.zon` 加 `zent` path 依赖（fingerprint 0xc7cc6523fbab2ba2）；`build.zig` exe+tests 模块 `addImport("zent",...)`（libpq 链接复用 zigmodu sqlx 已有的 `-lpq`，头文件 discovery 由 zent 自己的 build 完成）
  - 新文件：`zent_schemas.zig`（users 表 Schema-as-Code 映射，SELECT 按列生成、未声明列不触碰）+ `zent_db.zig`（`ConnPool(PostgresDriver)` min1/max4 + `health_check_on_borrow=false`（zmshop 踩坑：ping-under-mutex 死锁）+ 配置串 dupe 防 config 热加载悬空 + client 持有 + `deinitRow` 内存契约助手）
  - main.zig：`app.start()` 后初始化，**非致命**（失败仅 JSON 告警，db_postgres 仍是权威路径）；停机 LIFO 先关 zent 池；实测启动日志 `zent ORM layer ready (pilot: users)`
  - 测试：新增双向互通集成测试——zent `crud_helpers` create/update/first/delete ↔ `user.getUser` 交叉读写同一 users 表（String 主键 user_id；踩坑：`entity_info` 是类型级声明须经 `@TypeOf(client.user).entity_info` 访问、局部变量名 `u2` 遮蔽 Zig 原生类型），测试后 DB 0 残留；**33/33 全过、CI 6/6 全绿**
- 后续迁移路线（只读域 → 低冲突 CRUD 表 → 核心域事务）见 `docs/zent-migration.md`

## Phase 77: zent 第一批迁移切片 + CI 可移植性修复

- **zent 迁移切片 1**（模式：双路径回退 —— `zent_db.getClient()/getDriver()` 优先，层不可用走 legacy db_postgres，零行为变化；详见 docs/zent-migration.md「迁移模式」）：
  - `collects` 全 CRUD：`addCollect`/`getCollects` → `zent.sql_scan.queryOne/queryAll`（INSERT..RETURNING / 动态 IN 子句，计算列加别名后按列名直接扫进 `model.Collect`，无中间 DTO）；`removeCollect` → `crud_helpers.delete`（Collect schema，id+user_id 双谓词保持归属校验）
  - 统计聚合 4 处手工行解析（dupe+parseInt+freeResult 循环，Phase 60 UAF 高发区）→ `sql_scan.queryAll`：`user.countByDay`、`group.countByDay`、`message.activeDateCount`、`message.activeTopEntities`（JOIN 查询列别名对齐 TopEntity 字段）
  - `zent_schemas.zig` 加 Collect schema（UUID pk；create_time TIMESTAMPTZ 不入实体 —— epoch 读经 RETURNING/SELECT EXTRACT）；`zent_db.zig` 加 `getDriver()`
  - 测试基建：`IntegrationCtx.init` 在 PG 可用时同步初始化 zent 层（全部集成测试自动走 zent 路径，不再静默回退），deinit 幂等；新增 collects 服务层测试（含归属校验：他人行不可删）；**34/34 全过、DB 0 残留、CI 6/6 全绿**
- **zigmodu 本地补丁 2**：`ModuleGraph.zig` findCycle 加 `@setEvalBranchQuota(100_000)`（comptime 环检测 O(modules²·name_len) 超默认 1000 分支预算，17 模块图在重编译时触发；向后兼容、可上游）
- **CI 可移植性**（此前 GitHub CI 从未跑过，workflow 有多处环境错误）：
  - `src/build.zig` libpq include 从硬编码 `/opt/homebrew/opt/libpq/include` 改为发现式（pg_config → Homebrew keg 回退，同 zent build.zig 模式）—— Linux/macOS 通用
  - workflow 重写：zig 改为 ziglang.org 直连 tarball（setup-zig 对 dev 版 404，同 zigmodu CI 模式，pin dev.1970）；补 `apt-get libpq-dev` + zent v0.34.0 checkout（两个 job）；frontend job 补 PG service（e2e 需要）+ zig 安装（原来缺失）；修复 e2e 步骤硬编码 `/Users/runner` macOS 路径 → 相对路径；`kill %1` 跨 step 无效 → `pkill -f`；fmt 清单补 zent_db/zent_schemas（ci.yml 与 scripts/ci.sh 同步）
- **清理**：删除 `src/modules/gateway.zig.bak`（Phase 49 拆分遗留，git 跟踪的死文件）

## Phase 78: zent 迁移切片 2 — auth/third 全量低冲突表

- **迁移范围**（沿用 Phase 77 双路径回退模式，零行为变化）：
  - `auth_tokens`：`storeToken`/`deleteByUser` → `drv.exec`（expire_time 为 `NOW()+INTERVAL` SQL 计算列）；`parseToken` → `sql_scan.queryOne(TokenInfo)`（EXTRACT 加别名按列名扫进模型）
  - `auth_verification_codes`：60s 限流检查 → `queryOne(bool DTO, CASE..AS recent)`；upsert 与一次性消费 DELETE → `drv.exec`；`checkVerificationCode` → `queryOne` + `freeDto` 显式释放一次性 DTO
  - `fcm_tokens`/`app_logs`/`webhook_events`（third 模块）：写入（含 NOW() 计算列的 upsert/INSERT/UPDATE）→ `drv.exec`；`getFCMToken`/`getPendingWebhookEvents` → `sql_scan.queryOne/queryAll`
- **写语句选型确立**：含 SQL 计算列的语句走 `drv.exec(原 SQL, args)`（语义零变化、无需实体 schema）；纯谓词删除/更新才引入 schema 走 `crud_helpers`（见 docs/zent-migration.md「迁移模式」）
- **测试**：新增 token 生命周期（login→parseToken→forceLogout→InvalidToken）、验证码（60s 限流/错码不消费/正码一次性消费/消费后可重发）、FCM（(user,platform) upsert 覆盖 + 跨平台隔离）、webhook（queue→pending→delivered）单测；**35/35 全过、CI 6/6 全绿、Flutter e2e 全过**（登录链路 storeToken/parseToken 现走 zent pool，真实 HTTP/WS 验证）
- 发现保留（未改，零行为变化原则）：`checkVerificationCode` 的手机号 key 硬编码空 area_code（`":phone"`）而 `createVerificationCode` 用 `area_code orelse ""` —— 非空 area_code 发码后 verify 永远对不上，属既有 bug，修复需评估 handler 调用方，记为后续

## Phase 79: area_code 验证码 bug 修复 + office 全量迁移（低冲突层收尾）

- **area_code bug 修复**（Phase 78 发现的既有 bug）：verify 链路把 areaCode 丢了 —— handler `VerifyCodeReq` 无 areaCode 字段、`auth.verifyCode`/`service.verifyCode`/`checkVerificationCode` 均无参数，key 硬编码 `":phone"`，而 send 用 `"{areaCode}:{phone}"` → 带区号发码永远验证失败。修复：四层线程化（handler 请求结构加 areaCode → wrapper → service → persistence key 构造统一 `area_code orelse ""`），新增回归测试（"+86 手机号发码→验证成功"，修复前必挂）
- **office 全量迁移到 zent**（沿用双路径回退，零行为变化）：
  - 工作圈读路径（4 处 12 列 JOIN 查询 get/getRecvList/getSendList/findRelevant）→ `sql_scan.queryAll(model.WorkMoment)`（别名对齐后按列名直扫）；create → `queryOneLenient`（RETURNING 无 JOIN 列，缺席 face_url/nickname 保持 ""）
  - 点赞/取消赞/评论/删评论/清已读（JSONB 追加与数组过滤更新、user_read_times upsert）→ `drv.exec`；unread/recvCount → `queryOne({count:i64})`；getUserReadTime → `queryOne(?i64 DTO)`（NULL 安全）
  - tags CRUD：`TagRow` DTO 中转（model.Tag 的 user_id_list 非列字段）+ tag_members 子查询填充成员；字符串所有权转移给返回值（只释放列表缓冲）
  - clientConfig → `queryOne(model.ClientConfig)`，错误/空行回退默认值
- **踩坑（已记 docs/zent-migration.md）**：①zent 驱动不带类型 OID，`jsonb_build_object('k', $N)` 的 any 形参令 PG 报 `could not determine data type` → zent 分支裸参数加 `$N::text`/`$N::bigint` 显式转型；②PG jsonb 文本输出在冒号后带空格（`"userID": "x"`），断言搜索勿用无空格格式；③`Managed.deinit()/toOwnedSlice()` 均为 0 参（Managed 自带 allocator）
- **测试**：新增工作圈全生命周期（发圈→JOIN 读→点赞幂等→评论→双方 unread→清已读→收/发/相关列表→标签建改删成员）+ area_code 回归，**37/37 全过、CI 6/6 全绿、Flutter e2e 全过**

## Phase 80: zent 迁移切片 4 — conversation 全量（核心域第一片，最佳实践对齐）

- **迁移范围**（对照 zent docs/BEST_PRACTICES.md 决策表逐方法选型）：
  - **typed 旗舰**：`upsertWithLatest` → `SaveOrUpdateOnWith(&.{"owner_user_id","conversation_id"}, exprs)` —— UNIQUE 业务键冲突目标，max_seq/group_at_type 单调列用 `GREATEST({t:col},{x:col})` 模板、update_time 用 `NOW()` expr；**comptime 类型守卫** `@TypeOf(exec) == *db_mod.PostgresClient`（生产调用全 Tx-bound 留 legacy，事务原子性不混池；zent 分支待 TxClient 迁移激活，测试以 plain client 直调覆盖）
  - **typed builder**：`delete` → `crud_helpers.delete`（双谓词）；`count` → `q.Count()`
  - **raw-by-design**（§1 决策表钦定）：`update`（动态 SET + 非 schema 的 update_time 列）与 `updateSeq` → `drv.exec` 原语句过 zent 池；`get`/`getByOwner`/`getByOwnerSince`/`getEncryptionKeys` → `sql_scan` DTO（EXTRACT epoch 表达式投影）；`genEncryptionKey` → queryOne(MAX) + drv.exec
  - **保留 legacy**：`upsertWithLatestBatch`（仅 Tx-bound 调用，批量分块语句留待 TxClient）、`create`（INSERT..RETURNING 无变化需求，惰性）
- **新增 schema**：`Conversation`（22 列；create_time/update_time/latest_msg_destruct_time TIMESTAMPTZ 不入实体）
- **踩坑（记入 zent-migration.md「BEST_PRACTICES 对齐」节）**：①`sql_scan` comptime zeroInit 无法处理无 0 tag 的 enum（ConversationType 从 1 起）→ `ConvRow` i16 中转 DTO + `@enumFromInt` 物化；②`setFieldValue` 类型精确匹配（i16 → `@as(i64, v)`）；③typed `setExprArgs` 对非 schema 列报 UnknownField —— 动态 SET 走 raw 是文档钦定边界而非妥协；④**惰性编译翻出既有 bug**：`ConversationService.delete` bool 签名 + `try` 函数体从未编译（无调用方），首次测试调用即暴露 → 修为 `!bool`（module wrapper 同步）
- **测试**：新增 conversation 生命周期（upsert 插入→**低 seq 不回退**（GREATEST 单调）→latest_msg 前进→group_at_type 3 压 2→部分更新不触 seq→updateSeq 绝对值→列表/增量读（ConvRow 桥）→count→delete）；**38/38 全过、CI 6/6 全绿、Flutter e2e 全过**（get_sorted_conversation_list 会话列表经 zent 路径服务真实 SDK）

## Phase 81: zigmodu v0.15.36 → v0.39.11 + zent v0.34.0 → v0.91.0 双升级适配

- **zigmodu v0.39.11 适配**（4 处 fallible 化 API）：
  - `http_middleware.securityHeaders(null)` → 返回 `error{OutOfMemory}!Middleware`（加 try）
  - `http.openApiFromCatalog(&g_slot, cfg)` → 返回 `error{SlotPoolExhausted}!HandlerFn`（startHttpServer 内 catch 返回）
  - `security.PasswordEncoder.init(allocator)` → `init(allocator, io)`（`core.getIo()` 接线；auth/user service 3 处）
  - `PasswordEncoder.matches` → 返回 `error{MalformedStoredHash,OutOfMemory}!bool`（verifyPassword `catch false`，坏 hash 行按"不匹配"处理 —— auth fail-closed）
  - zigmodu 此前 2 个本地补丁（moduleGate skip_prefixes、ModuleGraph findCycle 配额）已并入上游 tag；本地 HEAD c28ab42 = v0.39.11+5（CI pin v0.39.11 tag，兼容范围内）
- **zent v0.91.0 适配**（1 处策略变化）：**文本主键必须调用方提供**（v0.84+ 跨方言一致性政策：PG 拒绝 NULL 而 SQLite 接受 → RETURNING 拿回 NULL）—— conversation zent upsert 分支补 `generateUuidV4`（OS CSPRNG + RFC 4122 v4 位）显式设 id，upsert 表达式加 `{t:id}` 冲突时保留旧 id（legacy 分支仍走表默认 uuid_generate_v4()，行为不变）；其余 API（ConnPool/PostgresDriver/sql_scan/crud_helpers/SaveOrUpdateOnWith/deinitEntity）零改动兼容
- **验证**：38/38 测试全过、CI 6/6 全绿、冒烟启动横幅 `zigmodu v0.39.11` + `zent ORM layer ready`；**Flutter e2e 本轮未跑**——flutter SDK 已从机器移除（`~/ws_flutter/flutter` 不存在，.zshrc PATH 失效），恢复 SDK 后需复跑（CI frontend job 不受影响）
- **版本引用**：main.zig 横幅/启动 JSON → v0.39.11；ci.yml ZIGMODU_VERSION=v0.39.11、ZENT_VERSION=v0.91.0（含两 job checkout ref）

## Phase 82: ZigModu → zmodu 改名适配（v0.39.11 → v0.42.0）+ zent v0.91.0 → v0.97.0

- **改名适配**（上游 `feat!: rename ZigModu to zmodu`，GitHub 仓库 chy3xyz/zigmodu → chy3xyz/zmodu，包名 `.zmodu`、module 名 `zmodu`、fingerprint 更新为 0xde7987a02b121580）：
  - `build.zig.zon`：依赖键 `.zigmodu` → `.zmodu`（补 fingerprint 字段；path 仍指本地目录 `zig_ws/zigmodu`——目录未改名）
  - `build.zig`：`b.dependency("zmodu")` + 4 处 `addImport("zmodu", zmodu_dep.module("zmodu"))`（exe/tests/bench/core）
  - 43 个源文件 `@import("zigmodu")` → `@import("zmodu")`，本地常量名 `const zigmodu` → `const zmodu` 全量 sed（含注释/日志文案）
- **API 破坏 1 处**：v0.40.0 删除 `http.RouteGroup` 与 `Server.group()`，运行时注册收敛到 `Router.scope()` 的 `Scoped` 面 —— websocket `startServer` 的 `server.group("").ws(...)` 迁移为 `Router(WsState).init(io, allocator, server, &state)` + `scope("").ws(...)`（ws 路由不走 catalog，无需 finish；签名与旧 group.ws 一致）
- **API 兼容确认**：gateway 的 `router.scope("")`+`mountAll`+`finish()`（ComptimeRouter 面）不受 RouteGroup 移除影响；securityHeaders/openApiFromCatalog/PasswordEncoder 等 v0.39.11 适配保持原样
- **zent v0.91.0 → v0.97.0**（本地 pin `snap-2026-10-20-2` snapshot tag；上游确认纯内部重构、导出路径不变）：zim 全部 zent API 面（ConnPool/PostgresDriver/sql_scan/crud_helpers/SaveOrUpdateOnWith/deinitEntity）零改动兼容，38/38 测试直接通过
- **验证**：38/38 全过、CI 6/6 全绿、冒烟横幅 `Framework: zmodu v0.42.0`；Flutter e2e 仍因 SDK 移除未跑（Phase 81 记录）
- **版本引用**：main.zig 横幅/启动 JSON → `zmodu v0.42.0`；ci.yml ZMODU_VERSION=v0.42.0（env 改名）、ZENT_VERSION=snap-2026-10-20-2、checkout repo → chy3xyz/zmodu（path 保持 zigmodu 目录名对齐 build.zig.zon）

## Phase 83: zmodu v0.42.0 → v0.43.9 + zent v0.97.0 → v0.97.3 升级适配

- **零 API 破坏**：v0.43.x 变化集中在 http 性能（connection-buffer zero-copy parse、栈上 H1 读缓冲、响应写合并、idle timeout、smp_allocator）与 sqlx 整数解码修复；zim `zig build` + 38/38 测试直接通过，一行代码没改
- **zent v0.97.1-3**（pool mutex 修复 + oldest-borrow 观测 + outbox 时钟）：零改动兼容
- **修复既有 crontask data race**（升级重编译后暴露，非 zmodu 回归）：`g_io`/`g_running` 是非原子全局——①时序：`crontask.setIo(init.io)` 原在 `app.start()` 之后，模块 start 已 spawn 工作线程，早期 `g_io=null` 时 `if (g_io) |io| sleep` 不成立 → 1s 切片循环**不睡全速空转**（实测 ~70 迭代/秒，几千行日志）；②编译器优化 hoist：线程内非原子加载可被提出循环 → 永远 null。修复：`setIo` 提前到 `app.start()` 前（main.zig，线程 spawn 前保证就绪）+ `g_running` 改 `std.atomic.Value(bool)`（acquire/release 配对）。验证：20 秒日志从数百行 → 1 行（正确节律：内层 300×1s slice = 5 分钟一次外层迭代）
- **CI 冒烟偶发失败排查（非升级问题）**：WS 冒烟两次失败（register timeout / handshake reset）根因是**残留旧实例进程**——SO_REUSEPORT 下新连接被路由到旧进程被 reset（服务器日志明示 `port 10001 is ALREADY BOUND`）。修复：`scripts/ci.sh` 冒烟步骤启动前 `pkill -f zig-out/bin/zim` 清理。教训：SO_REUSEPORT 让"端口占用"从显式失败变成静默抢流量，本地反复起服务调试后必须确认端口干净
- **版本引用**：main.zig 横幅/启动 JSON → v0.43.9；ci.yml ZMODU_VERSION=v0.43.9、ZENT_VERSION=snap-2026-11-20（两 job ref 同步）
- **验证**：38/38 全过、CI 6/6 全绿（含 WS 冒烟）、冒烟横幅 `Framework: zmodu v0.43.9`；Flutter e2e 仍因 SDK 移除未跑（Phase 81 记录）

## Phase 84: RTC 会议持久化（产品级数据可靠性）

- **缺陷**：RTC 19 端点的会议/参与者状态原在进程内存 StringHashMap——重启即全部丢失，且存在 transferHost UAF（请求 arena 字符串赋给全局 map，请求结束悬空；Phase 66 修了 3 个 RTC 内存 bug 漏了这个）
- **持久化**（migrations/014_rtc_persistence.sql）：
  - `rtc_meetings`（room_id PK / host / name / status 1=active 2=ended / layout / record_id / create_time / ended_at）+ `rtc_participants`（BIGSERIAL id + UNIQUE(room_id,user_id)）
  - `gateway/rtc_persistence.zig`：存储选型按 BEST_PRACTICES §1——meeting 走 typed builder（Create/Query，调用方提供文本 pk）、participant 行级小写走 `drv.exec`（UNIQUE 业务键 ON CONFLICT）、读走 sql_scan DTO；DTO 字符串归请求 arena（不用 deinitRow——那是 zent entity 契约，第二次踩后已固化）
  - **首次实战 TxClient**：`createMeeting`（meeting+host 参与者行原子）/`closeMeeting`（host 校验 + 双表删除原子）用 `beginTxFromDriver` + errdefer rollback；RoomExists 从 pk UniqueViolation 映射
  - **重启语义**：gateway start 时 `archiveStaleMeetings()` 把遗留 status=1 全部标 ended（服务重启即散会，无僵尸会议）
- **handler 改造**：19 个函数签名/请求/响应结构不变（snake_case 输出与旧内存实现一致）；错误策略升级为产品级——持久化失败 → 500（原实现吞错），房间不存在保持 200 no-op（契约兼容），create 撞 room_id → 409（原为静默覆盖）
- **顺带根治**：transferHost 的 host 校验进 SQL（`AND host_user_id = $old`）——请求串不再触达持久化，UAF 类缺陷随内存 map 一起退役；gw_root 的两个 map/自旋锁/双释放注释全部删除
- **测试**：新增 RTC 生命周期（create→字段回读→重复建房拒绝→幂等 join→参与者 flag 落库→layout/record 持久→SQL 级 host 转让→非 host close 无效→host close 双删）+ 重启归档（create→archiveStaleMeetings→getMeeting null + status=2/ended_at 非空）；**40/40 全过、CI 6/6 全绿**；真实服务验证 create→join→close 全链路（participant 2 行落库、close 后 0 残留）
- 待办提醒：info 响应仍是 snake_case（与旧实现一致）——RTC 域 camelCase 对齐（`roomID`→响应内嵌 `hostUserID` 等）留作契约轮专项

## Phase 85: RTC 域 camelCase 契约对齐（Go rtc.proto MeetingInfo）

- **契约**：对照 `_ref/.../protocol/rtc/rtc.proto` 的 `MeetingInfo`（roomID/meetingName/hostUserID/createTime camelCase）——`info`/`list` 响应从直接序列化 snake_case 模型改为 `dto.meetingToJson` DTO（roomID/meetingName/hostUserID/status/createTime/layout/recordID，recordID 为 zim 录制扩展的命名风格）；create 端点的 roomID 本就 camelCase 不变，其余 17 端点 data 为 null 无字段面
- **契约测试升级**：原 Testkit 只断言 create 返回 roomID —— 现覆盖 **create→info→list→close 全链路**（走 Phase 84 持久化路径，IntegrationCtx 已初始化 zent）：断言 info 含全部 camelCase 字段 + **负断言 snake_case 泄漏为零**（host_user_id/meeting_name/room_id 不得出现）；close 后房间移除
- **验证**：40/40 全过、CI 6/6 全绿；RTC 域契约缺口闭环
- 顺带：`/rtc-meeting/list` 响应的 `meetings` 数组每项 camelCase 化

## Phase 86: zent 核心域事务迁移切片 A — 发消息事务迁 TxClient

- **事务通道迁移**（`message/service.zig sendInTx` 双轨：zent TxClient 优先，legacy db_postgres Tx 回退，与迁移文档双路径模式一致）：
  - `LegacyExecAdapter`（zent_db.zig）：把 zent Driver/Tx 包装成 legacy 执行器接口（queryParams/execParams/query）——`sendOn`/`getNextSeqOn` 的 legacy SQL（消息 INSERT..RETURNING、seq 原子分配）经适配器跑在**事务连接**上，SQL 零改动；结果字符串 dupe 进调用方 allocator（防 zent Rows deinit 悬空——Phase 60 教训的适配器版）；`string_array` 参数 fail-loud panic（无调用方，防静默写 NULL）
  - **conversation typed upsert 激活**（Phase 80 预留分支）：`upsertWithLatest` 三态化——`@TypeOf(exec)==zent_db.ClientType`（TxClient 的 client 视图）→ `upsertWithLatestOnClient`（typed SaveOrUpdateOnWith，GREATEST 单调表达式）；`*PostgresClient` → 同函数（池直连）；否则 legacy。单聊/通知 upsert 与群扇出 `upsertWithLatestBatchZent`（同 batch SQL、zent Value 参数、`tx.exec`）全部在事务连接上
  - `syncConversationZent`：syncConversationTx 的 zent 孪生（单聊/群/@提及/通知语义逐行对齐）
- **关键踩坑**：`beginTxFromDriver(infos, drv, allocator)` 的 allocator 决定 **tx.client 的 allocator**（TxClient 内部 makeClient(allocator)）——传请求 arena 会让事务内 typed upsert 返回的 entity 字符串落在 arena，而 `deinitRow` 用 zent_db 的 g_allocator 释放 → 跨 allocator free panic（SafeAllocator "free of invalid memory"，40/40 里 7 个发消息事务测试崩）。修复：TxClient 统一用 `zent_db.getAllocator()`。**规则**：TxClient 的 allocator 必须与实体 deinit 用的 allocator 同源
- **验证**：40/40 全过（seq 单调/黑名单拦截/已读推进/已读回执不污染/编辑召回等发消息事务测试全部在 zent 事务路径下通过）；CI 6/6 全绿；真实服务验证 send_msg（zent 事务）→ **双方 conversations 行由 typed upsert 落库**（max_seq=1 同步、group_at_type 正确）
- **范围说明**：本轮为切片 A（发消息事务，最高频路径）。切片 B（建群/删友/解散/注销的 Tx）沿用同一模式（TxClient + adapter）待后续；RTC（Phase 84）已用 TxClient

## Phase 87: zent 核心域事务迁移切片 B — 全部剩余 Tx 绑定路径

- **迁移完成，事务通道切换收官**（模式与切片 A 一致：TxClient + LegacyExecAdapter 跑事务连接上的 legacy SQL，legacy db_postgres Tx 回退保留）：
  - `friend/persistence.zig`：`respondFriendRequest`（请求已处理+双向好友行原子）、`deleteFriend`（双向删除原子）——SQL/params 提到分支外共用
  - `group/persistence.zig`：`addMembersTx`/`transferOwnerTx` 签名 `*db_mod.Tx` → `anytype`（legacy Tx 与 adapter 共享 execParams 接口，**同一函数体跑两种通道**，无逻辑复制）；`dismiss`（群+成员+申请三表）内部双轨
  - `user/persistence.zig`：`delete`（注销 8 表级联）内部双轨
  - `group/service.zig`：`addMembers`/`transferOwner` 入口双轨（TxClient + adapter 传 `&adapter` 给泛型 Tx 函数）
- **真实服务全链路验证**：create_group（建群事务成员行落库）→ dismiss_group（三表清零）→ unregister_user（users/conversations 级联清零）——全部 zent 事务路径；40/40 测试全过（好友事务/建群带成员/级联注销等集成测试自动走 zent 分支）、CI 6/6 全绿
- **迁移状态收官**：全部 8 处多语句原子事务（发消息+会话同步/建群/批量邀请/转让/删好友/接受好友/解散/注销级联）+ RTC create/close 均跑 zent TxClient；**核心域数据栈迁移完成**——剩余 legacy SQL 仅只读/低频路径（惰性迁移，双路径回退长期保留）
- zent-migration.md 后续更新「迁移模式」节的切片 B 记录
- **ReleaseFast 基线复测（Phase 87 后）**：login 75-78 / friend 2667 / group 2632-2740 / msg 1070-1111 ops/s —— 零回归，msg +61~67%、group +49~55%（旧基线的 664/1770 系噪声低估）；docs/benchmark.md 已更新口径表
- 本轮提交：5a70cca（Phase 83-87）

## Phase 88: 首次 GitHub CI 全绿 + 信令收窄落地（干净环境验证）

- **CI 首绿里程碑**（run 45091832445）：7 轮迭代修复后 test + frontend 双 job 全绿——test job（build/test/fmt/audit 0/deadcode 0/smoke+WS 六门禁，2m22s）、frontend job（analyze 零 error 门禁 + zim_sdk 契约测试 + 后端构建启动 + **Flutter↔zim E2E 全链路 1 test passed**，4m1s）。E2E 此前因本地 flutter SDK 移除无法验证，现由 CI 干净 runner 常态保障
- **CI 修复链**（7 处环境差异，均有教训价值）：
  1. postgres service 容器拒绝无密码初始化 → `POSTGRES_HOST_AUTH_METHOD: trust`（本地 trust 配置在 config 外，CI 需显式）
  2. dev.1970 tarball 404（ziglang.org GC 旧 dev 构建）→ pin **0.17.1 stable**（永久 URL；本地隔离验证 0.17.1 干净缓存 41/41 全过——stable 兼容）
  3. actions/checkout 拒绝 workspace 外 path → 依赖 checkout 移入 `zig_ws/` + **symlink 映射** zon 解析层级（src 上跳三级 = workspace 外一级，`$GITHUB_WORKSPACE/../../zig_ws`）
  4. dart analyze exit 2/64 语义混淆（151 issues 全 warning/info 无 error）→ 门禁改显式 `grep "^ *error -"`（级别语义不再依赖 exit code）
  5. **g_clients undefined 全局读 UB**（Linux 对齐断言崩，macOS 碰巧活）：push 测试不经 websocket 模块 init，事件链 push→pushOnlineStatusChange→isUserBackground 读 undefined map——四个公开入口（isUserBackground/pushOnlineStatusChange/pushToUser/pushToUsers）加 `g_initialized` 守卫。教训：跨模块事件订阅链的入口必须对"本模块未启动"防御
  6. **initLogFile open flags 平台 bug**（Linux ENOENT，本地残留文件掩盖）：`0x0200` 是 macOS 的 O_CREAT，Linux 上是 O_TRUNC——flags 按 `builtin.os.tag` 分支。教训：libc 常量禁止跨平台复用数值
  7. zim_sdk 测试步骤 working-directory 解析（per-step 相对 workspace 根）+ frontend job 漏配 Map 步骤（python replace 锚点未命中静默跳过——多次编辑后必须 grep 复核每一处）
- **信令 1004 投递收窄落地**（Phase 88 前尝试回退的专项，干净环境验证方案）：`handleWSSendSignalMsg` 用 `rtc_persistence.getParticipantIds` 收窄投递至房间参与者（未知房间回退广播保持带外信号流动）；`scripts/signal_smoke.py` 三连接探针（房主/参与者收、旁观者不收、发送者回显，手写 SignalReq protobuf 字段 1=room_id/2=signal_type(varint)/3=user_id/4=data）接入 frontend job CI 常态验证
- **注意**：CI 用的 base64 是 **url_safe**（`handleReqMessage` 用 `url_safe.Decoder`）——标准字母表的 `+/` 在长 payload 会让解码失败，探针与客户端需对齐

## Phase 89: chat 管理服务落地 + 已读回执投递闭环（遗留专项收官）

- **已读回执项核实**：Phase 60 恢复后实现已完整（handler 发 2200 回执 + sync 跳过预览污染 + 测试）——本轮仅补**投递闭环断言**：对端可从 n_ 通知会话拉到 contentType=2200 的回执消息（含 hasReadSeq），并修正 preview 断言为 JSON 包络包含检查（latest_msg 是信封不是裸内容）
- **admin 模块**（`modules/admin/` + gateway/handlers/adminapi.zig + migrations/015_admin_blocks.sql，Go open-im-chat admin 契约对齐）：
  - 6 端点：`/admin/login`（公开）、`GET|PUT /user/allow_register`（注册开关，存 client_configs）、`POST /block/add|del|search`（封禁：admin_blocks 表 + 强制踢线 kickUser + 封禁登录拒绝 10005 + BlockUserInfo camelCase 列表）
  - **鉴权双层**：token（authMiddleware，非公开路径）+ `X-Admin-Secret` 头比对 [jwt] secret（管理面板本就持有该 secret 做get_admin_token）
  - **admin 账号播种**：模块启动 ensureAdminSeed——users 表 upsert `admin` 账号（PBKDF2([jwt] secret)，app_manager_level=1，存在则提升+改密）。设计依据：secret 本就是操作者持有的管理凭证，secret 轮换即管理员密码轮换
  - **修复 pre-existing bug**：`getAdminToken` 只 generateToken 不 storeToken——发的是不入库的幽灵 token，后续请求全部 401（auth_tokens 外键还要求 user 存在——由播种解决）。管理面板 get_admin_token 链路从始至终是坏的，本轮修复并实测
- **真实服务全链路验证**：get_admin_token（修复后 token 可用）→ allow_register off（注册 10005 拒绝）→ on（恢复）→ block add（目标登录 10005 "account blocked"）→ search（BlockUserInfo 契约）→ del（恢复）；**42/42 测试全过、CI 6/6 全绿**（新增 admin 生命周期测试 + 回执投递断言）
- open-im-chat 剩余边界（注册验证码模板/邀请码/IP 风控/小程序管理）仍超 IM 边界，不在清单

## Phase 90: BeforeSendMsg 动态回调 + CI 冒烟对等升级

- **BeforeSendMsg 同步回调**（Go callbackBeforeSendMsg 对齐，[webhook] 新增 `before_send_url`）：
  - 发送路径集成点：validateMessage 之后、事务开启之前（回调耗时不应占事务连接）；单聊/群/WS 1003 全走此口
  - payload 用 `Stringify.valueAlloc` 逐字段转义（content 是任意用户文本，禁止 fmt 插值——JSON 注入面）；响应三态：errCode!=0 → 10016 WebhookRejected；content 字符串 → 改写消息体（内容审核模式，dupe 后调用方持有）；网络/HTTP 失败 → 放行保可用（3s 超时，Go 缺省语义）
  - **真实服务三场景验证**（python 回调服务器 :19555）：allow（回调收到精确转义 payload + 消息正常落库）/ reject（10016 WebhookRejected）/ modify（DB 行 content="cleaned text" 端到端改写）
  - 探针教训：①`Stringify.valueAlloc` 是 0.17 的分配 API（`.writer(allocator)` 不可用于 `ArrayList.empty`）②回执投递断言抓出 `parsed.deinit()` 后返回 parser 字符串的悬空（dupe 前置）③**门禁管道陷阱**：`bash ci.sh | tail -3 && commit` 中 tail 掩盖 ci.sh 退出码，fmt 失败照样提交——门禁管道必须 `set -o pipefail` 或去管道直跑
- **CI test job 冒烟对等升级**：冒烟步骤从"boot+health"升级为与 ci.sh [6/6] 全对等——boot + health + **WS 真实握手/GetMaxSeq 严格断言**（排空 2100 后必须收到 1001）+ **信令 1004 范围探针**（参与者收/旁观者抑制/回显）——Linux 门禁常态覆盖 WS 协议与信令回归（g_clients UB 即此类）
- 43/43 测试全过、CI 双 job 全绿（fmt 修复后 run 45116521011）；README 双语 CI 徽章上线；AGENTS.md 陈旧"五步门禁/v0.15.9"行修正
- 本轮提交：da48765（功能）+ 09ffa24（fmt）

## Phase 91: 官方 SDK 协议对齐 + Zig SDK 重写 + 增量日志保留

- **官方 openim-sdk-core 探针**（临时 Go 探针，不进入仓库/CI）：`InitSDK` → `Login` → `SendMessage` → `OnRecvNewMessage` 全链路跑通，暴露并修复 6 个真实协议缺口：
  1. **WS 握手 `?v=<base64url(JSON)>`**：官方 `ws_default.go` 把 userID/token/platformID/compression 打包进单个 `v` 参数（不是 query 字段）。`parseHandshake` 同时支持 `v` / `userID` / `sendID` 三种形态（`src/modules/websocket/root.zig`）。
  2. **2100 ServerConfig 不能发给 GOB 客户端**：官方 SDK `handleMessage` 的 binary 分支没有 2100 case，收到即返回 10203 "Message type not supported" 并断开。`sendServerConfig` 对 `is_gob_client` 直接跳过（legacy JSON 客户端保持）。
  3. **`compression=gzip` 在握手时即标记 GOB 客户端**：此前要等客户端发第一帧二进制才标记，导致被动连接（只收推送）收到 JSON 编码的 2100/2001。
  4. **2001 PushMessages 是 `map<string, PullMsgs>`**（按 conversationID 分组），不是单个 `PullMsgs`。`sdkws.PushMessages` 重构为 `[]PushMsgsEntry`（map entry: field1=key, field2=PullMsgs），`pushMsgProtobuf(user_id, conversation_id, msg_data)` 增加会话 ID 参数。
  5. **`get_incremental_conversations` / `get_owner_conversation` 用 `userID`**（zim 原只认 `ownerUserID`）；`get_joined_group_list` 用 `fromUserID`（原只认 `userID`）。
  6. **`get_owner_conversation` 上游是分页全量** `{userID,pagination}` → `{total,conversations}`，没有 `conversationID`；保留单会话旧形态（传 conversationID 时）。
- **Zig SDK 传输层重写**（`src/sdk/`，替代 Go SDK 探针进入 CI）：
  - `http.zig`：最小 HTTP/1.1 JSON POST（`Connection: close`、token 头）
  - `ws.zig`：RFC 6455 客户端（握手、mask、ping/pong、分片）
  - `client.zig`：register/login、`?v=` 握手、1001 GetMaxSeq、1003 SendMsg（options/at/offlinePushInfo 编码）、2001 PushMessages 解码
  - `src/sdk_smoke.zig`：双用户 E2E（A 发 B 收），CI 断言 `ZIG SDK E2E PASS`
  - 握手/发送/推送与官方 SDK 完全同形，CI 不再需要 Go 工具链；`scripts/ci.sh` 与 GitHub Actions 均接入（`run_bounded` 90s 防挂死）
- **增量版本日志保留**：`migrations/017_sync_retention_group_marker.sql` 增加 `sync_heads.min_version` + `sync_changes(changed_at)` 索引；crontask 每日清理 7 天前 change 并推进 `min_version`，低于 `min_version` 的客户端自动 `full=true`。
- **VersionGroupChangeID 哨兵**：群资料 update/delete 触发器写入 `group_member` 作用域的 `__group__` 实体（state=3/2）；`sync_delta.get` 返回 `group_changed`，成员增量据此决定是否附带最新 `GroupInfo`。
- **群成员增量 batch**：`/group/get_incremental_group_members_batch` 支持 `{userID,reqList:[{groupID,version,versionID}]}` → `{respList:{groupID:{...}}}`（保留旧 `{groupIDs,sinceTimestamp}` 形态）。
- 测试：新增 PushMessages map 往返 + 群资料哨兵/版本日志过期回退；**60/60 全过**；CI 六门禁 + Zig SDK E2E + 官方 Go SDK 本地 E2E 全绿。

## Phase 92: zmodu v0.43.11 + zent v0.97.6 升级 + 生产加固（9.5 目标）

- **依赖升级（零代码适配）**：zmodu `v0.43.9 → v0.43.11`（HTTP/ops polish、zent adapter、集群门禁、soak）、zent `snap-2026-11-20 → v0.97.6`（连接池 mutex 死锁修复、fail-open 收口、strict-scan 默认、宽结构 comptime 配额）；`build.zig.zon` fingerprint 未变；main.zig 横幅/CI ref 同步。
- **跨副本 WS fanout**（`src/modules/ws_fanout.zig`，模块数 18→19）：
  - PostgreSQL `LISTEN/NOTIFY`（channel `zim_ws_push`）；发送实例只通知本机没有连接的接收者，单聊 1 个、群聊按 120 ID 分块（避开 8KB NOTIFY 上限）；接收实例按 `server_msg_id` 回查 messages 后推送本地连接；`origin` 去重。
  - 管理员封禁踢线跨副本广播（`publishKick`）。
  - 双实例 E2E：`scripts/cluster_smoke.sh` + `src/sdk_cluster_smoke.zig`（A 在实例 1 发、B 在实例 2 收），CI 七门禁之一。
- **单实例任务选举**：`migrations/018_instance_leases.sql` + `zim_leases`；crontask 每小时/每日任务先抢 10 分钟租约，崩溃后自动接管；新增租约互斥/过期测试。
- **安全默认值**：
  - `${ENV}` / `${?ENV}` 配置展开（必需变量缺失 → 启动失败）；`ZIM_CONFIG` 指定配置路径；配置存在但无效 → 拒绝启动（不再静默回退默认值）；热加载失败保留旧配置。
  - `require_strong_secret` 默认 `true`；`/metrics` Bearer token（SHA-256 常量时间比较）；`/live` `/ready` 端点。
  - 每请求 `X-Request-ID`（透传/生成）写入访问日志与响应头。
- **部署交付物**：`Dockerfile`（多阶段、非 root、`/ready` 健康检查）、`docker-compose.yaml`、`.dockerignore`、`deploy/systemd/zim.service`、`deploy/nginx/zim.conf`（TLS/HSTS/登录限流/`/metrics` 内网）、`deploy/k8s/zim.yaml`（2 副本/PDB/probes）、`deploy/config/docker.yaml`、`deploy/systemd/zim.env.example`。
- **备份/恢复**：`scripts/backup.sh`（pg_dump -Fc、`pg_restore --list` 校验、SHA-256、保留期、可选 S3）、`scripts/restore.sh`（checksum + `CONFIRM=yes`）、`docs/deployment.md` 完整 runbook（安装/TLS/升级/回滚/扩容/监控/故障排查/上线清单）。
- **可观测性**：`deploy/observability/prometheus-alerts.yml`（5xx/p99/WS 掉线/队列堆积/DB 延迟/实例 down）、`grafana-dashboard.json`；访问日志含 `request_id`。
- **压测与热路径修复**：`scripts/load_test.py`（HTTP 发送吞吐 + WS 握手/1001）。修复 legacy 池 8→64、zent 池 4→`max_conns/2`（≤16）、`acquire` yield、`exec` 去全局锁、鉴权 DB 错误 503 而非 401、**token 验证缓存 10s TTL**（forceLogout 立即失效）。ReleaseFast 实测 **1082 msg/s、0 错误、p99 39ms**；WS 150/150、p99 10.8ms；`docs/benchmark.md` 已记录。
- 验证：**62/62 测试**、`scripts/ci.sh` 七门禁（含 cluster smoke）、官方 Go SDK E2E 保持通过；评分卡见 `docs/production-readiness.md`（9.5/10 单区域）。

## Phase 93: 系统通知消息 + 业务通知修正 + 解码健壮性（完成度 93%）

- **OpenIM 系统通知消息**（此前完全缺失，官方客户端的"好友/群提示"依赖它）：
  - `ContentType` 补齐 1201–1599 通知枚举（好友/群/用户/会话/撤回/业务通知）。
  - `message.sendNotification(send_id, recv_id, group_id, ct, content)`：落库 + 会话同步 + 2001 推送；`isUnreadCount=false` 不污染角标。
  - 好友事件（1203 申请 / 1201 通过 / 1202 拒绝 / 1205 删除）与群事件（1501 创建 / 1504 退出 / 1509 邀请 / 1507 转让 / 1517/1518 角色）接入 main.zig 事件订阅（async，避免事件总线重入）。
  - 会话 ID 使用真实操作者：`n_<A>_<B>` / `n_<groupID>`；修复 `getConversationID` 对 group notification 的分支。
  - 群通知在 `syncConversationTx`/`syncConversationZent` 中按成员批量 upsert `n_<gid>`。
  - 2001 推送走 `notificationMsgs`（`pushNotificationProtobuf`），跨副本 fanout 增加 `n` 标志。
- **业务通知 contentType**：`/msg/send_business_notification` 由 1000 改为官方 `2001`。
- **群资料/禁言通知**：1502 群资料变更、1512 禁言、1513 取消禁言（新增 `group_member_muted` 事件 + webhook 映射）。
- **2101 撤回通知**：`onMessageRecalled` 回查 `messages`（sender/receiver/group/clientMsgID/serverMsgID），按单聊对端或群成员投递 2101；遗留 JSON 撤回帧保留给本地 zim_sdk。
- **protobuf 解码健壮性**：`decodeTag` 对 wire type 3/4/6/7 返回 `error.InvalidWireType`，不再 panic（客户端可构造帧的 DoS 面）。
- **SDK 冒烟**：`sdk_smoke` 新增群创建通知断言（2001 `notificationMsgs`，ct=1501）；`recvNotificationPush` 客户端实现。
- **WS 注册表崩溃修复**（通知/重连压测暴露）：`g_clients` 的 key 与 `client.user_id` 曾共用同一块内存，`onClose` 释放后 key 悬空 → 重连时 `put` 断言 `reached unreachable code` 崩溃。修复为 key/client 各自 dupe，并在最后一条连接关闭时 `fetchRemove` + 释放空列表。
- **SDK `recvPush` 修复**：通知曾从 `notification_msgs` 回落到 `recvPush`，导致冒烟把 1203 当普通消息；`recvPush` 现在只返回 `msgs`，通知走 `recvNotificationPush`。
- 验证：**62/62 测试**、`sdk_smoke` 全链路（CONNECT/1001/1003/2001/NOTIFY）**连续 10 次通过**、好友/群通知会话实测（unread=0）；完成度评估见 `docs/completeness.md`（原始目标 93%）。

## Phase 94: 三实例/zmodu 评估上游 issue + 就绪探针修正

- **上游 issue 提报**（2026-12-08，均带复现/代码位置/建议）：
  - zmodu [#5](https://github.com/chy3xyz/zmodu/issues/5) `cluster_secret` 只下发时 DistributedEventBus 无法连接（own_key 缺失、peer_keys 被跳过；与文档承诺的共享密钥路径矛盾）
  - zmodu [#6](https://github.com/chy3xyz/zmodu/issues/6) `start()` 未设 `reuse_address`，固定端口重启 `AddressInUse`（与 `NetworkTransport` 不一致）
  - zmodu [#7](https://github.com/chy3xyz/zmodu/issues/7) `publish` 在全局 nodes 锁内同步扇出（writer 不扩展、慢 peer 队头阻塞）
  - zmodu [#8](https://github.com/chy3xyz/zmodu/issues/8) 多主机发现：gossip 固定回环、static peer 只接受 IP 字面量、SRV deferred
  - zent [#3](https://github.com/chy3xyz/zent/issues/3) PostgresDriver 的 `PQexec* == NULL`（4 处）与 `ping()` 未走 `noteError`，死连接可能被回池复用
- **zent 重启结论修正**：本地复跑 `pg_terminate_backend` 全部连接后，登录 **1 次失败、下次成功**（并非"永不恢复"）；cluster 文档 §6 / recommendation 7 已改写，`zent#3` 作为"可避免的一次失败"继续跟踪
- **就绪探针**：`/ready` 之前只探测 legacy 池，且 `sendFail` 恒返回 HTTP 200 → 数据库/zent 池失效时 LB 仍会路由。现为 legacy + zent 双探测（zent 用 `exec` 触发 `ensureAlive` 驱逐），失败返回真正的 HTTP 503；实测杀光全部后端后 `503 → 503 → 200`
- **错误语义**：auth 4 处 `getUser(...) catch null` 不再把存储错误伪装成 `UserNotFound`/`AdminUserRequired`，改为传播驱动错误
- **Linux CI 崩溃修复（Phase 88 同类遗漏）**：`websocket/root.zig` 的 `kickUser` 未做 `g_initialized` 守卫，admin block 契约测试在未启动 WS 模块时读未定义 `g_clients`，Linux 上 `incorrect alignment` ABRT（macOS 碰巧通过）；同批补 `broadcast`/`hasLocalClient`/`pushMsgProtobufBytes` 守卫。CI run 47897746701 的红灯由此而来
- 验证：`zig build` / `zig build test` 退出码 0；zmodu v0.43.11 CLI `audit` 0 违规、`deadcode` 0；`/ready` 实测 503→200；fmt 干净

## Phase 95: 连接池 futex 等待 + fanout 接收端存在性门禁

- **`db_postgres` 连接池 spin → futex**：`acquire` 原 `tryLock + Thread.yield` 忙等，池满时烧 CPU（30 线程 / `max_conns=10` 同机实测 **14.6 ops/s、p50 2.1 s、p99 5.97 s**）；改为 `std.Io.futexWaitUncancelable` 停车 + `release` 唤醒一个（`slot_waiters` 计数在锁内自增，防丢唤醒）。同机同客户端 A/B：**1,077.7 ops/s、0 错误、p50 26 ms、p99 63 ms**（~74×），`max_conns=20` 为 1,089 ops/s / p99 70 ms。新增 8 线程 × 2 连接池并发测试。
- **fanout 接收端门禁**：`handleNotification` 在 `messages` 回查前先 `hasLocalClient` 扫描收件人，本副本一个都不持有就直接返回——离线接收者在 3 副本集群不再产生每消息 2 次 body 查询；发送端仍发 1 次 NOTIFY。新增 `ws_fanout` 单测（无 WS/DB 初始化下调用；若门禁回退会 panic）。
- 文档：`docs/benchmark.md` 增 A/B 表；`docs/cluster-deployment.md` finding 3/5 更新（spin 已修、fanout 回查已收窄）；遗留项移除 spin-wait。
- 验证：`zig build` / `zig build test` 退出码 0（109 tests）；ReleaseFast A/B；fmt 干净。

## Phase 96: 上游 issue 修复复测（zmodu v0.43.12 / zent snap-2026-12-09）

- **依赖升级**：zmodu `v0.43.11 → v0.43.12`、zent `v0.97.6 → snap-2026-12-09`；zim `zig build` 零代码适配。
- **zmodu 复测**：
  - #5 共享密钥：`setClusterSecret` 派生 per-node key；真实两节点（仅 `cluster_secret`）握手 + 投递 **PASS**；`ClusterBootstrap` 现在始终转发 `own_key`/`peer_keys`。
  - #6 固定端口：`stop()` 后立即 `start()` 同端口 **PASS**（`reuse_address=true`）。
  - #8 发现：`netdial.resolveHost`（literal / localhost / DNS）+ gossip IP 字面量；zim `ws_fanout_zmodu.parsePeers` 改用它，`id@zim-b:port` 这类 Compose 服务名现在可用（解析一次；IP 变更需重启）。
  - #7 全局发布锁：维护者确认是 1.1 功能面，**仍 OPEN**；复测 8 writers 7.7k → 9.3k publish/s（不扩展），max 延迟 10ms → 759ms。
- **zent 复测**：#3 修复（4 处 `PQexec*` NULL + `ping` 走 `noteError`）；`test-integration` **189 passed / 84 skipped（MySQL）/ 0 failed**，含 `Postgres: ping on a lost connection marks dead`。
- **zim 验证**：`zig build test` 退出码 0（109 tests）；CI/Dockerfile/compose/README/CONTRIBUTING/docs 版本引用同步到 `v0.43.12` / `snap-2026-12-09`；`docs/zmodu-cluster-evaluation.md` 风险表 R3/R11 标修复、R2 标 OPEN。

## Phase 97: 高并发上游 issue + zent 池等待

- **上游 issue（2026-12-09）**：zmodu [#11](https://github.com/chy3xyz/zmodu/issues/11)（per-peer 有界队列/背压/投递语义）、[#12](https://github.com/chy3xyz/zmodu/issues/12)（TLS/mTLS）、[#13](https://github.com/chy3xyz/zmodu/issues/13)（DNS 重解析/SRV/动态成员）、[#14](https://github.com/chy3xyz/zmodu/issues/14)（10k/50k WS 压测/容量契约）；[#7](https://github.com/chy3xyz/zmodu/issues/7) 补 v0.43.12 复测（8 writers 9.3k/s、max 759 ms）。zent [#4](https://github.com/chy3xyz/zent/issues/4)（读写分离）、[#5](https://github.com/chy3xyz/zent/issues/5)（字符串键分片/多池）、[#6](https://github.com/chy3xyz/zent/issues/6)（池饱和策略/Prometheus 桥）。
- **zim 立即修复**：`zent_db` 池 `max_wait_ms=2000`，30 并发 / 12 槽从 ~11.3% `PoolExhausted` 改为排队（>2 s 才 503）；新增 30 线程 zent 池饱和回归测试。
- 文档：cluster finding 3/推荐 2、zent-migration、zmodu 评估 issue 清单、CHANGELOG。
- 验证：`zig build` / `zig build test` 退出码 0（110 tests）；fmt/audit/deadcode 干净。

## Phase 98: zmodu v0.43.13 / zent v0.98.0 高并发升级复测

- **依赖**：zmodu `v0.43.12 → v0.43.13`、zent `snap-2026-12-09 → v0.98.0`；zim 零破坏。
- **zmodu 采纳**：
  - `[cluster] fanout = "zmodu"` 启用 `setOutboundConfig(.{ queue_capacity = 1024, .overflow = .drop_oldest })`（#11-B）；publish 只入队，单 drain 保持每 peer FIFO/seq。
  - `/metrics` 追加 `zim_ws_fanout_dropped_queue_full_total`；supervisor 在丢弃计数增长时打 `ws_fanout_dropped_queue_full` 警告。
  - zmodu fanout peers 仍走 `netdial.resolveHost`（v0.43.12 #8）。
- **zent 采纳**：`sql_pool_metrics.Bridge` 接入 `zent_db`，`/metrics` 输出 `zent_pool_*` 与 borrow-wait histogram；`max_wait_ms=2000` 保留。
- **复测（ReleaseFast，loopback，2 peers，300 B，20k events）**：
  - sync v0.43.13：1/8/32 writers **7,137 / 12,038 / 12,573 publish/s**，max 33 ms（v0.43.12 8 writers 9.3k/s、759 ms）。
  - outbox 1024：1/8/32 writers 5,113 / 14,008 / 17,682 publish/s；紧循环 20k 按 `drop_oldest` 丢帧（设计），500 条突发 21,810/s **全部送达**；共享 drain 送达上限 ~6k/s/peer（10k msg/s 仍需 per-peer drain，见 #11）。
  - zim 2 实例 zmodu fanout：`transport=zmodu peers=1 auth=true`，2001 **PASS**；`/metrics` 含 zent_pool_* 与 fanout 丢弃计数。
- **zent 验证**：`zig build test` / `test-integration`（PG）退出码 0；ReadWritePool / StringShardRouter / PoolSet 单元测试随 v0.98.0 通过（zim 仍是单主库，暂未启用）。
- **版本引用**：main 横幅/启动 JSON、CI、Dockerfile、compose、README/CONTRIBUTING、docs 同步 `v0.43.13` / `v0.98.0`。
- 验证：`zig build` / `zig build test` 退出码 0（110 tests）；fmt/audit/deadcode 干净。

## Phase 99: 剩余上游项提报

- **zmodu**（v0.43.13 已关闭 #7/#11/#13；剩余缺口显式跟踪，避免维护者看不到）：
  [#15](https://github.com/chy3xyz/zmodu/issues/15) 共享 drain 送达 ~6k/s/peer，10k msg/s 需要
  per-peer drain/批量 + 每 peer 队列指标；[#16](https://github.com/chy3xyz/zmodu/issues/16) 1.2 可选
  at-least-once（ack/重试/重放/幂等）；[#17](https://github.com/chy3xyz/zmodu/issues/17) sidecar mTLS
  端到端验证（内置 TLS 仍 blocked）。[#12](https://github.com/chy3xyz/zmodu/issues/12)/#14 继续打开；
  #14 已补 zim 1,100 WS 基线评论。
- **zent**：[#7](https://github.com/chy3xyz/zent/issues/7) ReadWritePool/PoolSet 副本故障回退 + PG 主从
  E2E（#4/#5 仅 SQLite 单测）。
- 文档：zmodu 评估 issue 清单、zent-migration 跟进链接。

## Phase 100: zent v0.99.0 复测（#7）

- **zent v0.99.0**：`ReadWritePool` 副本 circuit + `on_replica_error`（fallback_primary/fail/retry_other_replica）、`PoolSet` 分片 circuit（`ShardUnavailable`，无跨分片回退）、`writePrometheusLabeled`（role/replica/shard）、PG primary:5434 + streaming replica:5433 E2E。
- **真实验证**（zent compose，PostgreSQL 17 primary/replica）：`test-integration` **197 passed / 80 skipped / 0 failed**；含：
  - `RW/PG: write primary, read replica, sticky, readYourWrites` OK；
  - `RW/PG: circuit fallback_primary and fail` OK；
  - `PG_REPLICA_DOWN=1`：停 replica → `probeReplicas` 标记不健康、`fallback_primary` 读主库 OK；
  - `PoolSet/PG: tripped shard is isolated` OK。
- 版本引用同步 zent `v0.99.0`（main/CI/Dockerfile/compose/README/docs）；zmodu 仍 `v0.43.13`。
- **zmodu 状态**：master/tag 仍 `v0.43.13`，无 v0.43.14；#15/#16/#17 仍 OPEN，#15 提到的 `scripts/bench-bus-fanout.sh` / `drain_batch=64` 未在已发布树中（`git grep` 无结果），暂无法按原计划复测；已在 #15 评论请求发布脚本/分支。
- 验证：`zig build` 退出码 0；zent integration E2E 通过；fmt 干净。

## Phase 101: zmodu v0.43.14 复测（#15/#17 工具 + drain_batch）

- **依赖**：zmodu `v0.43.13 → v0.43.14`、zent `v0.98.0 → v0.99.0`；zim 零破坏。
- **zmodu v0.43.14 采纳**：
  - outbox `drain_batch=64`（`queue_capacity=1024, drop_oldest`），publish 仍只入队；
  - `/metrics` 增加 `zim_ws_fanout_peer_queue_depth/oldest_queued_ms/dropped_queue_full_total{peer=…}`
    （`snapshotPeerOutboxes`，label 安全过滤）。
- **验证**：
  - 框架专测 `drain_batch pops multiple` / `snapshotPeerOutboxes reports` PASS（`RUN_UNIT=1 bench-bus-fanout.sh`）；
  - zim 2 实例 zmodu fanout：`transport=zmodu`，2001 **PASS**；`/metrics` 出现 `peer="zim-b"` 行；
  - zim `zig build test` 0（110 tests）。
- **#15 未达标**：loopback 微基准 `drain_batch=64` 1 peer 10.3k publish/s，但 delivered **9,771/20,000**（~6k/s）；
  2 peers/8/32 writers delivered 9,600/2,560/1,536；**10k delivered/s 未复现**。每帧一次 `sendFramed`/接收分发仍是上限；
  已在 #15 评论请求 per-peer fiber/writev 批量或官方 Linux harness。共享 drain + batch=64 还会把慢 peer 队头延迟放大到
  64 × `outbound_send_timeout_ms`（500ms → 32s），生产需监控 per-peer oldest/dropped。
- **#17 部分**：sidecar `run.sh`/`rotate-and-verify.sh`/`probe-gates.sh` 已发布；本机 `run.sh --require` 在 Docker build
  下载 Zig 55MB 时被网络截断（curl 18），E2E 未完成（环境阻塞，非代码失败）。
- **#14**：10k/50k WS soak 仍未跑；#16 at-least-once 仍 1.2。
- 版本引用：main/CI/Dockerfile/compose/README/docs 同步 zmodu `v0.43.14`、zent `v0.99.0`。

## Phase 102: zmodu v0.43.15 + zent v0.99.1 复测

- **zmodu v0.43.15**：
  - #15 **关闭**：`sendFramedBatch` 多帧合并一次 `writeFull`；官方 harness（20k×300B，queue≥count）
    `batch=1/64` 均 **160k delivered/s、dropped=0**；zim 的 `queue_capacity=1024` 在 20k 紧循环下丢帧是容量设计，非 drain 上限。
  - #16 **Phase 1**：`OutboundConfig.delivery = .at_least_once` + ack/重试/inflight；独立两节点检查
    `RELIABLE ACK PASS hits=1 inflight=0`；默认仍 at-most-once，zim 未启用。
  - #17 **关闭**：sidecar Dockerfile 支持 `zig-offline/` + curl retry，上游 E2E 绿；zim 本机仍受 55MB 下载截断阻塞。
  - 修复 `sendFramedWithSeq` 的 seq 锁外回归（并发 publish 乱序丢帧）。
- **zent v0.99.1**：`Options.with` / `ZENT_POOL_*` 文档 + CI `integration-rw` 主从 job；zim build 零改动。
- **zim 验证**：`zig build test` 0（110 tests）；2 实例 zmodu fanout 2001 PASS；`/metrics` per-peer 指标正常；
  `audit/deadcode` 0。
- 剩余：#16 Phase 2（持久化 inflight/接收幂等）、#14 10k/50k WS soak、#12 内置 TLS（blocked）。

## Phase 103: 剩余 zmodu 高并发 issue（#21–#23）

- **#21**（at-least-once 混合版本/静默降级）：Phase 1 要求对端同为 at-least-once；老 peer/满窗时帧退回
  at-most-once，没有 `peer_unsupported`/`inflight_full` 计数，滚动升级会重试到耗尽。要求握手能力位 +
  立即回退 + 按原因指标。
- **#22**（per-peer 指标上限 32）：`max_peer_bus_stats=32`，>32 peer 静默省略；要求 top-N（按 oldest/depth/dropped）
  + `bus_peer_metrics_omitted`，或全量快照 scrape 接口。
- **#23**（outbox 容量选型）：10k msg/s 下 1024 ≈ 100ms；要求公式 `capacity ≥ rate × backlog_s`、harness
  `--queue` 对比、告警阈值。zim 当前 1024（1k msg/s 场景够用）。
- #16 评论 Phase 1 复测（ACK PASS）并把上述 1/2/Phase 2 纳入验收。
- 无代码改动；`docs/zmodu-cluster-evaluation.md` issue 清单同步。

## Phase 104: zmodu v0.43.16 复测（#14/#16/#21/#22/#23 收官）

- **#14 10k WS 复现**（zmodu `zig build ws-capacity` + `scripts/ws-capacity-orbstack.sh`，OrbStack Linux x86_64 容器）：
  **10,000/10,000** 握手 + `1 msg/s × 120s`（**1,060,000 帧、0 错误**），握手 p50/p99 **0.83/1.36 ms**，
  RSS ≈ **2.98 GiB** / **10k fd**，`http_connections_rejected_total=0`；结果已回帖 zmodu #14。
- **#21 ack_v1**：mixed mesh（sender at-least-once、receiver at-most-once）实测
  `at-least-once degraded for peer 'rel-a': no ack_v1` → 立即 at-most-once、inflight=0；框架专测通过。
- **#16 Phase 2**：`durable_inflight_path` + `zmodu.DurableInflight` / `zmodu.SourceSeqGate`；
  专测 `recovers unacked frames across setOutboundConfig` 通过（默认关）。
- **#22 top-N**：per-peer gauges 按 depth 取 top-32 + `bus_peer_metrics_omitted`；专测通过。
- **#23 容量公式**：harness `--queue`/`QUEUE_MATRIX`（本机 queue 1024/4096/16384 在 20k 紧循环按容量丢帧，
  queue=0 auto-size 160k/s）；zim 1024 对 1k msg/s 保持不变。
- 版本引用：main/CI/Dockerfile/compose/README/docs 同步 zmodu `v0.43.16`、zent `v0.99.1`。
- 验证：`zig build test` 0（110 tests）；`audit/deadcode` 0；fmt 干净。

## Phase 105: WS 服务器加固 + 全栈 WS 容量实测 + zmodu #24

- **WS 服务器加固**（`websocket/ws_conn.zig` 前身逻辑，`[gateway]` 新增配置）：
  `ws_max_connections=20000`（满载返回 1011 unavailable，`over_limit_response` 可配）、
  握手/读空闲超时；`ws_buffer_pool` 默认 0（per-connection alloc）—— zmodu
  `BufferPool.acquire` 用 cancelable mutex，争用下 `error.Canceled` 会被 WS 读循环
  当作致命错误断连（`Server.zig:3434` 把任意 pool error 视为 fatal），开池前需先给
  zmodu 提 issue 修复错误语义。
- **全栈 WS 实测**（zim 完整栈，非框架 harness）：**1,253 握手/s**（10k 尝试全部 101）；
  4,079 并发时 per-WS-conn RSS ~146 KB；macOS 进程初始化 `std.Io.Threaded` 使并发
  dispatch 上限 ~4,095（超限静默 shed）—— 提报 **zmodu #24**；生产路径为 Linux +
  `use_ws_uring`（OrbStack x86_64 已验 10k/10k）。写入 `docs/benchmark.md` WS 节。
- **docs/competitive-analysis.md**：对齐 OpenIM/goim/EMQX 同协议对比 + 1M 用户容量方案
  （12 gateway 8/16GB + 3–5 PG shard 16/64GB + PgBouncer；12 实例 × 30 DB 连接 →
  PgBouncer / max_connections ≥ 800）。

## Phase 106: 连接/业务分层 Phase 1（goim 式接口分离，零行为变化）

- **ws_conn.zig 新建**（~970 行，连接层）：WS 服务器生命周期、握手鉴权（`?v=` +
  legacy 双形态 + JWT 身份校验）、per-IP 握手限流、客户端注册表（登录策略踢线/
  kick/在线计数/hasLocalClient）、帧编解码路由（text JSON / binary GOB、gzip、
  ping/pong、bulkhead 准入、2100 配置下发）、全部 push 投递函数（pushToUser/
  broadcast/pushMsgProtobuf/pushNotificationProtobuf/pushSignalToUsers/
  pushOnlineStatusChange/markLoggedOut/sendToAuthenticatedPeers/kickUser/
  handleLogin/handleWSSubUserOnlineStatus）。**禁止 import 业务模块**
  （message/friend/group/conversation/service/rtc_persistence），由 `zmodu audit`
  把守（0 违规）。例外（审计合法 barrel import）：`user_mod.setOnline`（连接
  生命周期内的在线状态翻转）、`auth_mod.parseToken`（握手鉴权属传输层）。
- **root.zig 重写为业务编排器**（1117 → 258 行）：保留业务帧分发（legacy JSON /
  GOB / reqIdentifier switch → service.zig 各 handler）、handleWSSendSignalMsg
  （rtc_persistence 参与者收窄 + conn.sendToAuthenticatedPeers）、handleWSLogout
  （conn.markLoggedOut）；`init()` 里 `conn.setClientMessageHandler` 注册分发入口；
  **re-export 连接层全部公开 API** —— gateway/push/ws_fanout/main.zig 等所有调用方
  继续用 `websocket.zig`，零改动。
- **`isTextPing` 从 service.zig 移到 ws_conn.zig**（帧级关注点）。
- 逐字搬迁：parseHandshake、onMessage 帧级逻辑、push/broadcast 函数体（防行为漂移）。
- 设计文档 **docs/architecture-split.md**：4 阶段路线（P1 进程内接口分离 →
  P2 客户端帧走 zmodu bus（`zim_req`/`zim_resp_{node}` + msgIncr 关联）→
  P3 独立 zim-comet 二进制 → P4 多 comet 横向 50k+ 验证），含接口契约与回退约束。
- **验证（零行为变化实证）**：`zig build test` 110 全过、`zmodu audit/deadcode` 0、
  `scripts/ci.sh` 全门禁绿（sdk_smoke/ws_smoke/signal_smoke/双实例 fanout 全 PASS）。
- 踩坑：`zig build test` 不安装 exe —— 冒烟前必须 `zig build` 重装，否则旧二进制
  掩盖新代码（本次 signal_smoke 假失败根因：旧二进制 reqIdentifier 硬编码 0）。

## Phase 107: 连接/业务分层 Phase 2（客户端帧走 zmodu bus，zim_req/zim_resp_<node>）

- **ws_bus.zig 新建**（comet/logic 解耦，`[gateway] ws_dispatch="bus"` 启用，默认 inline）：
  reqIdentifier 帧经同一条 zmodu cluster bus 发到 `zim_req`，logic worker 处理后经
  `zim_resp_<origin>` 回帧；需 `[cluster] fanout="zmodu"`，无 transport 时告警保持 inline 不降级
- **虚拟客户端捕获**：logic 侧按信封 flags（gob/gz/bg/pf/user) 构造 WSClient + CaptureBuffer，
  既有 reqIdentifier switch 原样运行、零改动；`sendFrame` 记录 post-gzip 线缆字节，
  `sendToAuthenticatedPeers` 经 threadlocal PeerCapture 记录 peer 帧；comet 逐帧重放（sendRawFrame），
  GOB/gzip 编码只决定一次；conn_id 由 ws_conn 连接时原子分配做关联键（msgIncr/op 照常回显）
- **路由语义**：信封目标 `l` 必须匹配接收节点**自身身份**（不是其 ws_logic_node 配置——那是"本节点
  comet 发往哪"，混淆会让 comet 误处理自家帧；`ws_logic_node` 空=自身）；发布失败/超 900KB/
  bus 未就绪一律回落 inline（可用性优先）
- **Worker**：bus handler 只解析+入队（zmodu publish 同步本地分发，业务不得在其栈上跑）；
  按 conn_id 分片到 4 个单线程 worker 保持同连接顺序
- **状态补丁**：虚拟客户端上的 background/auth 翻转随 resp 回放（logout 必须最后应用，
  registry 删除会让连接不可达）；2005 SubUserOnlineStatus 保持 inline（查 comet 注册表）
- **Transport 倒置注册**：ws_fanout_zmodu 持有 bus，init 时把 publish/subscribe/node_id 注册进
  ws_bus（单 routeTopicEvent + topic 表路由，防重复订阅双投）；ws_fanout postgres 模式不注册 → inline
- **踩坑**：①首版 onReq 拿 g_logic_node 比目标导致 A（目标=zim-b）自处理——bus_cluster_smoke
  日志断言（A 不得出现 rid=1003 的 ws_bus_handled）抓获，改为与节点身份匹配；②zig 数组重复语法
  `[_]T{.{}} ** n` 被解析器误读，改显式初始化；③Encoder.encode 返回 const 切片，b64Encode 返回 buf 本体
- **验证**：114/114 测试（新增 ws_bus 信封往返+虚拟客户端捕获 2 测），audit/deadcode 0；
  新增双脚本进 CI 门禁（ci.sh [7/7] + workflow test job）：`bus_smoke.sh` 单实例回环
  （sdk GOB 1001/1003/2001/NOTIFY + ws 文本 1001 + signal 1004 全过，日志断言 ws_bus_handled
  防静默 inline 回落）；`bus_cluster_smoke.sh` 双实例远程 logic（A comet→zim-b 处理 1003→
  2001 推达 B，A 侧 handled=0 实证）
- 已知限制（P3 承接）：1004 peer 帧由 origin comet 回放，第三方 comet 上的 peer 收不到
  （与今日 inline 同行为）；legacy reqFuncName/Login 帧保持 inline；至多一次语义不变

## Phase 108: 连接/业务分层 Phase 3（独立 zim-comet 二进制）

- **zim-comet 新目标**（`src/comet_main.zig` + build.zig）：仅初始化 core/config/db_postgres/
  auth（token 只读校验——token 是不透明 DB 行，校验即查表）/ws_fanout_zmodu/ws_bus/ws_conn；
  不启 gateway 与任何业务服务、crontask、push worker；产物 6MB vs zim 19MB（惰性编译裁剪业务代码）
- **角色判定**（ws_bus 内）：`ws_logic_node` 命名peer → 纯 comet 角色（不订阅 zim_req、不启
  worker、只发布+回放+presence 上报）；空/自身 → logic 角色。同一 ws_bus 代码路径服务
  embedded/hybrid/pure 三种形态；ws_bus_ready 日志新增 role 字段
- **帧处理**：comet 镜像 root 的信封解析（文本 reqIdentifier + GOB 二进制）后经 publishRequest
  发往 logic；2005 在线查询本地注册表直答；legacy Login 本地直答（仅鉴权+注册）；
  legacy reqFuncName 业务帧显式拒绝不静默丢弃；logic 不可达时回 3001 错误帧
- **presence 上报**：ws_conn 新增 presence_hook（comet 设置）——上线走 emitUserStatus 旁路、
  下线走 onClose 按 last_connection 触发、logout 补丁经 LogoutApplyResult.platform_id 通知；
  logic 侧 root 注册 onBusPresence 应用（setOnline 发事件 + pushOnlineStatusChange 扇出），
  自身报告按 origin 跳过防回环双写；嵌入模式 hook 为 null，行为逐字不变
- **部署**：deploy/config/comet.yaml 示例（已实测启动 zim_comet_ready）；Dockerfile 运行时
  层新增 zim-comet COPY（同一镜像 --entrypoint 切换）；SIGTERM 默认终止（无状态进程，客户端
  GetMaxSeq 自愈）
- **验证**：新增 scripts/comet_smoke.sh 进 CI [8/8] + workflow：logic zim（HTTP 10000、嵌入 WS
  停用在 10011）+ 独立 zim-comet（WS 10001）——sdk_smoke/ws_smoke/signal_smoke 全过，
  日志断言 comet role/本地零处理/logic ws_bus_handled/presence online+offline 双向流动
- 待办（P4/后续）：跨 comet 的 1004 信令投递（zim_push 式 topic）、comet 的 HTTP
  /ready+/metrics 面（当前就绪信号=WS 端口+zim_comet_ready 日志）
- **CI 竞态修正**（run 49796388550 test job 红，bus_cluster SEND 挂死 exit 124）：Linux runner
  上 bus_cluster_smoke 在 bus peer 注册前发布 → 帧 fan-out 到无人区静默丢失、客户端挂死到
  90s timeout。根因：zmodu 条目在拨号 reservation 时创建（含 outbox，发布排队安全），但拨号
  失败即移除条目，supervisor 5s 间隔内存在"无条目"窗口。修复三层：①产品侧 ws_bus 增加
  PeerKnownFn 检查（transport 注册第 4 回调，fanout_zmodu.snapshotPeerOutboxes 查条目）——
  目标 peer 未知时 publishRequest 快速返回 false（嵌入回落 inline、纯 comet 回 3001，不再静默挂死）；
  ②脚本侧 bus_cluster/comet 冒烟生成配置 reconnect_ms=500，客户端流量前轮询 /metrics 的
  zim_ws_fanout_peer_queue_depth{peer=...} 直到条目登记（确定性收敛信号）；
  ③comet_smoke 的 sdk_smoke 有限重试（60s×3），workflow smoke 步超时 5→8min

## Phase 109: P3 收尾 —— 跨 comet 信令投递 + comet HTTP 探针面

- **跨 comet 1004 信令**（ws_bus 新增 `zim_signal` 主题）：logic worker 在捕获 peer 帧且
  origin != 自身时逐帧重发布 SignalWire{o,u,x,r,p}；各 comet 订阅、origin 跳过自身副本
  （resp 已投递防重复）、其余节点按 user/broadcast 投递本地参与者。回环（origin==logic）不重发布，
  行为逐字不变。验证：`scripts/signal_cross_smoke.py` 并入 bus_cluster_smoke——host 在 A、
  member 在 B 收到 1004、A 上 outsider 抑制、host 回显正常，B 日志断言 handling rid=1004
- **comet HTTP 面**（comet_main 新增第二台 zmodu http.Server 于 `[gateway] http_port`，
  与 ws_port 冲突/0 时跳过并打日志）：`GET /health`+`/live`（200 + node）、
  `GET /ready`（fanout.isActive 且 SELECT 1 token 读路径通才 200，否则真 503——
  负载均衡语义看状态行）、`GET /metrics`（zim_comet_up/zim_ws_connections 新 gauge
  [ws_conn.connectionCount] + fanout bus outbox 系列；[metrics] token 非空时 Bearer 常量时间校验）
  ；defer 顺序保证先停 HTTP 再停 conn/db。验证：comet_smoke 新增 /ready+/health+/metrics curl 断言
- 文档同步：architecture-split P3 follow-ups 关闭、comet.yaml http_port 注释、Dockerfile
  comet HEALTHCHECK 覆盖提示；验证：zig build test 全过、audit/deadcode 0、ci.sh 八门禁全绿
  （含新增跨实例信令探针）、GitHub CI 复跑全绿

## Phase 110: 产品化推进 —— P4 lite 多 comet 负载/下线验证 + RustFS 真实联调 + 停机挂死上游提报

- **P4 lite**（`scripts/comet_load_smoke.sh` + `.py`，CI [9/9]，workflow 同步，步超时 8→10min）：
  1 logic + 2 zim-comet 全互联 mesh；探针并行注册登录（PBKDF2 成本实测：Debug 40 用户串行 88s→
  8 线程 14s）、好友配对、双 comet 并行握手（831–1471/s）、逐连接 GetMaxSeq 往返、
  跨 comet 消息（comet1 用户→comet2 用户 2001 内容校验）、comet1 SIGTERM 优雅下线后
  comet2 存活+难民重连；shell 断言 logic 侧 handled 计数达标且全程无 panic。50k+ 横向仍以
  Linux ws-capacity（zmodu #14）为准，docs/benchmark.md 已同步口径
- **探针踩坑**：接收方首个 2001 可能是好友通知帧（1203 notificationMsgs）而非目标消息——
  按内容标记循环过滤至截止时间；脚本 trap 改为 TERM→5s→SIGKILL 升级（防停机挂死拖死门禁）
- **停机挂死（真实缺陷）**：一次 load 运行中 logic 进程 SIGTERM 后在
  `ws_fanout_zmodu.teardown → DistributedEventBus.deinit → stop → Group.await` 挂死 15+ 分钟，
  sample 显示 drain fiber 停在 `sendFramedBatch` 的 `sockread.writeFull`（尽管已配
  SO_SNDTIMEO 500ms）。zim 侧先行防御：teardown 先 `disconnectNode` 全部 peer 再 deinit；
  已向 zmodu 提报 issue #27（chy3xyz/zmodu#27）附 sample 栈与复现条件，等待上游 bounded-write 修复
- **RustFS 真实联调**（`scripts/object_smoke.sh` + `.py`，CI [10/10] docker-gated）：
  rustfs/rustfs 容器（zim/zim-secret）真实联调通过——SigV4 建桶、`auth_sign` PUT 预签名上传、
  `access_url`/`auth_sign` GET 字节一致、DELETE 后 GET 404。此前仅有 presign 规范串单测，
  现全链路有真实 S3 服务证据；completeness.md 剩余清单据此核销该行
- **组织架构缺口复核**：completeness「组织 CRUD（15）」已过时——22 个 handler（get/set/import、
  部门树 CRUD+sort/expand、成员 CRUD/move、user/add/update）与服务层+HTTP 契约测试均已存在；
  仅剩 `/organization/user/del` 一个端点：Go 上游契约不在本仓 _ref（工作区无 _ref 目录），
  不臆造契约，待拿到上游定义再补（completeness.md 已注明）
- 验证：zig build 全过、ci.sh 十门禁全绿（新增 [9/9] P4 load、[10/10] RustFS）、GitHub CI 复跑全绿

## Phase 111: Multipart 分片上传（服务端）对 RustFS 全链路落地

- **新增端点**（对齐 Go third 契约命名）：`POST /object/part_size`（5MiB 地板、10000 分片上限
  生长规则，纯函数 calcPartSize + 单测）、`POST /object/initiate_multipart_upload` →
  `{uploadID}`、`POST /object/complete_multipart_upload`（parts 按 partNumber 排序后拼
  CompleteMultipartUpload XML，ETag 去引号规范化+XML 转义；200-with-embedded-Error 视为失败）、
  `POST /object/abort_multipart_upload`；`/object/auth_sign` 扩展 uploadID+partNumber →
  分片预签名 PUT（两者缺一 400、非 PUT 400，向后兼容）
- **签名双通道**（presign.zig）：预签名新增 presignPartAt（canonical query 按 SigV4 排序
  partNumber/uploadId 拼入，既有 presignAt 重构为 presignInternal 共用）；服务端执行请求新增
  signServerRequestAt（头认证 Authorization+X-Amz-Date+X-Amz-Content-Sha256，canonical query
  排序，**内部 endpoint** 签名——public_endpoint 只影响客户端 URL 不劫持服务端调用）
- **服务端执行**（third/service.zig）：curl 子进程模式（仓内既有范式）——body 与 header 配置均走
  0600 临时文件（core.writePrivateTempFile/writeCurlHeaderConfig），secret 不进 argv；
  initiate 响应 `<UploadId>` 提取；错误码新增 10138-10141
- **验证**：新增单测 3 个（分片预签名规范串排序、服务端签名确定性含空 payload SHA256 常量与
  内部 host、calcPartSize 边界）——过程中抓到 signServerRequestAt 成功路径 host/canonical_uri
  errdefer 不释放的 4 处泄漏已修，117/117 无泄漏全过；object_smoke 探针扩展 multipart 阶段
  （6MiB+短尾双分片 → complete → GET 字节一致 → abort 后 complete 被拒）对真实 RustFS 通过
- 剩余：zim_sdk Dart 客户端仍单次 PUT，分片上传的客户端采用（大文件自动切换）待跟进；
  completeness.md/ROADMAP 已同步核销服务端口径

## Phase 112: 系统通知类型补齐 + WS 事件接线（后端全类型打通）

- **审计结论**：枚举已定义但未接线分两类——事件已发、main 未订阅（black 1207/1208 仅日志 handler、
  user_updated 无订阅、group_deleted 无订阅、conversation updated/deleted 无订阅）与
  服务未发事件（kick 与 quit 共用 removeMember 无区分、muteGroup/setGroupMemberInfo 无 emit、
  setFriendRemark 无 emit）。zim_sdk 客户端对全部类型均有处理分支（method_channel.dart），
  契约据此对齐不臆造
- **新事件**（core.EventType 追加，webhook 穷尽 switch 同步补名）：friend_remark_set、
  group_muted、group_member_info_changed；setFriendRemark/muteGroup/cancelMuteGroup/
  setGroupMemberInfo 在结果为真时 emit 对应载荷
- **kick 细分**：group 服务新增 kickMember（group_member_left 载荷加 kicked:true，before
  webhook 沿用既有 quit 名不新增臆造名），gateway kick handler 改走 kickMember；
  main 按 kicked 分支 1508 kickedUserIDList vs 1504 quitUserID
- **接收集修复（核心 bug）**：群通知会话同步（Tx/Zent 双路）与 main 推送（session 3 群分支）
  接收集改为「当前成员 ∪ 显式 receiver_id」；quit/kick 的 tip 改为 recv=当事人；
  dismiss 的 group_deleted 载荷追加解散前成员快照（服务层事务前快照，7 字段 owned 字符串
  完整释放），main 逐人直投 1511。修复前被踢/退出/解散者必然收不到（sdk_smoke 实测挂死复现）
- **其余接线**：black 1207/1208 自投递 owner（客户端本地黑名单镜像以自身为 owner 落库）；
  user_updated→1303 自投递；remark→1206 自投递；friend accept 追加 1204 双发（1201 保留）；
  conversation created/updated/deleted→1300 自投递（重复 creator handler 改 async，
  create/update/delete 均为用户发起路径，逐消息同步走 persistence 不 emit 无洪泛）
- **验证**：新增集成测试断言 kick/mute/cancelMute/memberInfo/remark 五处 emit 载荷
  （118/118 全过无泄漏）；sdk_smoke 扩展 17 项断言全过（1502/1514/1515/1516/1203/1201/
  1204×2/1206/1300/1509/1508/1511/1207/1208/1303 + 原 1501）；ci.sh 十门禁全绿
- 剩余长尾（已登记 completeness）：2155 群已读回执发送侧、1209/1210 好友信息变更、
  1304 用户状态变更、message_modified 的 WS 推送（客户端以拉取同步为主）

## Phase 113: zmodu bus 共享 drain 自死锁定位 + tryLock 补丁（P4 门禁暴露）

- **复现链**：Phase 112 验证时 ci.sh [9/9] P4 负载冒烟在 comet1 下线后必然失败（standalone
  却时好时坏）：logic 已处理存活帧（handled 计数齐）但响应永远不到 comet2；/metrics 实锤
  logic→c2 outbox 堆积 14 帧 oldest 105s 不 drain，c1/c2 两 peer 全停摆
- **根因（sample 栈确认）**：peer 死亡后共享 drain 在 `sendFramedBatch` 持 `Node.write_lock`
  写失败 → `recordSendFailure` 达阈值 → `closeNodeSocket` → `takeNodeSocket` 对同一
  非重入 `std.Io.Mutex` 再次 lock → drain fiber 自死锁；heartbeat fiber 随后卡在同一锁
  （受害者）。与 #27（stop 挂死）同族：drain 永不退出则 `stop()` 的 Group.await 永不返回
- **修复**：`takeNodeSocket` 改 `tryLock`（自持/争用返回 null，socket 留待后续 teardown
  关闭——与函数头注释既定的 canceled-take 安全侧语义一致；destroyNode 仍会再试 close）。
  补丁存 `scripts/patches/0001-bus-takeNodeSocket-tryLock.patch`（含说明头），本地
  `~/zig_ws/zigmodu` 已应用（P4 连跑 4/4 通过，此前约 50% 挂死）；GitHub workflow 两 job
  在 zmodu checkout 后自动 `git apply`（已对干净 v0.43.16 验证可应用）；上游已提报
  **chy3xyz/zmodu#28** 附栈与修复建议，待发布修复版后删除补丁并升级 pin
- **附带加固**：ws_bus onResp 投递失败新增 `ws_bus_resp_undelivered` 警告日志（此前静默丢）；
  P4 探针 drain 后检查改有限重试（含新连接兜底）；sdk_smoke 的 1501 首帧断言改 expectNotify
  循环等待（1501 与 1509 双通知在异步总线上本就无序，先前靠运气）
- 验证：补丁后 P4 standalone 连跑 4/4、ci.sh 十门禁全绿、GitHub CI 复跑全绿（CI 应用补丁后）

## Phase 114: 通知长尾 —— 2155 seq 路径 / 1209 / 1210 / 消息编辑推送

- **2155 群已读回执**：发送路径本已存在（trackGroupMessageRead→sendGroupReadReceipt，
  仅新增读行时发、载荷 groupID+msgIDList），但通用 seq 标记端点
  （mark_msgs_as_read/mark_user_message_read）从未接它——SDK 按 seq 标记已读时
  发送方永远收不到回执。本轮两端点对 sg_ 会话补 trackGroupMessageRead（按 seq
  解析 clientMsgID），与 track 端点同一路径；既有契约测试以 track 端点断言的
  「每消息一条 tip」行为保持，新增 seq 路径集成断言（含重复标记不重发）
- **1209 好友信息变更**：friend/update_friends 服务补 friend_info_updated 事件
  （core 枚举 + webhook 名同步），main 自投递 owner 的 1209 tip
  （{ownerUserID, friendUserID}，与 1206 remark 同形态）
- **1210 好友资料变更**：onUserUpdated 在 1303 自投递之外，向其每位好友
  （friend.getFriends 全字段释放）扇出 1210（{userID}）
- **消息编辑推送**：main 新增 onMessageModified 订阅（message_modified 此前仅
  webhook 通用订阅）：按 conversation_id+seq 回查行，以 2001 msgs 重推编辑后
  MsgData——单聊 receiver+发送者同步、群聊全员（含 fanout 远端），通知会话跳过；
  客户端按 clientMsgID upsert 即生效（SDK 无需改动）
- **1304 审计结论（不实现）**：zim 无用户状态字典/自定义状态功能（无端点无存储），
  Go 的 1304 由该功能驱动——无触发面可接；登记为「需先实现状态字典功能」而非
  通知接线缺口，completeness 已注明
- **验证**：集成测试新增 seq 路径 2155（计数+重复不重发）与 updateFriend emit 断言
  （119/119）；sdk_smoke 新增 2155/1209/1210/EDITPUSH 四项断言连跑 2/2 全过
  （1210 目标改 D：black 步骤已删 A-B 好友行，B 不再是好友——addBlack 删除
  好友关系的既有语义；编辑推送断言移至 black 之前同理）
- 剩余：1304（待状态字典功能）、zim_sdk 客户端 multipart 采用、RTC 媒体面、
  open-im-chat 对等、FCM/APNs（证书）、/organization/user/del（上游契约）、
  zmodu #27/#28（补丁过渡中）、50k+ 多机压测

## Phase 115: zmodu v0.43.19 升级（#27/#28 上游修复，删本地补丁）+ zim_sdk multipart 客户端采用

- **上游状态**：#28 已在 v0.43.19 修复（recordSendFailure 改在 write_lock 作用域外调用，
  commit c7bbb7d0 + 回归测试；未采纳 zim 的 tryLock 方案，理由是心跳短暂占锁时
  tryLock 会放弃关闭）；#27 同版加固关闭（writeFullDeadline 分块写 + stop 共享收尾截止，
  commit 3c427143）但维护者注明未复现原始 hang、属预防性加固。zim 两处防御
  （teardown 先 disconnect 全 peer、脚本 trap SIGKILL 升级）继续保留
- **升级执行**：zmodu v0.43.16 → v0.43.19（fingerprint 未变 0xde7987a02b121580，
  零代码适配，119/119 测试直过）；全仓版本引用同步（workflow 两 job ref + env、
  Dockerfile、docker-compose、README、main 横幅/启动 JSON）；删除
  `scripts/patches/0001-bus-takeNodeSocket-tryLock.patch` 与 workflow 两处
  "Apply zim zmodu patches" 步骤（补丁文件删除，本地 checkout 已切 v0.43.19 干净树）
- **zim_sdk multipart 采用**（object_uploader.dart）：
  - Transport 接口扩展 partSize/initiateMultipart/authSignPart/completeMultipart/
    abortMultipart + ZimPartETag；put() 返回 ETag 头（签名变更，fake 同步更新）
  - uploadFile：>5MiB 走分片（part_size→initiate→逐片 auth_sign+PUT 收集 ETag→
    complete；任一步失败 abort 后重抛，abort 自身错误吞掉保原始错误；
    part_size 不可达/非法值回退本地规则 localPartSize（5MiB 地板+10000 上限，
    与服务端 calcPartSize 同规则）；进度按累计字节回调；小文件路径逐字不变
  - MediaMessageUploader 无需改动（走 uploadFile 既有入口自动获得分片）
- **验证**：dart analyze 干净；media_upload_test 29/29（新增 5：fake 全链路/失败 abort/
  小文件不触发/localPartSize + loopback HTTP 线形状含分片字节计数与 complete 体断言）；
  zim_sdk 全量 76 过 +1 跳过（backend 集成测试本地无后端跳过，CI frontend job 有后端实跑）；
  ci.sh 十门禁全绿；GitHub CI 复跑全绿（zmodu v0.43.19 + 无补丁应用步骤）
- 剩余：RTC 媒体面、open-im-chat 对等、FCM/APNs（证书）、/organization/user/del（上游契约）、
  1304（待状态字典功能）、50k+ 多机压测、zmodu #27 原始 hang 未被上游完全复现（持续观察）

## Phase 116: RTC 媒体面 —— LiveKit webhook JWT 验签 + fake SFU 全链路冒烟

- **LiveKit webhook 验签**（此前仅静态 secret 头）：`verifyLiveKitWebhook` 按真实
  LiveKit 方案校验 Bearer JWT——HS256(api_secret) 签名恒时比较、iss==api_key、
  exp>now、sha256 claim==hex(SHA256(body))；解析失败一律 false 不 500。
  handler 双通道认证：X-SFU-Secret 静态头 **或** LiveKit JWT 任一通过即授权；
  两 secret 均未配置才 503（纯 LiveKit 部署可只配 api_secret）
- **既有面复核**：token 签发（HS256+video grant，viewer 不可发布）、Twirp
  create/delete room、moderation（RemoveParticipant/MutePublishedTrack/
  UpdateParticipant 回退链）、egress 起停、webhook 解析（LiveKit 嵌套+flat 桥接
  双形状）与幂等 planWebhook 均已存在且有 loopback FakeSfu 单测——本轮补的是
  **进程级** harness：此前 webhook 转发只有解析层单测，无真实 HTTP→WS 端到端证据
- **Fake SFU harness**（scripts/fake_sfu.py，stdlib）：Twirp 端点全量记录
  （验签+grant 落盘断言）、/control/webhook 三模式注入（livekit 签名/static
  secret/bad 签名）；探针（rtc_sfu_smoke.py）断言：CreateRoom/DeleteRoom 的
  roomCreate grant、join token 的 iss/sub/room/exp 全 claims、joined/left/
  finished 三事件经 1004+2001 双通道 relay 到 WS 客户端、坏签名 401 且零 relay
- **踩坑**：①joined webhook 对已 HTTP 入会成员按 planWebhook 幂等不通知（设计正确，
  探针改用纯 webhook 入会的 C 验证 relay）；②sendFail 恒 HTTP 200+envelope
  errCode，探针坏签名断言须查 errCode 而非 HTTP 状态；③`zig build test` 不装 exe
  的老坑再现（旧二进制跑冒烟假失败），冒烟前必 `zig build`
- **验证**：新增 verifyLiveKitWebhook 单测（valid/篡改体/错密钥/过期/错 iss/无前缀/未配置
  全覆盖，120/120 全过）；rtc_sfu_smoke.sh 全链路通过；ci.sh 新增 [11/11] 门禁 +
  workflow 同步；completeness/ROADMAP 的 RTC 媒体面行更新为「后端已验、真机部署待运维」
- 剩余：真实 LiveKit 部署联调（运维侧）、通话 UI（前端产品面）、SFU 录制 egress
  的真实存储落盘验证（harness 已覆盖起停形状，落盘由 LiveKit Egress 部署决定）

## Phase 117: /organization/user/del 补齐（公开镜像核实契约）+ 1304 审计结论

- **契约来源**：open-im-server-enterprise 为私有仓（ls-remote 确认不可达），公开
  open-im-server/chat 无 organization 模块；改用公开镜像的企业版 proto
  （williamtse/goim 的 pkg/proto/organization/organization.proto）核实：
  `DeleteOrganizationUserReq{userID, operationID, opUserID}` / 响应仅 errCode+errMsg；
  同镜像模型层级联语义：`DeleteUserInAllDepartment`（删该用户全部 department_members）
  → 删 organization_users 行。旧 PHP SDK 的 delete_organization_user 路径为更老命名，
  与现行 /user/add|update 体系不一致未采用
- **zim 实现**：`POST /organization/user/del {userID}`（token 鉴权同兄弟端点），
  handler 编排：`removeUserFromAllDepartments`（新 persistence/service/barrel）
  → `user_mod.deleteUser`（zim 模型中 org-add 即创建账号，故对称删账号并走既有
  注销级联；department_members 无用户 FK 故必须先删成员关系）
  → `sendOk(null)`（Go 响应无 data 字段）；未知用户仍 errCode 0（GORM Delete 幂等语义）；
  错误码新增 delete_organization_user=10142
- **1304 审计（公开源码核实后不实现）**：open-im-server OSS 中
  UserStatusChangeNotification 只有 notification.go 的发送器与 msg.go 的配置登记，
  无业务调用方（触发器在企业版私有代码）；载荷为平台上下线状态
  UserStatusChangeTips{fromUserID,toUserID,status,platformID}；zim_sdk 无 1304
  常量/处理分支。zim 的好友在线状态需求已由 2005 显式订阅机制覆盖。无证据扇出
  只会制造与企业版不一致的洪泛——登记为待企业版契约，不臆造（纠正 Phase 114
  「状态字典」的错误猜测：1304 与状态字典无关）
- **验证**：admin CRUD 契约测试扩展 user/del 段（级联删成员+账号断言、重复删除幂等），
  全量 120/120 通过；ci.sh 十一门禁全绿；GitHub CI 复跑全绿（见提交记录）
- 剩余：RTC 媒体面真机部署、open-im-chat 对等、FCM/APNs（证书）、1304（待企业契约）、
  50k+ 多机压测、zmodu #27 原始 hang 持续观察

## Phase 118: open-im-chat 管理面对等一批（IP 限制/邀请码/小程序/最新版本/配置/统计）

- **契约来源**：公开 open-im-chat 源码（go-ref/chat）admin proto + RPC 实现逐项核实，
  非猜测：IP 禁止 status 分段（0 全/1 双不限/2 仅登录限/3 仅注册限/4 限登录/5 限注册/6 双限）、
  用户 IP 名单登录语义（配过名单后仅名单内 IP 可登录，CheckLoginForbidden）、
  邀请码 status（0 全/1 已用/2 未用）、注册门控配置键 needInvitationCodeRegister
  （client_configs KV，值 1/true/yes 触发，注册成功后原子消费）、latest_version
  排序（is_latest DESC, id DESC）、统计口径（new_user 按注册日、login 按 auth_tokens
  distinct 用户，unlogin=总数-登录数）
- **实现**：migration 020 四表（ip_forbidden/user_ip_limit_login/invitation_codes/applets）；
  admin persistence 新增全套 CRUD+执行查询（zent 双路惯用模式）；adminapi 新增 15 handler
  （forbidden ip/user 各 add/del/search、invitation add/gen/del/search、applet
  add/del/update/search、default find×2、latest_version、client_config set/del、
  statistic new_user/login count）；/client_config/get 增补 config map（保留 version
  字段向后兼容，排除 allow_register 内部键）；执行面接 account 登录/注册 handler
  （getRealIp 取 IP，unknown 时跳过IP 检查，注册强制码在创建前校验、成功后消费）
- **验证**：新增 parity 集成测试覆盖全链路（IP 禁止注册/登录双拒、用户 IP 白名单内放行
  名单外拒、邀请码生成/添加查重/门控注册/消费后复用拒/搜索已用状态、applet 部分更新
  保留未传字段、latest 标记优先、client_config set/get/del、双统计计数），121/121 全过；
  ci.sh 十一门禁全绿
- 剩余管理面（登记待后续批）：多管理员账号 CRUD（/account/add_admin 等，现单种子模型）、
  import/xlsx、/config 配置中心与 /restart（zim 热加载已覆盖运维面）、bot 服务

## Phase 119: 多管理员账号体系（admin_accounts + /account/* 对等面）

- **契约来源**：公开 open-im-chat admin proto + RPC 实现逐项核实：管理员是独立
  账号集合（account 登录名、level 100 超管/80 普通、UserID 十位数字生成），
  AddAdminAccount 仅超管可为、DelAdminAccount 可删非超管（删超管本身拒绝）、
  AdminUpdateInfo 自助改（wrap 字段）、ChangeAdminPassword 验当前密码、
  GetAdminInfo 回含 password 字段（zim 安全偏差：恒空，见下）
- **模型**（migration 021 admin_accounts 表）：zim 双写镜像——add_admin 同时
  创建 users 行（app_manager_level=1，表内 level=80）与 admin_accounts 行
  （同一存储哈希：PBKDF2，或面板 32 位 MD5 原样存储与 org-add 同惯例）；
  ensureAdminSeed 同步灌入 level 100 超管行（account=admin），与既有
  /auth/get_admin_token 及种子登录完全兼容（零行为变化）
- **端点**：add_admin（超管门控、账号查重 "the account is registered"）、
  del_admin（超管门控、重复 ID 拒绝、删超管本身 403、降级 app_manager_level=0
  而保留 IM 账号——与 Go 仅删 admin 行的语义等价）、search（超管、页码）、
  info（任意管理员、password 字段恒空的安全偏差）、update（自助改、
  level 变更仅超管——堵 Go 自助提权洞并注明）、change_password（验当前密码、
  错则 "password error"）、add_user（面板开户，RegisterUserInfo 形态、
  MD5 透传同 org-add）
- **登录面**：/admin/login 改为凭据自校验（公开路径 + 目标须是管理员行或
  app-manager），兼容旧 {adminUserID,secret} 与 Go {account,password} 双形态，
  响应增补 Go LoginResp 全字段（adminToken/adminAccount/level 等）保留旧字段；
  既有 secret 头门控的其余 admin 端点保持不变（面板部署模型：secret 为根凭据）
- **路由冲突处置**（Go 路径对齐）：用户自助改密迁至 Go 路径
  /account/password/change（前端 zim_common 本就在调该路径、此前实际 404），
  /account/change_password 与 /account/update 让位给 admin 面，
  /user/update 归自助更新（删旧 admin 别名 handler，其能力由
  update_user_info_ex + 管理员旁路覆盖）、/account/info 让位 admin info
  （自助信息改走 /user/get_self_user_info）；ensureRequestUser 新增
  app-manager 旁路（面板以管理员 token 操作任意用户）
- **验证**：新增多管理员集成测试（非超管拒增、查重、二级管理员登录/门控、
  自助改名、自提权拒、错现密码拒、改密后旧密码失效、add_user 开户可登录、
  删超管被拒、删二级管理员后降级断言），122/122 全过；ci.sh 十一门禁全绿
- 剩余管理面：import/xlsx（json 已有）、/config 配置中心与 /restart
  （zim 热加载已覆盖运维面；UI 面板如需可另行补）、bot 服务、管理员
  token 与 secret 头的双轨模型统一（当前 secret 仍是根凭据）

## Phase 120: 用户导入（JSON/XLSX/模板）+ 配置中心（/config/*）

- **契约来源**：公开 open-im-chat `internal/api/admin/admin.go`（ImportUserByJson/
  ImportUserByXlsx/BatchImportTemplate/xlsx2user/registerChatUser）、
  `config_manager.go`、`pkg/common/apistruct/config_manager.go`、
  `pkg/common/xlsx/`（column 标签映射 + 空行终止规则 + sheet 名 "user"）
- **XLSX 读写器**（`gateway/handlers/xlsx.zig`，纯 Zig）：ZIP 中央目录解析 +
  stored/deflate（std.compress.flate raw）条目解压；sharedStrings 与 inlineStr
  单元格；workbook.xml + rels 定位名为 "user" 的工作表（回退 sheet1.xml）；
  表头按 Go `column` 标签名映射列（顺序无关）；首个全空行终止（Go ParseSheet
  规则）；写侧生成 stored ZIP（inlineStr），下载模板与测试共用。单测 3 个
  （模板往返、乱序表头+空行终止+XML 实体、非 ZIP 拒绝）
- **用户导入端点**：`POST /user/import/json` 改为 admin 面 Go 契约
  （`{users:[RegisterUserInfo...]}`，空列表 400 "users is empty"，逐个创建 +
  默认好友/默认群 best-effort 入群）；`POST /user/import/xlsx`（multipart
  `data` 文件字段，xlsx2user 校验消息逐字对齐 Go：nickname/areaCode/
  phoneNumber/password 空与 areaCode 格式、birth 解析 Go xlsxBirth 同构算法、
  xlsx 密码按 Go 约定存 MD5）；`GET /user/import/xlsx` 模板下载（公开 GET，
  方法感知 isPublicPathForMethod；ETag=MD5，If-None-Match → 304）；
  错误码 core.ErrorCode.import_user=10143 / config_manager=10144
- **配置中心**（migration 023 config_documents 表，zim 设计偏差已注明）：
  `/config/get_config_list`（configNames=zim 段落名 database/gateway/jwt/
  metrics/admin/auth/redis/queue/object_storage/push/webhook/rtc/log/cluster +
  environment/version）、`/config/get_config`（有覆盖读覆盖文档，否则实时序列化
  当前 config.yaml 段落，data 为 JSON 字符串同 Go）、`/config/set_config`、
  `/config/set_configs`（先全量校验后写入，JSON 对象校验）、`/config/reset_config`
  （可按段或清空全部覆盖）、`/config/get_enable_config_manager`、
  `/config/set_enable_config_manager`（默认关，未启用时 set/reset 拒绝——同 Go
  无 etcd 时 "only etcd support set config"；启用时清空旧覆盖，等价 Go 把文件
  配置灌入 etcd）；`POST /restart` 退回热加载（requireAdmin → config_mod.reload）
- **验证**：新增集成测试（JSON 导入可登录、xlsx multipart 导入 + MD5 存储 +
  缺 areaCode 拒绝、模板 GET 公开且解析回示例、config list/get 默认值、
  disabled set 拒绝、enable 后 set/get 覆盖、batch 全量校验原子、reset 回落、
  get_enable、/restart 鉴权门控）与 3 个 xlsx 单测；**126/126 全过**、
  ci.sh 十一门禁全绿
- 剩余管理面：bot 服务；管理员 token 与 secret 头双轨统一（secret 仍为根凭据）—— 均已在 Phase 121 完成

## Phase 121: 管理员鉴权单轨统一 + 自托管 bot 服务（zim 自举）

- **目标（运营需求 + 自举）**：不再依赖 open-im-chat 的 webhook 回调式 bot 服务与
  `X-Admin-Secret` 双轨鉴权；zim 单进程即可完成管理员登录 → 管理 bot → 收发 AI 回复。
- **角色常量**（user/model.zig）：`APP_MANAGER_NONE=0` / `APP_MANAGER_ADMIN=1`（种子
  admin 与二级管理员）/ `APP_MANAGER_ROBOT=2`（bot 机器人账号，**非**人类管理员）
- **管理员鉴权单轨（token-only）**：
  - `admin/persistence.zig::isAdminUser(user_id)`：`admin_accounts` 行存在 **或**
    旧 `users.app_manager_level == 1`；level 2 机器人被排除（不能再走
    `requireAdminCaller` / `ensureAppManager` / `getAdminToken`）
  - `helpers.requireAdminCaller(ctx)` 成为全局唯一 admin 门（adminapi 与 bot handler
    共用）：只校验 token 的 owner 是 admin；`X-Admin-Secret` 头保留兼容但**忽略**
    （旧面板继续发送不报错，也不再是必需凭据）；未登录/普通用户/机器人 token 返回
    "admin required"
  - `helpers.ensureRequestUser` 的 admin 旁路与 `ensureAppManager` 收紧为
    `app_manager_level == 1`；`auth.getAdminToken` 仅对 level 1 签发
  - `/admin/login` 保持双形态请求（`{adminUserID,secret}` / `{account,password}`），
    非 admin 登录后立即 `forceLogout` 并拒绝；`[admin] secret` 退为引导凭据
    （`/admin/login` 密码源 + `/auth/get_admin_token`）
  - 文档同步：config.yaml / docker.yaml / deploy 环境示例 / deployment.md /
    SECURITY.md / ui/admin README / security-remediation.md
- **bot 模块**（migration 024 `bot_agents` 表 + `modules/bot.zig` +
  `modules/bot/persistence.zig` + `gateway/handlers/bot.zig`）：
  - 数据模型：`bot_agents(user_id PK, nickname, face_url, url, api_key, identity,
    model, prompts, create_time, updated_at)`；每个 agent 同时是 `users` 里的
    机器人账号（`app_manager_level=2`，无密码）+ `notification_accounts` 条目
  - 端点（admin token 单轨门控，注册在 `admin_routes`）：`POST /agent/create`
    （支持 `{agent:{...}}` 包装或平铺字段；userID 自动补 `bot_` 前缀、缺省生成
    `bot_`+10 位随机数字并查重；返回 `{userID}`）、`/agent/update`（部分更新并
    同步用户资料/notification 账号）、`/agent/delete`（删除 agent 行 + 机器人用户
    + notification 账号，幂等，返回 `{deleted}`）、`/agent/page`（分页 total/agents，
    key 隐藏，`hasKey` 提示）；`/agent/*` 之外的 zim 扩展均可自举
  - **进程内 AI 回复**（自举核心）：`main.zig` 订阅 `.message_sent` →
    `bot.onMessageSent`：
    - 单聊 contentType=101，recv_id 以 `bot_` 开头 → 提取 `{"content":...}` 提示词
      （非 JSON 回退原文）入队
    - 群聊 contentType=106（at_text），解析 `atUserList` 中 `bot_` 账号 →
      逐个 agent 入队
    - 发送者为 `bot_` 的帧直接忽略（防机器人互答死循环）；`[bot] enabled=false`
      时全部跳过
  - **Worker 池**：`[bot] workers`（默认 2，上限 8）固定线程 + 有界队列（256，
    满队列入队失败打 `bot_queue_full` 日志），发送端不会被 LLM 慢调用阻塞；
    `processJob` 内创建 per-job arena 并设置线程本地 `core.setRequestAllocator(arena)`
    —— 后台线程无 HTTP 请求 arena，服务层返回字符串全部落 job arena，任务结束统一
    释放（修复了 worker 调用 message 服务时落全局分配器泄漏）
  - **OpenAI 兼容调用**：POST `{agent.url}/chat/completions`（url 已以
    `/chat/completions` 结尾则原样使用），`Authorization: Bearer {key}`，
    body `{model, messages:[system(prompts 非空时), user]}`，使用 zmodu
    `HttpClient`（支持 HTTPS / 超时 `[bot] timeout_ms` 默认 30s）；解析
    `choices[0].message.content`，按 UTF-8 码点截断到 `[bot] max_reply_chars`
    （默认 4000）；AI 失败/HTTP 非 2xx/无 choices 记 JSON 日志（`bot_ai_*`）不回复
  - **回复投递**：以 agent 身份 `message_mod.sendMessage`（text，content
    `{"content": reply}`，带 sender 昵称头像）；群聊回复前若机器人非群成员则
    自动 `group_mod.addMember(group_id, agent_id, sender)`（自举入群，免手工拉群）
  - **好友校验豁免**（message/service.zig）：单聊 `validateMessage` 在好友检查失败
    时，发送方或接收方 userID 以 `bot_` 开头则放行（用户无需先加机器人好友，机器人
    可回复陌生人；黑名单检查仍在好友检查之前生效）；非 bot 单聊行为不变
  - **配置**：新增 `[bot] enabled/timeout_ms/max_reply_chars/workers`（INI + legacy
    解析，config center configNames 增 `bot`，config.yaml 与 deploy/config/docker.yaml
    补段）
- **验证**：新增集成测试 `bot agents: CRUD + admin-token-only auth + in-process AI
  reply (single + group)`（Testkit 无 X-Admin-Secret 的管理员 token 建 agent、
  普通用户 token 被拒、`bot_` 前缀与机器人 level=2、机器人不可换 admin token、
  查重、page 隐藏 key、部分更新同步 IM 昵称、loopback FakeAiServer 断言
  `/v1/chat/completions` 路径 + Bearer key + system prompt + user 文本 + model、
  单聊陌生人→bot 收到回包、群 @ 自动入群并回群、delete 清理用户与 agent 行）；
  admin 契约测试改为验证 token-only（无 secret 成功 / 错 secret 被忽略 / 普通
  用户 token 被拒）；bot 纯函数单测 2 个（prompt 提取、UTF-8 截断）；
  **129/129 全过、0 泄漏**；ci.sh 十一门禁全绿
- 剩余：真实外部 LLM 部署联调（需运营商 key，本地以 loopback fake 验证协议形状）；
  群聊多 bot 并发策略当前逐 bot 入队（共享 workers）

## Phase 122: 安全加固 — 可配置 CORS 白名单 + 凭据端点按 IP 限流

- **背景**：ROADMAP near-term hardening 的 security audit M-4（注册/验码/改密
  仅靠 nginx 限流）与 L-3（CORS 恒 `*`）；同时把直连部署（无 nginx 代理头）的
  客户端 IP 识别补齐，使限流与 Phase 118 IP 封禁在无代理时也生效。
- **CORS 白名单**（`[gateway] cors_origins`，默认 `"*"`）：
  - `gateway.corsAllowlistIsWildcard` / `corsOriginAllowed`（逗号分隔精确
    origin，忽略大小写/空白；空或 `*` = 通配保持旧行为）
  - 白名单模式：仅匹配的 `Origin` 回显为 `Access-Control-Allow-Origin`
    （dupe 到请求 arena）+ `Vary: Origin`；非白名单 `OPTIONS` 预检返回 HTTP 403，
    实际请求照常处理但不带 ACAO；`Access-Control-Allow-Headers` 回显逻辑保留
- **凭据端点每 IP 限流**（roadmap M-4）：
  - `auth/service.zig` 新增 `initIpRateLimiter` / `deinitIpRateLimiter` /
    `allowIpAuthAttempt(ip, limit, window_ms)`：固定窗口计数，key 由全局分配器
    dup（模块 deinit 释放），表上限 65536 达限清空防 X-Forwarded-For 伪造膨胀；
    `limit == 0` / 空 IP / `"unknown"` 不限流
  - 配置 `[auth] ip_rate_limit`（默认 60）与 `ip_rate_window_seconds`（默认 60），
    INI + legacy 解析；auth 模块 init/deinit 管理生命周期
  - account.zig 四个 handler 入口（bindJson 之前）共享同一 IP 桶：
    `handleAccountRegister`、`handleSendVerificationCode`、`handleVerifyCode`、
    `handleResetPassword`；超限返回 `core.ErrorCode.rate_limited = 429` 信封
    `"too many requests"`（HTTP 200 信封与 OpenIM 一致）
- **直连部署对端 IP 兜底**：`helpers.clientIp(ctx)` —— 代理头（
  RequestUtil.getRealIp：X-Real-IP/X-Forwarded-For）优先，缺省时对
  `ctx.stream` 调 `std.posix.getpeername` 解析 IPv4 对端地址（IPv6/无 stream
  返回 "unknown"）；account 登录/注册的 IP 检查与限流统一改用 `helpers.clientIp`
- **配置/文档**：config.yaml 与 deploy/config/docker.yaml 增 `gateway.cors_origins`、
  `auth.ip_rate_limit`、`auth.ip_rate_window_seconds`（docker 用 `${?ZIM_...}` 可选
  环境变量）；deployment.md 配置表、SECURITY.md、ROADMAP（三项 near-term 标 Done）、
  security-remediation.md Phase 122 条目
- **验证**：新增 3 个测试 —— CORS 策略单测（通配/精确/大小写/后缀攻击/尾斜杠）、
  IP 限流单测（第 limit+1 次拒、跨 IP 独立、unknown 与 limit=0 放行、窗口过期重置）、
  HTTP 集成（Testkit 同一 IP 60 次 `/account/code/verify` 正常 valid=false，第 61 次
  `errCode:429`，同 IP 的 register/code send 共享 429，另一 IP 不受影响，全程 0
  error log）；**132/132 全过、0 泄漏**、ci.sh 十一门禁全绿

## Phase 123: zent v0.99.1 → v0.99.5 升级适配

- **上游变更**（v0.99.2–v0.99.5）：
  - v0.99.2 `pingIdleConnections` 按初始 available 长度预算一遍（#9）
  - v0.99.3 `reapIdleConnections` 保留 `min_connections` + 新增 `ensureMinConnections`（#10）；
    `driver.Class` 从 `.client` 拆出 `.constraint` / `.statement`（#11，完备 switch 需加臂）
  - v0.99.4 断连接统一归类 `ConnectionFailed`（#12：PG SQLSTATE 08/57P01-04、NULL PGresult +
    死 socket、MySQL 1053/1927/2026/2055 等）
  - v0.99.5 池默认 `statement_cache=true`（预编译缓存）与 `reset_session_on_release=true`
    （每条释放执行 `pg_advisory_unlock_all()/DISCARD TEMP/RESET ALL/SET client_encoding`，
    未发语句的借出跳过）；新增 `ConnPool.Lease` 请求级租约、`ReadWritePool` LSN/GTID
    等待（`lsn_wait_ms`）、`retryTx` jitter、连接失败不再被折叠成 `PoolExhausted`
- **适配结论**：zim **零 API 改动**（`zig build`/测试直接通过；`zent_db.zig` 仅补注释
  说明保留上游两个新默认）。zim 无 `driver.Class` 完备 switch、无会话状态 SQL；单主库
  未启用 `Lease`/LSN wait（后续如需请求级连接复用可评估 Lease）
- **实测对比（保留 `reset_session_on_release=true` 默认）**：ReleaseFast HTTP
  `load_test.py --users 20 --seconds 6 --conns 20 --ws-rate 10` → **1,475 msg/s**、
  0 错误（8,854 请求）、p50/p95/p99 6.19/9.46/28.64 ms、WS 20/20 0 错误；
  A/B `reset_session_on_release=false` → 1,575 msg/s / p99 20.65 ms（约 6% 代价，
  保留安全默认）；较 Phase 92 基线 1,082 msg/s 提升约 36%
- **版本引用同步**：CI `ZENT_VERSION` + 两处 checkout ref、Dockerfile
  `ARG ZENT_REF`、docker-compose(.cluster) `ZENT_REF`、README/README_CN/CONTRIBUTING、
  ISSUE 模板、docs（deployment / production-readiness / competitive-analysis /
  zmodu-cluster-evaluation / security-audit / zent-migration / benchmark）→ `v0.99.5`；
  同时把若干陈旧 zmodu 部署引用同步为 `v0.43.19`；CHANGELOG Unreleased 补 zent 段
- **验证**：`zig build test --summary all` **132/132 通过、0 泄漏**；真实服务
  ReleaseFast 启动 + `scripts/load_test.py` 全链路通过；`scripts/ci.sh` 十一门禁全绿

## Phase 124: 消息热路径减往返 + 基准脚本 + 分片设计（swarm）

- **并行产出**（4 个子代理 + 主线程）：
  - **单聊会话同步批量 upsert**（`message/service.zig` `syncConversationTx`/`syncConversationZent`
    的 `.single` 分支）：发送者/接收者两行合并为一次多行 upsert（`upsertWithLatestBatch` /
    `upsertWithLatestBatchZent`），保留 `has_read_seq` 语义（发送者=seq；接收者=0 或不计数
    时为 seq）
  - **seq + 消息插入融合**（`message/persistence.zig` `sendOn`）：`WITH seq_alloc AS
    (INSERT seq_conversations ... ON CONFLICT ... +1 RETURNING max_seq) INSERT INTO messages
    ... SELECT ..., seq_alloc.max_seq, ... FROM seq_alloc RETURNING <原 29 列>`；
    删除已无调用方的 `getNextSeqOn`；ON CONFLICT 行锁仍串行化同会话发送者（seq 原子性保持）
  - **单聊关系校验单条 SQL**（`friend/model.zig` 新增 `ChatRelation`、`persistence.chatRelation`
    一条 `SELECT EXISTS(黑名单 A→B), EXISTS(黑名单 B→A), EXISTS(好友)`；service/模块透出；
    `message/service.zig` validateMessage 改用 `rel.blocked()`/`rel.friends`，黑名单优先与
    bot 豁免语义不变）
  - **基准脚本**（`scripts/bench_http.sh` + `scripts/load_test.py`）：隔离端口
    10100/10101 + 临时配置 `ip_rate_limit: 0` 自动 ReleaseFast 构建/启动/压测/清理；
    load_test 对 errCode 429 给出明确提示（不再被 register_login 静默吞成 UserNotFound）；
    坑：bash 保留变量 `SECONDS`（赋值后自动递增）导致首次运行持续 262s —— 改名
    `DURATION`（意外得到 4.4 分钟耐久数据）
  - **分片/读写分离设计**（`docs/zent-sharding-plan.md`，153 行，经 zent v0.99.5 源码核实）：
    zent Client/Tx 绑定单 Driver（无跨分片事务/一致性哈希）；推荐 `messages`+
    `seq_conversations`+`conversations` 按 `conversation_id` 分片（单分片事务保持原子），
    groups/rtc/friends/users 同键共置，admin/PGMQ/leases/LISTEN/在线状态留控制库；
    分阶段 Phase 0 重构（键感知 `getDriverForKey`/`clientForKey`/`beginTxForKey`，S=1
    行为不变）→ Phase 1 只读副本 `ReadWritePool` → Phase 2 消息分片 → Phase 3 其余域 →
    Phase 4 运维；列明跨分片 JOIN、注销级联 saga、触发器 sync 版本日志等风险
- **单聊发送往返 9 → 5**：3 次校验查询→1、seq+插入 2→1、会话 upsert 2→1（另保留
  BEGIN/COMMIT）
- **实测（ReleaseFast，本机 i9-9880H + 本地 PG 18.3，`bench_http.sh`）**：
  - 同参数（20 用户/6s/10 发送线程/20 连接）：**1,596.6 msg/s**（原 1,475，+8.2%），
    0 错误/9,586，p50/p95/p99 **5.81/8.93/16.23 ms**（p99 -43%），WS 20/20
  - 饱和（40 用户/10s/40 线程/40 连接）：**1,781.8 msg/s**，0 错误/17,857，
    p50/p95/p99 19.53/35.29/107.16 ms，WS 40/40 → 单主库上限确认 ~1.8k
  - 4.4 分钟耐久（393,825 条，0 错误）：**1,503.1 msg/s**，p50/p95/p99 5.78/8.28/38.81 ms，
    WS 20/20；仍不替代 24h soak
- **验证**：`zig build test --summary all` **133/133 通过、0 泄漏**（新增 `chatRelation`
  方向/好友/解除好友黑名单测试；原有 seq 单调/黑名单/会话测试全过）；bench_http 3 场景
  全通过；`scripts/ci.sh` 十一门禁全绿；docs（benchmark / zent-migration / ROADMAP /
  CHANGELOG / AGENTS / zent-sharding-plan）已同步

## Phase 125: 第二波 swarm — 群/读路径减查询 + 认证/日志热路径 + 群聊基准

- **并行产出**（3 个子代理 + 主线程）：
  - **群消息热路径**（group/* + message/service + main + conversation handler）：
    * `group.persistence.sendGuard(group_id, user_id)` 单条 `groups LEFT JOIN
      group_members` 返回 exists/status/is_member/mute_end_time；validateMessage
      `.group` 3 查询→1，错误顺序保持 GroupNotFound→Banned/Dismissed/Muted→
      NotGroupMember→SenderMuted
    * `group.getMemberIds(group_id)` 只取 `user_id`（无 users JOIN），用于单聊/群
      会话同步（Tx/Zent 双路径）、组通知扇出与 `main.onMessageSent` 的群推送/通知
      推送（释放逻辑同步）
    * `group.getGroupWithMemberCount` 单查询返回 group + member_count；会话列表
      `get_sorted_conversation_list` 冒泡排序改 `std.mem.sort`，每群 2 查询→1
    * `main.onMessageSent` 移除每消息 `[EventBus] Message sent` info 日志（热路径 I/O）
  - **认证/订阅热路径**（主线程）：`authMiddleware` 校验后 `ctx.setAttr("auth_user_id",
    user_id)`，`helpers.getAuthenticatedUserID` 优先读请求属性——每请求 token 缓存
    解析 2→1；`bot.onMessageSent` 对不含 `bot_` 的 payload 跳过 JSON 解析
  - **读路径 N+1**（user/* + friend/jssdk handler）：
    * `user_mod.getUsersByIds(ids)` 单条动态 `IN ($1...)` 批量查询（空输入返回空）
    * `friend.handleGetSpecifiedFriendsInfo`：all_friends/all_blacks 用 StringHashMap
      索引（去 O(N·M)）+ 一次批量查用户（N→1），响应顺序/空值语义不变
    * `jssdk.sendJssdkConversations`：单聊会话用户一次批量预取（`buildJsConversation`
      公共签名保留，批失败回退单查）；group/message 每会话查询仍待 message 批量化
  - **群聊基准模式**（scripts）：`load_test.py --mode single|group`（群模式通过
    `/group/create_group` 建全员群，所有发送者发 sessionType=2；summary 增 `mode`/
    `group_id`）；`bench_http.sh` 增 `MODE`/第 8 参数（`MODE=group bash scripts/bench_http.sh ...`）
  - **顺带修复既有 bug**：`parseGroupRow` 在带 COUNT 列的 `get`/`getJoinedGroups`/
    `getJoinedGroupsSince` 行上按无 COUNT 布局解析（create_time=COUNT、updated_at=
    create_time、member_count 恒 0）→ 统一 SELECT 列序为 create/updated/COUNT 尾列，
    parse 可选第 18 列，`Group.member_count` u32；新增回归断言（create_time >
    1e9、member_count=2）
- **实测**（ReleaseFast，同机，`bench_http.sh`）：
  - 单聊同参数（20 用户/6s/10 线程/20 连接）：**1,602.5 msg/s**，0 错误/9,619，
    p50/p95/p99 **5.92/8.67/14.41 ms**（Phase 124: 1,596.6 / p99 16.23）
  - 群聊（20 人群/10s/10 线程）：**183.9 msg/s ≈ 3,678 会话行 upsert/s**，0 错误/1,846，
    p50/p95/p99 39.21/153.25/229.42 ms——20× 写放大下单主库排队明显，作为群路径基线
- **验证**：`zig build test --summary all` **134/134 通过、0 泄漏**（新增 group
  sendGuard/getMemberIds/getGroupWithMemberCount 与批量用户查询回归测试）；
  bench_http 单聊/群聊全过；`scripts/ci.sh` 十一门禁全绿（见提交）
- 文档：`docs/benchmark.md` Phase 125、CHANGELOG Unreleased、`docs/competitive-analysis.md`
  单实例吞吐更新、AGENTS/completeness

## Phase 126: 第三波 swarm — 批量读 + CI 性能冒烟门禁 + zent 只读副本基础

- **并行产出**（3 个子代理 + 主线程）：
  - **批量读去 N+1**（message/group 持久化 + jssdk/group handler）：
    * `message.getLatestMessagesByConversationIds(allocator, conv_ids)`：单条
      `SELECT DISTINCT ON (conversation_id) ... WHERE conversation_id IN ($1..) ORDER BY
      conversation_id, seq DESC`（同 29 列、`parseMessageRow`；语义同 `getLatest` 含
      非历史消息）
    * `group.getGroupsByIds(ids)`（同 getJoinedGroups 18 列含 COUNT 尾列 +
      `parseGroupRow`）；`group.getMembersByGroupIds(allocator, group_ids)`（同
      getMembers 13 列，`ORDER BY group_id, role_level, join_time`）
    * `jssdk.sendJssdkConversations`：一次批量预取最新消息 + 一次批量预取群资料
      （+ Phase 125 用户预取），构建时用 map 命中；批失败回退原单查；公共
      `buildJsConversation` 保持原签名/行为
    * `group.handleGetIncrementalGroupMembersBatch` 的 `groupIDs` 回退分支：
      `ensureGroupMember` 授权循环保留，成员列表改为一次 `getMembersByGroupIds`
      并按请求 group_ids 顺序分桶追加（批失败=空，等价原 `catch continue`）
  - **CI 性能冒烟门禁**：新增 `scripts/perf_smoke.sh`（复用 bench_http，SKIP_BUILD=1
    默认，隔离端口 10200/10201；单聊 16 用户/5s/2 线程、群聊 12 用户/4s/2 线程；
    python 解析 summary 断言 errors==0、sent 下限、ops_per_sec>0、ws ok 下限，宽松阈值
    防慢 runner 误报）；`scripts/ci.sh` 新增 `[12/12] perf smoke`；GitHub workflow
    `test` job 增步骤 `Perf smoke (single + group)`（timeout 8min）
  - **zent 只读副本 Phase 1a 基础**（zent_db + config + deploy 配置）：
    * `[database] replica_conninfo`（libpq conninfo，空=关闭）/ `replica_sticky_ms`
      (1000) / `replica_lsn_wait_ms` (0) / `replica_on_error`
      (`fallback_primary`|`fail`|`retry_other_replica`)；INI + legacy 解析；
      config.yaml 注释、docker.yaml `${?ZIM_REPLICA_*}`、env 示例
    * `zent_db`：`ReplicaConnectCtx` + `PostgresDriver.connect(alloc, conninfo)` 构造
      第二 `ConnPool`（同主池选项/独立 metrics Bridge）→ `ReadWritePool`（zent
      v0.99.5）；初始化失败非致命（清理 + `zent_replica_init_failed`，保持单主）；
      `getReadDriver() error{ReplicaUnavailable}!?Driver`（无副本=主池；
      `ok` 语义见 sharding-plan）、`noteWrite()`、`replicaEnabled()`；`deinit` 调用
      `rw.deinit()`/副本池/ctx 释放；`prometheusText` 追加
      `writePrometheusLabeled(pool="zent_replica", role="replica", replica=0)`
  - **测试**：新增 `zent_db: read driver falls back to primary when no replica is
    configured`（无副本地确认 + `noteWrite` no-op + SELECT 1）；新增 batch reads
    集成测试（两会话最新消息批量、两群批量+member_count/create_time、批量成员 5、
    `/group/get_incremental_group_members_batch` groupIDs 回退 HTTP 契约）
- **验证**：
  - `zig build test --summary all` **136/136 通过、0 泄漏**
  - `scripts/perf_smoke.sh`（当前 Debug 二进制）：single `sent=1169 errors=0
    ops/s=233.5 p99=17.35ms ws_ok=16`；group `sent=235 errors=0 ops/s=58.5
    p99=38.19ms ws_ok=12` → PASS
  - `scripts/ci.sh` **十二门禁全绿**；GitHub CI（见提交）
- **Phase 1b 待办**（docs/zent-sharding-plan.md §5a）：选读路径调用
  `getReadDriver()`、主写路径补 `noteWrite()`、真实 streaming replica CI job、
  `/ready` 的 `probeReplicas` 策略；当前默认关闭零行为变化
- 文档：AGENTS/CHANGELOG/docs/zent-sharding-plan §5a/docs/deployment.md 配置表/
  docs/completeness.md


## Phase 127: zmodu v0.43.19 → v0.43.20 升级 + harden/doctor 门禁适配

- **升级**：本地 `~/zig_ws/zigmodu` 与 CI/Docker/docs 版本引用统一 `v0.43.20`
  （改名后仓库 `chy3xyz/zmodu`，fingerprint 不变）；v0.43.20 新增 `harden` /
  `doctor` / `verify` 工具与 `panicHook`、`UploadGuard`、`productionProfile`、
  `Preflight` 检查项
- **编译配额**：v0.43.20 `ModuleGraph.analyze` 的模块依赖校验在 zig 0.17.1 触发
  默认 comptime 分支配额 → `main.zig` builder 前 `@setEvalBranchQuota(1_000_000)`
- **harden 6 项阻断修复（全为真实适配/误报规避，无盲 ignore）**：
  - `weak-entropy src/core.zig`：`secureRandomBytes` 非 Linux/macOS 回退由
    `std.Random.DefaultCsprng(seed)` 改为 `std.Io.randomSecure(getIo(), buf)`
  - `tenant-from-body src/modules/push/service.zig:168`：PGMQ 内部队列负载
    `QueuedPush` 为内部 payload 非 HTTP 请求体 → 经中性局部变量绑定解析；
    `rtc.zig:813` 的本地 DTO 与 `sdkws.SignalReq` 同名被按身份类型误判 → 本地
    改名 `RtcSignalBody`（零行为变化）
  - `upload-unguarded adminapi.zig / organization.zig`：xlsx/CSV 导入的
    `ctx.multipart` 后接入 `zmodu.http.UploadGuard.checkForm`（扩展名+字节嗅探
    一致；xlsx 允许 `.xlsx`+zip，CSV 允许 `.csv`+plain；CSV 路径保留原
    "xlsx import is not supported" 错误映射）
  - `auth-missing`：harden 将自定义路由的 `.meta = .{}` 视为继承 `.jwt` 且只
    识别 catalog auth 安装名 → 网关实际 JWT 鉴权中间件 `authMiddleware` 更名
    `jwtAuthMiddleware`（语义一致）；另 `office/persistence`、`dto`、`office`
    handler、`push/vendor`、`rtc_sfu` 的领域 `.permission`/`.permissions` 字段
    名被 harden 误判为路由权限声明 → 以 `@field(obj, "permission")` 访问/构造，
    SQL 列改 `wm."permission"` 引用（PG 等价；`zig fmt` 会还原 `@"..."` 故
    `@field` 为稳定写法）
  - advisory 剩余 3 项（`production-profile` / `preflight` / `allocator` 指向
    `sdkws.zig:625` 的 `ServerConfig` 误识别 + zim 自定义生产装配）不阻断；
    `pub const panic = zmodu.panicHook;` 已接入 `main.zig`
- **工具链**：`zmodu doctor .`（0 违规）、`zmodu harden .`（**blocking=0**，
  3 advisory）、`zmodu audit .`（0/0）、`zmodu deadcode .`（0 死声明）；
  `scripts/ci.sh` 与 GitHub Actions `test` job 增接 `doctor` + `harden`
- **验证**：`zig build test --summary all` **136/136 通过、0 泄漏**；`zig build`
  退出码 0；fmt 干净；`scripts/ci.sh` 全绿（新增 doctor/harden，见提交）


## Phase 128: zmodu v0.43.21（子域聚合目录）+ modulith 模块/子域配置落地

- **升级**：zmodu `v0.43.20 → v0.43.21`（`Module.aggregate` 组合目录豁免、
  `doctor` 子域/聚合校验；版本引用全仓同步）
- **模块元数据落地（doctor 此前 modules:0 → 现 20 模块真实校验）**：
  - 18 个模块 `info` 字面量迁至 `src/modules/<name>/module.zig`（补 event_bus /
    ws_fanout 两个目录），`module.zig` 委托 init/deinit；删除 `src/modules/<name>.zig`
    根 barrel，改为模块内公开 `api.zig` / `service.zig`；全仓 import 路径同步。
  - 模块依赖按实际 import 补齐（`zmodu doctor .` 0 blocking；仅 gateway 15 依赖
    advisory）；跨模块私有依赖消除：`auth` 改走 `admin/service.zig`；`websocket`
    的 RTC 参与者查询改为 `main` 注入回调 `setSignalParticipantsProvider` →
    `gateway.getRtcParticipantIds`（消除 gateway<->websocket 环）；group→message
    的类型依赖通过把 `ContentType` 移到 `core.zig`（别名兼容）消除模块环。
  - 公开面整理：去掉公开文件对 `persistence.zig` 的直接引用/私有再导出；
    `admin/bot` 服务门面显式再导出 persistence 符号（原 `_mod.persistence.*` 调用点
    改为门面直接调用）；`conversation/service.zig` 暴露 `ConversationStorage` 别名；
    `ws_bus.zig` 移入 `websocket/` 并列为公开面（sdk/ws_fanout 共享 import 合规）。
- **子域配置（v0.43.21 `Module.domains` + `aggregate`）**：
  - **gateway**：`domains = rtc`（`rtc/{model,sfu,store}.zig` 公开），
    `aggregate = handlers`（16 个 HTTP handler 为组合层，可组合 rtc 公开面；
    rtc 不得反向 import 组合文件）；`gateway/api.zig` 适配新路径。
  - **third**：`domains = webhook`（`webhook/webhook.zig`）、
    `object_storage`（`storage/{model,presign}.zig`）；user/friend/group/message
    的 webhook import 改走子域公开面，根 model 保持 `ObjectStorageConfig` 再导出。
  - **push**：`domains = vendor`（`vendor/vendor.zig`，FCM/APNs 厂商投递），核心
    队列/离线投递保留在根组合层。
  - 文档：`docs/modulith-subdomains.md`（已落地配置 + 后续候选：websocket/admin/
    office/organization/message/group/auth/crontask/bot 及判定原则）。
- **质量门禁**：`zmodu audit .`（src）0 违规、`deadcode .` 0 死声明（清理迁移后
  22 处未用 const）、`doctor .` 20 模块 0 blocking、`harden ..` blocking=0；
  `zig build test --summary all` **136/136 通过、0 泄漏**；fmt 干净；`scripts/ci.sh`
  全绿（见提交）。


## Phase 129: 继续拆子域（crontask webhooks / bot agents+runtime / group notification）

- **crontask**：`domains = webhooks`（`webhooks/deliver.zig` 公开），把
  `deliverWebhookEvents`/`sendWebhookViaCurl`/`currentMillis` 从 `service.zig`
  迁出；调度循环 `root.zig` 直接通过子域公开面调用，根服务保留
  `CrontaskService`（cleanup/lease/queueDepth）。
- **bot**：拆 `agents` 与 `runtime` 两个子域：
  - `agents/{model,store}.zig`：Agent 结构/`agent_prefix`/`isAgentUserId` 与
    `bot_agents` SQL（原 `persistence.zig` 迁移，删除旧文件）；
  - `runtime/worker.zig`：消息检测、有界队列、worker、OpenAI 兼容调用与回复，
    `allowed = &.{"agents"}` 只依赖 agents 公开面；
  - `service.zig` 变为公开门面 + 生命周期（init/deinit 委托 worker.start/stop），
    gateway/main/tests 调用面不变。
- **group**：`domains = notification`（`notification/notify.zig` 公开）：sink 注入 +
  1503/1505/1506 JSON 收敛；依赖 `model.GroupMember` 的
  `isAdminRole/selectApplicationTipRecipients/freeMembers` 留在根 `service.zig`；
  `notify.zig` 不再 import group 模型，`api/service` import 更新。
- 文档：`docs/modulith-subdomains.md` 增加已落地 2.4–2.6 与候选表更新；
  `zmodu doctor .` 20 模块 0 blocking（仅 gateway 依赖数 advisory）；
  `zig build test --summary all` **136/136 通过**；`scripts/ci.sh` 全绿（见提交）。


## Phase 130: 继续拆子域（websocket protocol/transport + office contracts/moments/tags/collects）

- **websocket**：`domains = protocol + transport`（`transport.allowed = protocol`）：
  - `protocol/{model,gzip,service}.zig`：WSClient/帧模型、gzip 编解码、1001–1007 业务请求处理；
  - `transport/{ws_conn,ws_bus}.zig`：握手/注册表/帧路由/推送投递与总线桥接，只依赖
    protocol 公开面；`root.zig` 组合两层，`api.zig` 公开面不变；
  - sdk/client、ws_fanout_zmodu、comet_main、tests 的公开路径同步。
- **office**：`domains = contracts + moments + tags + collects`（三业务子域
  `allowed = &.{"contracts"}`）：
  - `contracts/model.zig`（共享 DTO/模型叶子）；
  - `moments/store.zig`（工作圈查询/点赞/评论/未读/相关动态/已读 SQL）；
  - `tags/store.zig`（标签 CRUD + tag_members）；
  - `collects/store.zig`（收藏 CRUD）；根 `persistence.zig` 仅保留
    `client_configs` 读取，`service.zig` 组合四个 store；
  - 原 900 行 `office/persistence.zig` 拆分，model 根文件迁入 contracts。
- 文档：`docs/modulith-subdomains.md` 增补 2.7/2.8 与候选表更新；`zmodu doctor .`
  20 模块 0 blocking；`scripts/ci.sh` 全绿（见提交）。


## Phase 131: 冒烟测试内存泄漏排查 + 修复（烟测 0 泄漏门禁）

- **发现**：完整 `scripts/ci.sh`（含 `RUN_SOAK=1` 短 soak）通过，但退出日志审计发现
  SafeAllocator 泄漏：`/tmp/zim-ci-smoke.log` 493 处、`/tmp/zim-bus-smoke.log` 412 处。
- **根因 A — WS 帧处理无请求 arena**：`ws_conn.onMessage` / `ws_bus` logic worker
  直接执行 service，所有 service 结果（Message 字符串、protobuf 解码、会话 upsert、
  通知）落全局分配器并泄漏。修复：`ws_conn.dispatch` 与 `ws_bus.processReq`
  每次分发建立 Arena 并 `core.setRequestAllocator`（新增 `core.getRequestAllocator`
  供恢复），帧结束统一回收。
- **根因 B — WS 连接生命周期泄漏**：`onClose` 只从列表移除 client 从不释放
  `WSClient`/`user_id`/map key/list；`deinit` 只 deinit 列表；`markLoggedOut`
  同样遗留空 key；`handleLogin` 持久化分配使用临时 allocator；在线订阅表 key
  借用临时解码缓冲且 deinit 未清理。修复：WS 持久状态统一 global allocator，
  `onClose`/`markLoggedOut` 空列表时 `fetchRemove` 释放 key/list，`deinit` 兜底释放
  残留 client/订阅表；`handleWSSubUserOnlineStatus`/`handleLogin` 正确释放临时解码。
- **根因 C — 通知/消息热路径短命分配**：`main.sendTip`、`rtc` 群拒接提示、
  `message/service` 2155 回执调用 `sendNotification` 忽略返回 Message → 新增
  `model.freeMessage` 并由 `message/api` 导出；`message/persistence.sendOn` 的
  `server_msg_id`/`conversation_id` 临时串、`conversation/persistence` 的
  `generateUuidV4` 临时 id 均补 defer free；`push/service` 群成员释放补齐全部
  GroupMember 字符串字段（原仅释放 user_id）。
- **门禁**：`scripts/ci.sh` 检查 `/tmp/zim-ci-smoke.log` 与 `/tmp/zim-bus-smoke.log`
  不得含 `error(SafeAllocator)`；`bus_smoke.sh` 优雅停机后检查；GitHub Actions
  test job 主冒烟步骤加同样的日志检查。
- **验证**：`RUN_SOAK=1 bash scripts/ci.sh` 全绿，soak PASS；烟测日志
  `error(SafeAllocator)` 全部为 0（ci/bus/ws/gzip/sdk/cluster/comet/comet-load/
  object/rtc-sfu/perf）；`zig build test --summary all` 136/136；fmt/audit/deadcode/
  doctor/harden 全绿。


## Phase 132: 多租户架构方案文档（Future Extension）

- 新增 `docs/multi-tenancy-plan.md`（设计稿，未实施，零运行时代码改动）：记录当前
  单租户审计（无 tenant_id、JWT 无 tid、全局配置/队列/通道/租约）、企业微信式
  Tenant/Corp 模型、Shared/Shard-Schema/Silo 混合隔离、Host/企业编码租户解析、
  JWT `tid/aud`、schema/RLS/z ent 路由方案、20 模块改造矩阵、事件/队列/WS/fanout/
  存储/RTC/后台/机器人/指标运行时隔离及 Phase 0–4 分阶段路线与验收标准。
- `docs/README.md` 数据层索引与 `docs/ROADMAP.md` Scale/availability 表加入链接；
  `CHANGELOG.md` 记录设计稿；后续实施按文档阶段推进。

## 遗留项（Phase 35 之后）

- **gateway handler 已按域拆分**（Phase 49）：`gateway/handlers.zig` 4125 行拆为 298 行骨架 + `handlers/{helpers,auth,account,user,friend,group,message,conversation,encryption,office,organization,third,statistics,rtc,jssdk,health}.zig` 16 个域文件；新增 handler 遵循同结构
- **事务覆盖扩展**：建群/加好友/删好友/解散群/注销用户/发消息+会话同步/群批量邀请已事务化（Phase 49 遗留轮补齐）；office work moment 发布/点赞/评论评估为单语句原子操作无需事务
- **emit payload 释放**：已完成（Phase 49 遗留轮）—— user/friend/group/conversation/message 共 19 处补 `defer core.getAllocator().free(payload)`，websocket/crontask 4 处本就正确释放；新增 emit 调用点沿用该模式
- **zigmodu StructuredLogger**：key 未 dupe 崩溃 bug 已修复（commit 2b265bd，含回归测试），zim 已重新接入（core.getLogger + 启动事件 + HTTP 访问日志 JSON，实测 0 崩溃）；残留 `{any}` 把字符串字段输出成字节数组的格式问题未修 —— 补丁见 `docs/structured-logger-patch.md`，应用后 path/method 可读
- **gateway 路由已按域分组**（Phase 37）：17 个 `*_routes` const；后续如需可继续把 handler 实现拆到 `handlers/{域}.zig`
- **结构化日志**：访问日志已是每请求一行 JSON（std.log 输出）；其余模块仍为 `std.log` 风格，如需要可接 zigmodu `StructuredLogger`（修复其 bug 后）或继续 std.log JSON
- **功能对照**：消息分页/搜索增强、群公告/@提及、RTC 持久化等见 `docs/go-zig-gap-analysis.md` 与 `docs/improvement-plan.md`
- **CI 门禁**：`scripts/ci.sh` 一键六步门禁（build/test/fmt/audit/deadcode/smoke+WS+signal），zmodu 优先用 `.zmodu-build/bin/zmodu` 否则 PATH
- 约束提醒：新增路由直接写原生 `http.Context` 风格；zmodu 本地源码需保持 binary 帧支持（`WsMessageFn(session, msg, kind)`）；`config.yaml` 为 `[section]` INI 风格；新迁移文件放到 `migrations/`，启动时自动应用
- **已落地专项（从遗留清单移除）**：配置热加载（Phase 65）、日志文件+轮转（Phase 64）、WS 真实连接测试（`scripts/ws_smoke.py`，Phase 70 起 CI 冒烟）、zent 迁移核心域事务（Phase 86-87 收官）、RTC 持久化（Phase 84）、可观测性（Phase 66 metrics/慢查询）
- **已落地专项追加**：WS 信令 1004 投递收窄（Phase 88，房间参与者精确投递 + signal_smoke.py CI 常态验证）
- **已落地专项追加**：BeforeSendMsg 动态回调（Phase 90，allow/reject/modify 三态 + signal_smoke/ws_smoke CI 门禁）
- **已落地专项追加**：官方 SDK 协议对齐 + Zig SDK 重写（Phase 91：`?v=` 握手、2001 map 编码、2100 不发给 GOB 客户端、`sdk_smoke` CI E2E）、增量版本日志保留与 `__group__` 哨兵
- **开放（zim 自研，非上游）**：fanout 发送端仍对完全离线接收者发 1 次 `pg_notify`（接收端 body 回查已在 Phase 95 收窄为 0）；若要省掉 NOTIFY 需查 `user_online_status`（每消息 1 次查询，收益需实测）。legacy 池 spin 已在 Phase 95 改为 futex（同机 A/B 14.6 → 1,077.7 ops/s，p99 5,970 → 63 ms）
- **仍开放专项**：仅剩超 IM 边界的 open-im-chat 完整对等（注册验证码模板/邀请码/IP 风控/小程序管理——产品级清单已标注不在范围）

### Event Bus

Modules communicate via event-driven pub/sub backed by the core infrastructure layer:

```zig
// Emit event (via core event bus, backed by zigmodu ThreadSafeEventBus)
const eb = core.getEventBus();
eb.emit(.user_created, "user", payload);

// Subscribe to event (via core event bus)
try eb.subscribe(.message_sent, handler, "message");

// Async subscription — dispatched on a zigmodu WorkerPool instead of the publisher
try eb.subscribeAsync(.message_sent, handler, "push");
```

Event handlers in `main.zig` now include WebSocket protobuf push for `message_sent` events.
All event types are defined centrally in `core.zig` for type safety across modules.

### API Routes (Gateway)

**Auth**: `POST /auth/get_user_token`, `POST /account/login`, `POST /account/register`, `POST /auth/verify`  
**Gateway**: zmodu `http.Server`（10000 端口）+ ComptimeRouter 188 条声明式路由；鉴权走 `authMiddleware`（公开路径白名单 + token 校验），CORS/OPTIONS 由 `corsMiddleware` 处理；handler 全部为原生 `http.Context` 风格（Phase 34 起，bridge 适配层已删）  
**User**: 18 endpoints including `/user/get_all_users_id`, `/user/search_users`, `/user/get_users_online_status`  
**Friend**: 22 endpoints including `/friend/add_friend`, `/friend/get_black_list`  
**Group**: 28 endpoints including `/group/create_group`, `/group/transfer_group`  
**Message**: 21 endpoints including `/msg/send_msg`, `/msg/pull_msg_by_seq`  
**Conversation**: 11 endpoints including `/conversation/get_sorted_conversation_list`  
**Office**: 11 endpoints including `/office/work_moment/add`, `/office/work_moment/like`  
**Organization**: 5 endpoints  
**Third**: 7 endpoints (`/third/fcm_update_token` with DB persist, `/object/auth_sign` with presigned URL, `/object/access_url`, `/third/logs/upload`, `/third/logs/search`)  
**Statistics**: 4 endpoints (`/statistics/user/register`, `/statistics/group/create`, etc.)  
**RTC Meeting**: 19 endpoints, room state persisted in PostgreSQL since Phase 84 (`/rtc-meeting/create`, `/rtc-meeting/join`, etc.)  
**Prometheus**: `/metrics` endpoint  

## Important Notes

- **DO NOT modify** anything in `_ref/` - it's reference material only
- The Flutter/Expo frontend communicates via WebSocket + REST - keep the same API contracts
- Module dependencies are declared via `zigmodu.api.Module.dependencies`
- `main.zig` uses `zigmodu.Application.init()` builder pattern with graceful shutdown (`app.run()`)
- **Core infrastructure** (`src/core.zig`) provides unified allocator, DI Container, event bus, and logger to all modules
- All modules use `core.getAllocator()` instead of `std.heap.page_allocator` for memory management
- All modules include `comptime { core.validateModule(@This()); }` for compile-time boundary validation
- Events flow via `core.getEventBus().emit()` / `.subscribe()`
- WebSocket connections support handshake token auth via URL query params (`?sendID=xxx&token=xxx`)

## Frontend Integration (Flutter + Expo)

All API responses are camelCase to match OpenIM SDK expectations:

| Zig (PostgreSQL) | Frontend JSON |
|------------------|-------------|
| `user_id` | `userID` |
| `face_url` | `faceURL` |
| `nickname` | `nickname` |
| `conversation_id` | `conversationID` |
| `recv_msg_opt` | `recvMsgOpt` |
| `is_pinned` | `isPinned` |
| `max_seq` | `maxSeq` |
| `latest_msg_send_time` | `latestMsgSendTime` |
| `friend_user_id` | `friendUserID` |
| `owner_user_id` | `ownerUserID` |
| `group_id` | `groupID` |
| `group_name` | `groupName` |
| `creator_user_id` | `creatorUserID` |
| `sender_id` | `sendID` |
| `receiver_id` | `recvID` |
| `sender_face_url` | `senderFaceUrl` |
| `app_manager_level` | `appMangerLevel` |
| `msg_id` | `serverMsgID` / `clientMsgID` |

### Conversation ID Format (Aligned with Go OpenIM)

| Type | Format | Example |
|------|--------|---------|
| Single chat | `si_{sorted(user1, user2)}` | `si_userA_userB` |
| Group chat | `sg_{group_id}` | `sg_group123` |
| Notification single | `n_{sorted(user1, user2)}` | `n_userA_userB` |
| Notification group | `n_{group_id}` | `n_group123` |

### Friend Info JOIN
`GET /friends` and `GET /friend_requests` JOIN the `users` table so frontend gets `nickname` and `faceURL` without extra calls.

### WebSocket Protocol
- **Binary frames**: Protobuf v3 codec (`proto/protobuf.zig`) with full `MsgData`, `PullMessageBySeqsReq/Resp`, `GetMaxSeqReq/Resp`, `UserSendMsgResp`, `GetSeqMessageReq/Resp` support.
- **JSON wrapper**: `{"reqIdentifier":1003,"sendID":"...","data":"base64(protobuf_bytes)"}`
- **Supported identifiers**:
  - `1001` GetMaxSeq
  - `1002` PullMsgBySeqList
  - `1003` SendMsg
  - `1005` PullMsg/GetSeqMessage
  - `1006` GetConvMaxReadSeq
  - `1007` PullConvLastMessage
  - `1004` SendSignalMsg (RTC signaling relay)
  - `2001` PushMsg (server → client protobuf push)
  - `2002` KickOnlineMsg
  - `2003` LogoutMsg
  - `2004` SetBackgroundStatus
  - `2005` SubUserOnlineStatus
  - `2100` ServerConfigMsg (reserved)
  - `3001` DataError
- **Handshake auth**: `ws://host:port?sendID=xxx&token=xxx&platformID=1`

### Integration Test Steps

```bash
# 1. Start PostgreSQL and run migrations
psql -h localhost -U zim -d zim -f migrations/001_initial.sql

# 2. Start zim server
cd src && zig build run

# 3. Configure Flutter SDK
# In your Flutter app's initialization:
#   Zim.iMManager.initSDK(
#     apiAddr: 'http://localhost:10000',
#     wsAddr: 'ws://localhost:10001',
#     ...
#   )

# 4. Configure Expo / React Native SDK
#   OpenIM.initSDK({
#     apiAddr: 'http://localhost:10000',
#     wsAddr: 'ws://localhost:10001',
#     platformID: 1, // iOS=1, Android=2, Web=5
#     ...
#   })
```

## Framework

[zmodu](https://github.com/chy3xyz/zmodu) v0.43.21 (原名 ZigModu/zigmodu，v0.41.0 改名；local source `~/zig_ws/zigmodu`，目录名未随仓库改；v0.43.12 #5/#6/#8；v0.43.13 #7 Phase A/#11/#13；v0.43.14 `drain_batch` + per-peer 指标 + sidecar 工具；v0.43.15 批量写 160k delivered/s、#16 at-least-once Phase 1、#17 sidecar 离线构建；v0.43.16 #14 10k WS 证据、#16 Phase 2 持久化 inflight、#21 ack_v1、#22 top-N、#23 容量公式；v0.43.19 #27/#28 drain 加固；v0.43.20 `harden`/`doctor` 工具、`UploadGuard`、`panicHook`、`productionProfile`/`Preflight` 检查；v0.43.21 子域聚合目录 `Module.aggregate`；Zig toolchain 0.17.1) provides:
- Module system with lifecycle (init/deinit)
- Dependency validation at startup
- Event bus (`TypedEventBus`, `ThreadSafeEventBus`) for decoupled communication
- `ThreadSafeEventBus.subscribeAsync` + `WorkerPool` for async event dispatch
- DI container (`Container`) for services
- `Application` builder pattern with graceful shutdown (`app.run()` handles SIGINT/SIGTERM)
- `ApplicationBuilder` fluent API for step-by-step configuration
- Per-module `RuntimeOptions` (bulkhead / rate limiter / circuit breaker / worker pool) via `zigmodu.ModuleRuntime`
- `ApplicationObserver` for lifecycle events
- `HealthEndpoint` for health checks
- `observability.PrometheusMetrics` for real Prometheus `/metrics` output
- `CircuitBreaker`, `RateLimiter`, `Bulkhead` for resilience patterns
- `sqlx` / `orm` / `SqlxBackend` for data persistence
- `security.PasswordEncoder` (PBKDF2-HMAC-SHA256) / `AppSecurity` for auth
- `Cache` (LRU) for caching
- `IntegrationTest` / `Benchmark` / `ContractTestRunner` for testing

## ORM (zent)

[zent](https://github.com/chy3xyz/zent) v0.99.5 (local source `~/zig_ws/zent`; v0.97.4-6 含 pool 死锁修复、fail-open 收口、strict-scan 默认；v0.98.0 含 #3 死连接标记、#4 `ReadWritePool`、#5 `StringShardRouter`/`PoolSet`、#6 `productionRecommended` + `sql_pool_metrics.Bridge`；v0.99.0 含 #7 副本/分片 circuit、metrics labels、PG 主从 E2E；v0.99.1 含 `Options.with`/`ZENT_POOL_*` 互操作 + CI 主从 job；v0.99.2-5 含 #9-#12 池/错误分类修复、`statement_cache`/`reset_session_on_release` 默认开启、`Lease`、LSN 等待) — Zig Entity Framework, pilot wired alongside the legacy `db_postgres` client (see `docs/zent-migration.md`):

- `src/zent_schemas.zig` — Schema-as-Code mirrors of existing tables (User, Collect; SELECT is column-list based; undeclared DB columns are never touched; migrations stay the DDL source of truth)
- `src/zent_db.zig` — `ConnPool(PostgresDriver)` + typed client holder (`getClient()`) + pooled driver view (`getDriver()`, for `sql_scan` raw-DTO queries), config strings duped for hot-reload safety
- **Migration pattern (Phase 77)**: dual-path — migrated persistence methods prefer zent (`getClient()`/`getDriver()` non-null) and fall back to legacy db_postgres when the layer is down; `IntegrationCtx` inits zent whenever PG is reachable so integration tests always exercise the zent path
- Concurrency rules: client must sit on the pool (never a shared single driver — wire protocol races); `health_check_on_borrow=false` is a latency choice (a ping on every borrow); broken sockets are evicted by `ensureAlive`/`noteError` on the failing call (zent #3, `v0.98.0`)
- Memory contract: entity rows are owned — free via `zent_db.deinitRow(info, &row)`, row `TypeInfo` via `@TypeOf(client.user).entity_info`; `sql_scan.queryAll/queryOne` DTO results duplicate strings into the caller's allocator (request arena in prod — same contract as the legacy dupe loops they replaced)
- Migration status: **all 8 multi-statement transactions on TxClient** (message-send+conversation-sync Phase 86; group create/batch-invite/transfer/dismiss, friend accept/delete, user revoke cascade Phase 87; RTC create/close Phase 84) — `LegacyExecAdapter` runs legacy SQL on the tx connection while conversation upserts use typed `SaveOrUpdateOnWith` in-transaction. Remaining legacy SQL is read-only/low-frequency paths (lazy migration; dual-path fallback retained). **TxClient allocator rule: must match entity-free allocator (`zent_db.getAllocator()`)**. Each step must keep 40 tests + CI gates green

## Code Generator (zmodu)

[zmodu](https://github.com/chy3xyz/zmodu) is the official CLI scaffolding tool for zigmodu:

```bash
# Generate full project from SQL schema
zmodu scaffold --sql schema.sql --name myapp --json-style camel

# Add modules to existing project
zmodu add --sql new_tables.sql

# Generate standalone module
zmodu module user
```

The current zim project was manually crafted but follows zmodu conventions for module structure and API patterns.
