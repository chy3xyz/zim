# 安全与数据完整性修复记录

## 目标

修复评估中发现的可公网利用问题、灾难性数据删除风险、WebSocket 内存所有权错误、PostgreSQL 连接池竞争和配置热加载生命周期问题。

## 已修复

### 后端语言约束

- 当前后端源码中 `.go` / `go.mod` / `go.sum` 数量为 0，运行入口全部是 Zig + zmodu。
- `scripts/ci.sh` 与 GitHub Actions 新增 Zig-only 预检：后端树一旦出现 Go 文件立即失败，防止重新引入 Go 构建/运行依赖。

### 认证与授权

- 修改密码不再写回 MD5；登录继续兼容历史 32 位 MD5，但每次改密都会升级为 PBKDF2-HMAC-SHA256。
- `/account/code/send` 默认不在 HTTP 响应中返回验证码，也不再把验证码明文写入日志。
- 新增 `[auth] code_delivery_url/code_delivery_secret/code_delivery_timeout_ms`：验证码通过外部短信/邮件网关投递，非 2xx 视为失败并删除本次验证码。
- 仅 `[auth] expose_verification_code=true` 的开发环境可回传验证码。
- 手机号/邮箱注册必须携带有效验证码，校验成功后一次性消费。
- `/user/user_register` 不再是公开接口；要求有效 token 且调用者是 app manager。
- 新增 `ensureAppManager`，管理类业务 API 不再只凭“任意有效 token”即可调用。
- `/auth/get_user_token` 不再公开，且只能为当前 token 所属用户签发 token。
- `/account/password/reset` 不再公开；改为要求登录 token、当前密码和新密码，仅允许本人操作。
- 新增 `getAuthenticatedUserID` / `ensureRequestUser`，消息发送、撤回、编辑、删除、清空、已读、会话设置、好友修改、用户命令、资料更新和注销等敏感 handler 不再信任请求体中的用户 ID。
- 群组邀请、踢人、禁言、群资料修改要求 owner/admin；解散和转让要求 owner。
- 鉴权辅助函数在拒绝请求时显式返回错误，避免写出错误响应后继续执行业务逻辑。

### 消息数据保护

- 撤回 SQL 增加 `sender_id` 约束。
- 删除 SQL 增加 `sender_id` 约束，并按实际影响行数返回。
- `/msg/delete_msg_physical` 只删除请求指定的 `client_msg_id`，不再清空整个会话。
- `/msg/user_clear_all_msg` 只清理该用户相关的直聊消息，不再执行 `DELETE FROM messages`。
- 消息事件和会话 `latest_msg` 改用 JSON 序列化，正确转义引号、反斜杠、换行等字符。
- 保留客户端 `clientMsgID`，支持重试幂等契约。
- `isPersistent=false`：只生成瞬时消息用于在线推送，不写 messages、不推进会话 seq。
- `isHistory=false`：消息持久化且可按 seq 拉取，但不出现在历史消息列表。
- `isUnreadCount=false`：接收方会话的 `has_read_seq` 同步推进到该消息 seq，不增加未读数。
- 发送者自身会话的已读 seq 始终推进到最新发送 seq，避免自己发的消息形成未读。
- 修正群禁言结束时间秒/毫秒比较不一致。

### WebSocket

