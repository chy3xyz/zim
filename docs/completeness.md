# 完成度评估（2026-12-03）

> 口径：① 原始目标 = OpenIM Server 的 Zig 重写 + 协议兼容；② 企业版全功能 = 含 chat 管理面/RTC 媒体/系统通知；③ 端到端产品 = 后端 + zimapp 实际可用功能。

## 总览

| 口径 | 完成度 | 主要剩余 |
|------|--------|----------|
| 原始目标（Server 重写） | **95%** | 边缘回调、multipart 上传、FCM 厂商投递 |
| 企业版全功能 | **80%** | open-im-chat 管理面（35）、组织 CRUD（15）、RTC 媒体 |
| 端到端产品 | **85%** | RTC 通话 UI、WS 事件接线、真实 RustFS 联调 |

## 本轮新增（Phase 93）

- **OpenIM 系统通知消息**（1201–1599 枚举 + 落库 + 会话同步 + 推送）：
  - 好友：1201 通过 / 1202 拒绝 / 1203 申请 / 1205 删除
  - 群：1501 创建 / 1502 资料变更 / 1504 退出 / 1507 转让 / 1509 邀请 / 1512 禁言 / 1513 取消禁言 / 1517 管理员 / 1518 取消管理员
  - 消息：2101 撤回通知（回查消息后按单聊/群聊投递）
  - 通知进入 `n_<pair>` / `n_<groupID>` 会话，`isUnreadCount=false` 不污染角标
  - 2001 推送走 `notificationMsgs`（官方 SDK 的提示通道），跨副本 fanout 同样支持
  - 会话 ID 使用真实操作者（不再出现 `n_<user>_system`）
- **业务通知 contentType 修正**：`/msg/send_business_notification` 从 1000 改为官方 `2001`
- **protobuf 解码健壮性**：非法 wire type 返回 `InvalidWireType` 而不是 panic（客户端可构造的帧不再能打崩进程）
- **SDK 冒烟扩展**：`sdk_smoke` 断言群创建通知以 2001 `notificationMsgs` 到达（`ct=1501`）
- **稳定性修复**：WS 注册表 key/client 内存共用导致的 `onClose` 悬空 key 崩溃（重连压测复现）；`recvPush` 不再把 `notificationMsgs` 当普通消息返回

## 本轮新增（Flutter 客户端媒体上传）

- `zim_sdk` 新增对象存储上传链路：`/object/auth_sign`（PUT 签名）→ HTTP PUT 原始字节 → `/object/access_url`（写入消息 content 的 URL）
- `IMManager.uploadFile` 返回 OpenIM 兼容的 `{"url": ...}` JSON 字符串；头像、收藏表情、标签语音等依赖上传的入口恢复可用
- `createImageMessageFromFullPath` / `createVideoMessageFromFullPath` / `createFileMessageFromFullPath` / `createSoundMessageFromFullPath` 读文件、上传并填充元素 URL / 尺寸（PNG/JPEG/GIF/WebP/BMP 头部解析）
- `sendMessageNotOss` 与 `sendMessage` 发送前自动 hydrate（本地路径 → 远端 URL，幂等）；`sendMessageNotOss` 的 `userID` 参数此前落到空 recvID，已一并修正
- 校验：`zim_sdk` 35 个测试全过（新增 24 个：fake transport 覆盖 sign/PUT/access 协议，回环 HTTP 服务器覆盖真实 Dio 直传与发送链路）
- 约束：本机未运行 RustFS（:9000），未做真实对象存储联调；上传为单次 PUT（无分片/multipart）

## 验证

```text
zig build test       104/104 通过（0 泄漏）
sdk_smoke            CONNECT → 1001 → 1003 → 2001 → NOTIFY(1501) PASS
群通知会话           n_<gid>，contentType 1501，unread 0
好友申请通知         n_<A>_<B>，contentType 1203，unread 0
```

## 剩余清单（按影响）

| 项 | 影响 | 预估 |
|----|------|------|
| RTC 媒体面 + 通话 UI | 音视频不可用 | 4–8 周 |
| open-im-chat 管理 API（35） | 管理后台版本/默认账号/组织不可用 | 1–2 周 |
| 历史/增量同步时序 | 首登偶发缺失 | 2–3 天 |
| FCM/APNs 厂商投递 | 离线推送到手机 | 1 周 + 证书 |

### 已核销（Phase 110，2026-12-16 复核）

- **真实 RustFS 联调** ✅：`scripts/object_smoke.sh` 起 rustfs/rustfs 容器真实联调通过
  （建桶 SigV4 → auth_sign PUT → access_url/auth_sign GET 字节一致 → DELETE 后 404），
  进 CI [10/10] 门禁（docker-gated）。原清单行已移除。
- **组织架构 CRUD（15）** ✅ 大部分已由企业面实现核销：组织 get/set/import、部门树
  find/child/all/add/update/del/delete/sort/expand、成员 add/del/move/update、
  user/department、department/user、user/add、user/update 共 22 个 handler
  （`gateway/handlers/organization.zig`），且有服务层生命周期测试（部门树+成员 CRUD）
  与 HTTP 契约测试（admin CRUD）覆盖。`/organization/user/del` 已于 Phase 117
  补齐（契约自公开镜像的企业版 proto 核实：DeleteOrganizationUserReq{userID}，
  响应仅 envelope；级联=删全部部门成员关系+删账号（zim 模型下 add 即创建账号，
  对称删除），幂等）。