- GOB 解码字符串借用输入帧，只释放真正分配的 `data`，避免非法 free。
- 未认证连接只能处理 Login；登出后继续拒绝业务消息。
- WS 1003 发送消息校验 `sendID` 与连接用户一致，并传递客户端消息 ID。
- 在线状态按连接计数：关闭/登出单个终端时，只有该用户最后一个连接消失才写离线并广播；多设备在线不会误判离线。
- 1001 响应改为上游 `map<string,int64> maxSeqs=1 / minSeqs=2`，按会话返回最大/最小 seq。
- 1002 响应改为上游 `map<string,PullMsgs> msgs=1 / notificationMsgs=2`，消息按 conversationID 分组，不再扁平化或返回空 payload。
- 1007 响应按上游 `map<string, MsgData> msgs = 1` 编码：每个会话一个 map entry，一次返回请求中的全部会话；预览从 messages 表读取该会话最后一条完整消息（包括 isHistory=false 的消息），不再从会话 latest_msg 信封拼装。
- `MsgData` 补齐 options(map<string,bool>, 字段 19)、@列表、attachedInfo、ex 的编码/解码；1002/1007 返回的 MsgData 现在包含完整字段。
- WS JSON 封装的 base64 从 URL-safe 改为标准字母表，对齐 Go `encoding/json` 对 `[]byte` 的编码；信令探针同步更新。
- 支持 OpenIM `?compression=gzip`：入站 binary frame 先 gzip 解压，出站业务消息 gzip 压缩后以 binary frame 发送；纯 Zig `std.compress.flate` 实现。
- `SyncMsg` 已核实不是 OpenIM 上游协议，而是 zim SDK 的 legacy JSON 心跳；保留固定 ack。真实同步继续走 1001/1002/1005/1007。

### 增量同步协议

- 增量请求接受上游 `version` / `versionID`，保留 `sinceTimestamp` 兼容旧客户端。
- 新增 `sync_heads` + `sync_changes` 版本日志表和 PostgreSQL 触发器；好友、黑名单、群成员、已加入群、会话的 insert/update/delete 与版本号在同一事务写入。
- 响应补齐 `version/versionID/full/delete/insert/update`、好友/群 `sortVersion`；超过 200 条变更自动回退 `full=true`。
- `full=true` 时 change 列表为空，客户端走全量接口；旧 `friendsInfo/blacksInfo/members/groups/conversations` 字段继续保留。
- 全量 ID 接口补齐 `version/versionID/equal`，好友由 `friendUserIDs` 修正为上游 `userIDs`（旧字段保留）。
- 在线/离线状态广播前接入 `before_online_push` / `before_offline_push` Webhook。
- 全量 ID 接口返回 `version/versionID/equal`；好友 key 修正为 `userIDs`（保留 `friendUserIDs` 兼容字段）。

### PostgreSQL

- 连接槽 `conn_busy` 由独立互斥保护，消除多线程 acquire/release 数据竞争。
- `BEGIN` 检查结果并清理 PGresult。
- `COMMIT` 失败时先 `ROLLBACK`，再释放连接，避免中止事务污染连接池。

### 配置生命周期

- `AuthService` 持有独立的 JWT secret 副本。
- `ThirdService` 持有独立的对象存储配置字符串副本，并在 deinit 时释放。
- 配置热加载不再释放仍被长期服务引用的字符串。
- 默认 JWT secret 检测补上仓库实际默认值，`jwt.require_strong_secret` 接入 YAML 解析。

### 管理员安全

- `/auth/get_admin_token` 拒绝弱/默认 JWT secret。
- 管理 token 只能签发给 `app_manager_level > 0` 的账号。
- 管理接口除 token 和 `X-Admin-Secret` 外，还校验 token 用户确实是 app manager。
- `X-Admin-Secret`、`/auth/get_admin_token` 与内置 `admin` 账号口令统一使用 `[admin] secret`（空则回退 `[jwt] secret`，启动告警）；比较统一走 `core.secretEquals`（常量时间）。
- **Phase 121 更新**：双轨合一——管理端点仅认 admin token（owner 需为 admin 角色：`admin_accounts` 行或 `users.app_manager_level == 1`；robot 账号 level 2 被排除），`X-Admin-Secret` 头保留兼容但忽略；`[admin] secret` 退为注册引导凭据（`/admin/login` 与 `/auth/get_admin_token`）。`/auth/get_admin_token` 仅对 `app_manager_level == 1` 签发。
- 弱/默认 secret 下禁止播种内置 `admin` 账号，避免公开默认凭证。
- 管理员播种从模块 init 移到 zent 初始化之后，修复此前每次启动都因 zent 未就绪而静默失败的问题。

### 读接口与群成员可见性

- 好友列表、黑名单、申请列表、增量好友/黑名单、指定好友信息只能查询 token 本人。
- 会话列表、单会话、增量会话、置顶/免打扰会话和 JSSDK 会话聚合只能查询 token 本人。
- 群成员列表、成员 ID、成员详情、增量成员同步要求调用者是群成员。
- 群申请列表要求 owner/admin。
- 群公开信息中 `look_member_info` 策略继续保留，但非成员在任何策略下都不能拉取成员列表。

### Webhook 回调矩阵

- After 回调改为订阅完整 EventBus 事件矩阵，统一映射为 `after_*` / `friend_application` 回调，不再只上报 `message_sent`。
- 新增 `[webhook] before_url` 与 `before_timeout_ms` 通用 Before 回调。
- 已接入用户注册/资料更新、好友申请/接受/拒绝/删除、黑名单、建群/邀请/入群/退群/转让/解散/群资料/成员资料、消息修改/撤回/删除。
- Before 回调网络失败按可用性优先放行；`errCode != 0` 拒绝操作。
- After 事件 payload 先校验 JSON，非 JSON 事件会序列化为 JSON 字符串，保证 webhook 请求体合法。

### Webhook、离线推送与 RTC

- Webhook 请求体改为合法 JSON，并移除 4 KiB 固定缓冲限制。
- curl 投递增加 5 秒超时和 2 次重试。
- 新增离线推送消费者线程：每 500ms 处理队列（有 URL 时）。
- `[push] offline_url/offline_secret/timeout_ms` 可配置外部推送网关；只有网关返回 2xx 才删除 PGMQ 消息，失败/未配置时保留队列。
- 推送成功/失败指标改为在实际投递时统计，而不是仅入队时统计。
- PGMQ 查询结果现在逐 cell 释放，后台 worker 长期运行不再泄漏。
- RTC 启动时归档上一次进程遗留的 active 房间，避免重启后加入僵尸会议。

### 迁移与事件生命周期

- 测试种子从自动迁移目录移出：`migrations/002_test_data.sql` → `scripts/test_data.sql`。生产启动不会再写入 `admin/test_user_1..6`、示例群和示例消息；需要演示数据时手动执行：
  `psql -h localhost -U n0x -d zim -f scripts/test_data.sql`
- Event 增加 `payload_owned` 所有权标记：emit 成功复制时由最后一个消费者释放；无异步订阅时由 emit 在同步分发完成后释放；OOM 回退的借用 payload 永不释放。

## 回归测试

新增覆盖：

- 公开 token / 重置密码入口关闭；
- 跨用户 token、发送、清空返回拒绝且不产生第二个成功响应；
- 群成员/非成员无法邀请或解散，owner 可解散；
- 物理删除不影响同会话其他消息；
- 非发送者不能撤回；
- 用户清空不影响无关会话；
- GOB 解码与释放契约；
- 消息内容 JSON 转义；
- 配置 reload 后 auth/third 配置指针与内容仍有效；
- 弱 JWT secret 判定与管理员 token 拒绝；
- 非成员无法读取群成员列表；
- 跨用户好友/会话查询被拒绝；
- 改密升级为 PBKDF2 且旧密码失效；
- 验证码默认不出现在 HTTP 响应；
- 手机号注册必须使用有效一次性验证码；
- 批量建用户仅 app manager 可调用；
- Webhook After 事件矩阵名称映射；
- 1001 max/min Seq map-entry wire 编码；
- 1002 多会话 PullMsgs map-entry wire 编码；
- 1007 多会话 map-entry wire 编码；
- MsgData options/@列表/attachedInfo/ex 往返；
- isPersistent/isHistory/isUnreadCount 三种消息选项语义；
- WS gzip 往返；
- 真实增量 version log：首次 full、好友新增 insert、删除 delete；
- 群资料哨兵 `__group__` 与版本日志保留/过期回退。

验证环境：Zig 0.17.1、zmodu v0.43.11、zent `v0.97.6`、PostgreSQL。当前测试：104/104。