- **chat 管理面一批对等端点** ✅（Phase 118，契约自公开 open-im-chat 源码核实）：
  IP 禁止名单（add/del/search，含 status 0-6 分段过滤）+ 注册/登录执行、
  用户登录 IP 白名单（add/del/search + 登录执行，Go 语义：配置过名单后仅名单内 IP 可登录）、
  邀请码（add/gen/del/search + needInvitationCodeRegister 配置门控的注册强制校验与消费）、
  小程序 applet CRUD、default user/group find、application latest_version、
  client_config set/del（get 增补 config map 向后兼容）、statistic
  new_user/login 计数。剩余管理面缺口：bot 服务（Phase 121 已补齐）。
- **用户导入 + 配置中心** ✅（Phase 120，契约自公开 chat admin RPC/源码核实）：
  纯 Zig XLSX 读写器（ZIP stored/deflate、sharedStrings/inlineStr、按 Go column
  标签映射表头、空行终止）+ `/user/import/json`、`/user/import/xlsx`
  （xlsx2user 校验消息与 Go 逐字对齐、密码存 MD5）、`GET /user/import/xlsx`
  模板（公开 GET + ETag/304）；`/config/get_config_list|get_config|set_config|
  set_configs|reset_config|get_enable_config_manager|set_enable_config_manager` +
  `/restart`（migration 023 config_documents，默认禁用的启用门控同 Go 无 etcd
  语义；get 返回覆盖或实时 config.yaml 段落序列化；restart 为热加载）。
  导入后默认好友/默认群 best-effort 接入。
- **管理员鉴权单轨 + 自托管 bot 服务** ✅（Phase 121，zim 自举，不逐字对齐 Go）：
  - 管理端点统一为 admin token 单轨：token owner 必须持有 admin 角色
    （admin_accounts 行或 users.app_manager_level == 1）；机器人账号（level 2）
    被排除；`X-Admin-Secret` 头保留兼容但忽略；`[admin] secret` 退为
    `/admin/login` 与 `/auth/get_admin_token` 的引导凭据
  - bot 模块（migration 024 `bot_agents` + `bot` 模块 + `/agent/create|update|
    delete|page`）：agent = 机器人 IM 账号（`bot_` 前缀、level 2、无密码）+
    OpenAI 兼容配置（url/key/identity/model/prompts）；进程内订阅
    `message_sent`，单聊 text 或群 at_text @bot 触发 worker 池调用
    `{url}/chat/completions` 并以机器人身份回复；群聊自动入群；`bot_` 账号间
    不互答；非好友可给 bot 发消息（bot 豁免）；[bot] 配置段
    enabled/timeout_ms/max_reply_chars/workers 可调
- **多管理员账号体系** ✅（Phase 119）：admin_accounts 表（level 100 超管/80 二级，
  种子管理员自动镜像）+ /account/add_admin|del_admin|search|info|update|
  change_password|add_user 全套对等端点（契约自公开 chat admin proto/RPC 核实；
  删除为降级保留 IM 账号；info 响应 password 恒空为安全偏差）+ /admin/login
  双形态凭据登录（旧 {adminUserID,secret} 与 Go {account,password} 兼容）。
  路由对齐副产物：用户自助改密迁至 Go 路径 /account/password/change
  （前端本来在调、此前实际 404）、/user/update 归自助更新、
  /user/get_self_user_info 承接自助信息查询。
- **Multipart 分片上传（服务端）** ✅（Phase 111）：`/object/part_size`、
  `/object/initiate_multipart_upload`、`/object/auth_sign` 分片签名扩展、
  `/object/complete_multipart_upload`、`/object/abort_multipart_upload` 已实现并
  对真实 RustFS 全链路验证（object_smoke 探针含 6MiB+尾部分片、complete 后字节一致、
  abort 后 complete 被拒）。剩余：zim_sdk（Dart）客户端仍走单次 PUT，大文件分片
  上传的客户端采用待跟进。
- **1304 用户状态变更审计结论（不实现）**：拉取公开 open-im-server 源码核实——
  `UserStatusChangeNotification`（1304，载荷 UserStatusChangeTips{fromUserID,
  toUserID, status, platformID}）在 OSS 中只有发送器定义与通知配置登记
  （internal/rpc/user/notification.go），**无任何业务调用方**；zim_sdk 亦无
  1304 类型常量与处理分支。触发器在企业版私有代码内不可见，场景为好友平台
  上下线状态变更——zim 已由 2005 订阅机制（WsSubUserOnlineStatus 显式订阅+
  pushOnlineStatusChange）覆盖该用户可见需求。复刻无证据的扇出语义只会制造
  与企业版不一致的洪泛，故登记为「待企业版契约」，不臆造实现。