## 仍需完成

- 生产部署必须设置强 JWT secret，并启用 `[jwt] require_strong_secret: true`。
- 离线推送已具备可配置网关投递与成功确认；尚未内置 FCM/APNs SDK，需要外部推送网关完成最终厂商投递。
- RTC 已接入重启归档，但仍只提供会议/信令状态，不包含 WebRTC/SFU 媒体服务。
- Webhook 已覆盖当前 EventBus 全量 After、主要业务 Before 及在线/离线推送前 hook；其余边缘回调仍需补齐。
- 群成员增量 batch 已支持上游 `{userID, reqList:[{groupID,versionID,version}]}` → `{respList:{groupID:...}}` map 形态，并附带最新 `group`。
- 群资料更新/删除写入 `VersionGroupChangeID` 哨兵（`__group__`），成员增量据此决定是否返回最新 GroupInfo。
- 版本日志新增 `min_version` 与每日清理：清理 7 天前 change 后推进 `min_version`，旧客户端自动 full-refresh。
- 官方 SDK 兼容：WS 握手支持 `?v=<base64url(JSON)>`（openim-sdk-core v3 实际形态）、`?userID=`、`?sendID=` 三种；`compression=gzip` 在握手时即标记 GOB 客户端，被动连接也能收到二进制推送。
- 修正 2001 推送契约：`PushMessages.msgs/notificationMsgs` 为 `map<string, PullMsgs>`（按 conversationID 分组），不再按单个 `PullMsgs` 编码（官方 SDK 会因非法 UTF-8 断开）。
- GOB 客户端不再主动推送 2100 ServerConfig（官方 SDK 二进制分支无此 identifier，收到即 10203 断开）；legacy JSON 客户端保持原行为。
- 补齐官方请求字段：`get_incremental_conversations`/`get_owner_conversation` 接受 `userID`，`get_joined_group_list` 接受 `fromUserID`，`get_owner_conversation` 支持分页全量 `{total, conversations}`。
- 新增 Zig 版 SDK 传输层 `src/sdk/`（HTTP + WS + GOB + gzip + 1001/1003/2001）与 `sdk_smoke`：CI 用 Zig 客户端跑完整 E2E（官方 Go SDK 探针本地验证通过：connect → 1001 → 1003 → 2001）。
- 需要补并发连接池压力测试、长稳测试、安全扫描和生产部署/备份/回滚方案。
- **Phase 92 生产加固**：`${ENV}` 必需变量缺失即拒启；配置存在但无效不再回退默认值；热加载失败保留旧配置；`require_strong_secret` 默认 `true`；`/metrics` Bearer（SHA-256 常量时间比较）；`/live` 仅存活、`/ready` 实查 PostgreSQL；每请求 `X-Request-ID`；Dockerfile 非 root、systemd 沙箱、nginx TLS/HSTS/登录限流/`/metrics` 内网；跨副本 WS fanout 用 `pg_notify`，任务用 `zim_leases` 单实例选举；备份/恢复脚本与部署 runbook 见 `docs/deployment.md`。
- **Phase 121 管理鉴权单轨**：管理端点仅认 admin token（owner 为 admin_accounts 行或 `users.app_manager_level==1`；机器人 level 2 排除），`X-Admin-Secret` 保留兼容但忽略；`[admin] secret` 仅作登录/引导凭据；面板登录只存 admin token。
- **Phase 122 M-4 / L-3**：`/account/register`、`/account/code/send`、`/account/code/verify`、`/account/password/reset` 共享每 IP 固定窗口限流（`[auth] ip_rate_limit` 默认 60/60s，超限 errCode 429；未知 IP 跳过；表上限 65k 防 spoof 内存膨胀）；`[gateway] cors_origins` 支持精确 origin 白名单（默认 `*`，白名单模式回显 Origin + Vary，非白名单预检 403）；`helpers.clientIp` 无代理头时回退 `getpeername` TCP 对端 IP（直连部署 IP 封禁/限流同样生效）。