- **zim_sdk multipart 客户端采用** ✅（Phase 115）：`object_uploader.dart` 大文件
  （>5MiB）走 part_size → initiate → 分片 auth_sign PUT（收集 ETag）→ complete，
  失败 abort 并重抛；小文件单 PUT 路径不变；part_size 不可达时本地规则兜底。
  Dart 单测 +5（fake transport 全链路/失败 abort/小文件不触发/本地规则 + loopback
  HTTP 线形状），media_upload 29/29、zim_sdk 全量 76 过。
- **第三波：批量读 + CI 性能门禁 + 只读副本基础** ✅（Phase 126）：
  JSSDK 最新消息/群资料批量预取（`getLatestMessagesByConversationIds` DISTINCT ON、
  `getGroupsByIds`），群增量 `groupIDs` 回退成员批量查询 `getMembersByGroupIds`；
  `scripts/perf_smoke.sh`（单聊+群聊隔离 0 错误/吞吐断言）接入 ci.sh `[12/12]` 与
  GitHub Actions test job；zent 只读副本 Phase 1a（`[database] replica_*` 配置、
  `ReadWritePool` + `getReadDriver/noteWrite/replicaEnabled`、labeled replica 指标，
  默认关闭零行为变化）；136/136 测试。
- **第二波热/读路径优化** ✅（Phase 125）：token 请求内缓存（每请求解析 2→1）、
  bot 非 bot_ 负载跳过解析、去每消息事件日志；群发送校验 3→1 查询、扇出/推送
  轻量 getMemberIds；会话列表 std.mem.sort + 群+人数单查询；好友指定资料批量
  用户查询去 O(N·M)/N+1；JSSDK 单聊用户批量预取；修复 parseGroupRow COUNT
  列错位（create_time/updated_at/member_count）。实测单聊 1,602.5 msg/s
  （p99 14.4ms），20 人群群聊 183.9 msg/s≈3,678 会话行/s，0 错误。
- **热路径性能 + 容量路线** ✅（Phase 124）：单聊发送 SQL 往返 9→5（seq+消息
  单语句 CTE、双会话单次多行 upsert、关系校验单条 EXISTS SQL）；同参数 ReleaseFast
  1,475→1,596.6 msg/s（+8.2%，p99 28.64→16.23 ms），40 线程饱和 1,781.8 msg/s
  （单主库上限 ~1.8k）；`scripts/bench_http.sh` 一键隔离基准；分片/读写分离接线
  设计 `docs/zent-sharding-plan.md`。
- **安全加固：CORS 白名单 + 凭据端点每 IP 限流** ✅（Phase 122）：`[gateway]
  cors_origins` 精确 origin 白名单（默认 `*`；白名单模式回显匹配 Origin + Vary，
  其它预检 403）；`[auth] ip_rate_limit` / `ip_rate_window_seconds` 对
  `/account/register|code/send|code/verify|password/reset` 共享每 IP 固定窗口
  限流（超限 errCode 429，有界表防 spoof 膨胀）；`helpers.clientIp` 无代理头时
  回退 `getpeername` TCP 对端（直连部署 IP 封禁与限流同样生效）。
- **系统通知类型补齐 + WS 事件接线（后端）** ✅（Phase 112）：审计枚举 vs 事件订阅 vs
  客户端处理三方矩阵后补齐 —— 黑名单 1207/1208（自投递给 owner）、好友备注 1206
  （新 friend_remark_set 事件）、好友新增 1204（接受时双发，1201 保留）、用户资料 1303、
  会话变更 1300、群解散 1511（dismiss 前快照成员逐人投递）、踢人细分 1508
  （kickMember 独立路径 + kickedUserIDList 载荷）、全群禁言 1514/1515、成员信息 1516。
  关键修复：群通知接收集由「当前成员」改为「成员 ∪ 显式 receiver」——被踢/退出/解散者
  已不在成员表，否则 1508/1511/1504 永远送不到当事人（ack 证据：sdk_smoke 17 项断言全过，
  含 kicks/dismiss 的当事人收信）。zim_sdk 客户端各类型处理分支本已齐备（method_channel），
  本轮把后端接线补齐与之对齐；剩余长尾见上表（2155 发送侧、1209/1210、1304、编辑推送）。
- **通知长尾四项** ✅（Phase 114，1304 除外）：2155 群已读回执的 seq 标记路径已接
  （mark_msgs_as_read / mark_user_message_read 对 sg_ 会话走 trackGroupMessageRead，
  与既有 track 端点同一发送路径，重复标记不重发）；1209 好友信息变更
  （update_friends → friend_info_updated 事件 → owner 自投递）；1210 好友资料变更
  （user_updated 时除 1303 自投递外向每位好友扇出）；message_modified 推送
  （main 按 conversation+seq 回查行后以 2001 msgs 重推编辑后的 MsgData，
  单聊含发送者同步、群聊含全员）。1304 用户状态变更经审计无触发面：zim 无
  用户状态字典/自定义状态功能与端点，Go 的 1304 由该功能驱动，不臆造功能，
  维持登记为未实现（需先实现状态字典功能本身）。
