# ZIM Flutter 功能地图

> 基于 `ui/zimapp` 代码梳理（2026-12-02）。
> 状态：✅ 已实现且主流程可达；◐ 部分实现/入口未接通；✗ 未实现。
> 网络与优化细节见 `docs/flutter-optimization-plan.md`。

## 1. 工程结构

| 包 | 职责 | 关键入口 |
|---|---|---|
| `ui/zimapp` | 主 App：页面、GetX Controller、路由、主题、启动 | `lib/main.dart`、`lib/app.dart`、`lib/routes/` |
| `zim_sdk` | 领域 SDK：登录、会话、消息、好友、群、用户、HTTP、WebSocket、本地 SQLite | `lib/src/manager/`、`lib/src/client/`、`lib/src/models/` |
| `openim_common` | 共享模型、API、组件、工具、配置、主题、资源 | `lib/openim_common.dart` |
| `openim_working_circle` | 工作圈：动态、发布、详情、可见范围 | `openim_working_circle.dart` |
| `openim_organization` | 组织架构：部门树、搜索、成员选择 | `openim_organization.dart` |
| `ui/admin` | Umi/React 管理后台（非 Flutter） | `ui/admin` |

主 App 采用 **GetX**（Controller + Binding + Route）与本地 package 分层；`OpenIM.iMManager` 保留为兼容门面，内部委托 `zim_sdk`。

## 2. 启动、登录与账号

| 功能 | 状态 | 说明/入口 |
|---|---|---|
| 启动引导 / 自动登录 | ✅ | `splash` → `TokenStore` 读取凭证 → `IMController.initSDK/login` |
| 账号密码登录 | ✅ | `/account/login`，平台号、多端登录策略由后端处理 |
| 注册三步 | ✅ | 手机号验证 → 设置密码 → 设置昵称/头像 |
| 忘记密码 / 重置密码 | ✅ | `forget_password`、`reset_password` |
| Token 安全存储 | ✅ | native Keychain/Keystore；Web 沿用 SharedPreferences 兼容 |
| 服务器地址配置 | ✅ | `mine/server_config`，HTTP/WS 地址可改 |
| 多端互踢 / 下线提示 | ✅ | `IMController` 监听 kick 事件 → 回登录页 |
| 第三方登录（Google/GitHub） | ◐ | `ThirdPartyLoginWidget` 与 OAuth service 存在，但登录页构建方法当前未被引用（未接通 UI） |
| 生物识别解锁 | ✅ | `mine/unlock_setup` 使用 `local_auth` |
| 手势密码 | ✗ | `gestureEnabled` 固定 false，原手势组件未启用 |

## 3. 首页与会话

首页 3 个 Tab：**会话 / 联系人 / 我的**（`lib/pages/home/home_view.dart`）。

| 功能 | 状态 | 说明 |
|---|---|---|
| 会话列表、排序、置顶、免打扰 | ✅ | `conversation_view.dart`，固定行高 `itemExtent: 68` |
| 未读数 / 总未读 / 标记已读 | ✅ | 会话项右滑菜单 |
| 删除会话、清空聊天记录 | ✅ | 会话长按/侧滑 |
| 私聊 / 群聊会话跳转 | ✅ | `conversation_logic.toChat` |
| 连接/同步状态提示 | ✅ | `syncStatus`、`SyncStatusView` |
| 双击会话 Tab 定位未读 | ✅ | `HomeLogic.scrollToUnreadMessage` |
| 全局搜索入口 | ✅ | 会话页搜索框 → `global_search` |

## 4. 聊天（单聊 / 群聊）

### 4.1 消息类型

| 类型 | 状态 | 类型 | 状态 |
|---|---|---|---|
| 文本 | ✅ | @文本 / @所有人 | ✅ |
| 引用回复 | ✅ | 图片 | ✅ |
| 视频 | ✅ | 语音 | ✅ |
| 文件 | ✅ | 位置 | ✅ |
| 名片 | ✅ | 自定义表情 | ✅ |
| 合并转发 | ✅ | 会议卡片 | ✅ 仅展示 |
| 通话记录卡片 | ✅ 仅展示 | 系统通知（群变更/撤回等） | ✅ |

### 4.2 消息操作

| 功能 | 状态 | 说明 |
|---|---|---|
| 发送 / 失败重试 / 进度 | ✅ | 文本、媒体、文件统一发送链路 |
| 复制 / 删除 / 转发 / 合并转发 | ✅ | 长按菜单 |
| 撤回 / 重新编辑 | ✅ | 撤回后可重新编辑文本 |
| 引用 / 定位引用消息 | ✅ | 点击引用跳转 |
| 多选模式 | ✅ | 批量转发/删除 |
| 收藏消息 | ✅ | `favoriteMessage` → `/collect/add` |
| 已读回执 / 群已读列表 | ✅ | 单聊回执、群成员已读列表页 |
| 输入状态 / 草稿 | ✅ | typing 消息、草稿持久化 |
| 消息编辑（服务端 modify） | ✅ | 长按自己的已发送文本 → `Edit`，走 `modifyMessage`，服务端 `is_edit/edit_time` + 本地气泡更新 |
| 阅后即焚 | ✅ | 聊天设置中的 `burnDuration` / `isMsgDestruct` |
| 消息搜索（文本/媒体/文件） | ✅ | `search_chat_history/*` |
| 置顶消息 | ✅ | `pinnedMsgs`、`PinnedMessageWidget` |
| 聊天背景 / 字号 | ✅ | `chat_setup` |
| 群公告 / 群@提醒 | ✅ | 会话 `groupAtType`、公告消息 |
| 预览聊天（不产生已读） | ✅ | `preview_chat_view` |

### 4.3 群管理

| 功能 | 状态 |
|---|---|
| 建群 / 邀请 / 踢人 / 退群 / 解散 | ✅ |
| 群资料、群名、公告、二维码 | ✅ |
| 群主转让、管理员设置 | ✅ |
| 全员禁言 / 单人禁言 | ✅ |
| 入群验证、查看成员权限、加好友权限 | ✅ |
| 群成员搜索 / 按加入时间列表 | ✅ |
| 群申请审批 | ✅ |
| 群已读列表 | ✅ |

## 5. 联系人

| 功能 | 状态 | 说明 |
|---|---|---|
| 好友列表 / 搜索 / 备注 / 删除 | ✅ | 支持首字母 AZ 索引 |
| 好友申请（收/发/审批） | ✅ | 红点未处理数 |
| 添加联系人 | ✅ | 搜索账号/手机号、扫码、群成员等 |
| 黑名单 | ✅ | 添加/移除/列表 |
| 群列表 / 群申请 / 建群 | ✅ | |
| 标签分组 / 标签通知 | ✅ | `tag_group`、`tag_notification_issued` |
| 机器人列表 | ✅ | `robot_list` |
| 组织架构入口 | ✅ | 联系人页 `DeptItemView.contacts()` |
| 用户资料面板 / 个人资料 | ✅ | 含“查看动态”入口 |
| 扫一扫 / 二维码 | ✅ | `qr_scan_box`、`my_qrcode`、`groupQrcode` |

## 6. 工作圈（企业功能）

包：`openim_working_circle`，路由已注册。

| 功能 | 状态 | 说明 |
|---|---|---|
| 动态列表 / 我的动态 | ✅ | `我的` 页入口已接通（含未读角标），点击进入动态列表 |
| 发布动态（图文/视频/可见范围） | ◐ | `publish` 页面存在，依赖列表页入口 |
| 动态详情 / 点赞 / 评论 | ✅ | `detail`、`visible_users_list` |
| 动态消息通知 | ✅ | `im_callback` 的 `momentsSubject` + 桥接 |
| 用户主页“动态” | ✅ | 用户资料面板 → `startUserWorkMomentsList` |

> 结论：主入口已接通，动态列表、发布、详情、可见范围与通知链路完整。

## 7. 组织架构（企业功能）

| 功能 | 状态 | 说明 |
|---|---|---|
| 部门树 / 递归部门 | ✅ | `organization` 页面 |
| 部门搜索 / 成员搜索 | ✅ | `search` 页面 |
| 选择组织 / 选择部门成员 | ✅ | `select_organization`，供建群/选联系人复用 |
| 联系人页“我的部门” | ✅ | `DeptItemView.contacts()` |

## 8. 我的 / 设置

| 功能 | 状态 |
|---|---|
| 我的资料 / 头像昵称 / 二维码 | ✅ |
| 账号安全（修改密码、账号设置） | ✅ |
| 黑名单 | ✅ |
| 语言切换（中/英） | ✅ |
| 主题 / 深色模式 | ✅ |
| 字体大小 / 背景 | ✅ |
| 生物识别解锁 | ✅ |
| 关于我们 / 版本升级 | ✅ |
| 工作台（H5） | ✅ |
| 退出登录 / 注销账号 | ✅ |

## 9. 通话与会议（RTC）

| 能力 | 状态 | 说明 |
|---|---|---|
| 后端 RTC 19 个端点 | ✅ | zim 服务端已持久化（`rtc_meetings` / `rtc_participants`） |
| 会议邀请卡片 | ✅ | `ChatMeetingView`，仅展示 |
| 通话记录卡片 | ✅ | `ChatCallItemView`，仅展示 |
| 通话记录本地缓存 | ✅ | Hive `callRecordBox` |
| 发起/加入音视频通话 | ✗ | 无通话房间页、无信令 UI、无媒体推拉流页面 |
| 发起/加入会议 | ✗ | `Apis.joinMeeting/createMeeting` 无调用方；点击会议卡片为空分支 |
| 会议成员/布局/录制控制 | ✗ | 前端未接入 |

> **这是当前最大的用户可见功能缺口**：服务端 RTC、WS 1004 信令、会议消息类型都已完成，Flutter 侧只差会议/通话 UI 与状态机。

## 10. 通知、推送与在线状态

| 功能 | 状态 | 说明 |
|---|---|---|
| WS 实时消息 | ✅ | 最小闭环已接通：握手鉴权、2001 PushMessages 解码、2002 踢线、2003 token 失效；E2E 已验证 |
| 在线/离线状态 | ◐ | HTTP 查询可用；WS 2005 订阅事件未接线 |
| 本地通知 | ✅ | `flutter_local_notifications` |
| FCM / JPush | ✅ | `push_controller`、后台/前台处理 |
| 角标 / 应用徽标 | ✅ | `app_badge_plus`、`setAppBadge` |
| 免打扰过滤 | ✅ | 服务端 push 模块 + 客户端 DND 配置 |
| 工作圈通知 | ✅ | `momentsSubject` 桥接 |

## 11. 媒体、文件与系统能力

| 能力 | 状态 |
|---|---|
| 相册/相机选择、拍照录像 | ✅ |
| 图片裁剪、压缩、缩略图 | ✅ |
| 视频压缩、首帧缩略图、播放 | ✅（`media_kit` / `video_player`） |
| 语音录制、播放、波纹 | ✅ |
| 文件选择、下载、断点续传、其他应用打开 | ✅ |
| 图片/视频预览、保存到相册 | ✅ |
| 媒体消息上传/发送 | ✅ 客户端直传对象存储（`/object/auth_sign` → HTTP PUT → `/object/access_url`）；图片/视频/文件/语音 full-path 入口与 `sendMessageNotOss` 已接通，真实 RustFS 联调待做 |
| 地图选点 / 位置预览 / 唤起地图 App | ✅ |
| 二维码扫描/生成 | ✅ |
| 剪贴板、分享、权限申请 | ✅ |
| Web 端能力降级 | ◐ | `PlatformCaps` 已统一平台判断；文件系统/推送/后台等 Web 能力仍受浏览器限制 |

## 12. 搜索能力

| 搜索 | 状态 |
|---|---|
| 全局搜索（联系人/群/聊天记录） | ✅ |
| 聊天记录文本搜索 | ✅ |
| 聊天媒体/文件搜索 | ✅ |
| 联系人/群搜索 | ✅ |
| 组织架构/部门成员搜索 | ✅ |
| 消息内 @ 映射 | ✅ |

## 13. 数据与网络分层

```
Page/Controller (GetX)
   ├─ Apis（存量业务 API，约 50 处调用）
   └─ OpenIM.iMManager（兼容门面，约 300 处调用）
          ↓
   zim_sdk managers（user/message/conversation/friend/group）
          ↓
   ZimSdkMethodChannel
   ├─ ZimHttpClient（REST，JSON，统一 token）
   ├─ WsClient（1001–1007 / 2001–2005）
   └─ local_db（sqflite：会话/消息/好友/群缓存）
          ↓
   listeners → IMCallback → Controller → UI
```

- **Token**：native 安全存储；HTTP 请求头、WS 握手共用同一份 token。
- **业务 API**：`Apis` / `ApiService` / `HttpUtil` 现已共用 `ZimHttpClient` 的 Dio（上传下载保留独立通道）。
- **本地库**：`sqflite`（Web 用 `sqflite_common_ffi_web`）、`Hive`（表情/通话记录）、`SharedPreferences`（配置）。
- **事件**：WS 推送 + 本地 listener + `PackageBridge`（工作圈/组织/扫码跨包桥接）。
- **消息 content 契约**：REST/官方协议把 payload 放在单个 `content` 字段（文本为 `{"content":"..."}`，媒体为元素 JSON）。`MessageContent` 负责在 `Message.toJson/fromJson` 之间编解码，同时兼容旧数据的纯文本 content；发送、拉取、本地 SQLite 缓存共用同一套规则。

## 14. 当前状态（2026-12-02）

| 项 | 结果 |
|---|---|
| 静态检查 | 主 App 0 error（53 warning/info）；`openim_common` 0 error；`zim_sdk` 0 error；根目录 0 error |
| 测试 | `openim_common` 4、`zim_sdk` 35（协议 + content + push codec + HTTP client + 媒体上传 24）全过；`backend_integration_test` 需真实后端（本机未启动时跳过） |
| 真实后端 E2E | 注册→登录→加好友→发消息（含内容校验）→编辑消息（is_edit/新内容）→**WS 2001 实时接收**→会话同步 全过 |
| Android release | arm64 58.9 MB / v7a 55.8 MB / x86_64 62.1 MB；x86_64 包已在模拟器冷启动验证 |
| Web release | 41 MB（CanvasKit 26 MB + JS 9.2 MB + assets 5 MB） |
| iOS/macOS | 未编译验证（本机 Xcode 不完整） |

## 15. SDK 深度审计（2026-12-02，关键）

> 页面/入口大多已存在，但 `zim_sdk` 的 HTTP 重写只覆盖了部分能力。以下按影响排序。

| 能力 | 现状 | 证据与影响 |
|---|---|---|
| WS 实时推送 | ◐ | **最小闭环已实现**（2001 新消息 + 2002 踢线 + 2003 token 失效 + 2001 protobuf 解码 + 会话列表刷新）；撤回/已读回执/好友/群实时事件仍未接线。 |
| 媒体消息发送 | ✅ | `createImageMessageFromFullPath` / `createVideoMessageFromFullPath` / `createFileMessageFromFullPath` / `createSoundMessageFromFullPath` 读本地文件 → 上传 → 元素内含远端 URL；`sendMessage` / `sendMessageNotOss` 发送前自动 hydrate（本地路径 → URL，幂等）。未接真实 RustFS（本机 9000 未运行），协议由 fake transport + 回环 HTTP 服务器单测覆盖。 |
| `uploadFile` | ✅ | 走 `ZimObjectUploader`（auth_sign → PUT → access_url），返回 OpenIM 兼容的 `{"url": ...}` JSON 字符串；头像、标签语音、收藏表情等入口恢复可用。 |
| 历史消息 / 增量同步 | ◐ | `getHistoryMessageList` 走 `/msg/search_msg`；`getIncremental*` 多处 stub；新用户首次登录会话列表/聊天历史存在时序缺口（本轮实测）。 |
| 消息内容契约 | ✅ | 本轮 `MessageContent` 修复：文本/媒体 content JSON 编解码、发送空内容、REST 回读、本地缓存。 |
| 消息编辑 | ✅ | 本轮补齐 `modifyMessage` + 长按 `Edit`。 |
| 文本/HTTP 业务 | ✅ | 登录、好友、群、会话、消息的 REST 主路径可用。 |
| 发送进度/自定义业务/KV 监听 | ✗ | listener setter 为 stub，上传进度与自定义业务事件不会回调。 |

## 16. 已知问题（本轮验证发现）

- **新注册用户首次登录的同步时序**：会话列表可能先显示为空，重启后恢复；聊天页历史消息（服务端已有）偶发不加载。涉及 `ChatHistoryLogic` / `messageCache` / 登录后 sync 顺序，建议下一轮专项排查。
- **群资料/已读等本地缓存**：sqflite bool 绑定已修复（bool→0/1），但仍建议补 `onUpgrade` 与迁移测试。

## 17. 主要缺口与建议优先级

### P0（核心 IM 能力）

1. ~~WS 实时管线（最小闭环）~~：2001 新消息 + 2002 踢线 + 2003 token 失效已完成并 E2E 验证；下一步补撤回/已读回执/好友/群事件。
2. ~~**媒体上传与发送**~~：`uploadFile`、`create*FromFullPath`、`sendMessageNotOss` 已完成（客户端直传对象存储）；待真实 RustFS 环境联调，分片上传仍为后续项。
3. **历史消息与增量同步**：修复新用户登录后会话/历史加载时序；补 `getIncremental*` 与离线补偿。
4. **RTC 会议/通话 UI**：房间页、成员、麦克风/摄像头、布局、邀请/加入、信令状态机。

### P1（用户可见 / 架构）

1. ~~工作圈一级入口~~：已接通。
2. ~~消息独立编辑入口~~：已完成。
3. **好友/群/会话/用户实时事件**：与 WS 管线一起接线。
4. **发送进度 / 自定义业务 / KV 事件**：listener setter 实现。
5. `Apis` 剩余调用迁入 `zim_sdk`；`OpenIM.iMManager` 300+ 调用收敛。
6. **iOS/macOS 构建验证**；Web 端 WS/推送/文件能力降级验证。
7. 本地 DB `onUpgrade` + 迁移测试；widget/golden 测试。

### P2（工程与体验）

1. 拆分 `zim_sdk/lib/src/client/method_channel.dart`（约 1250 行，55 处 return null / 7 处 UnsupportedError）。
2. 字符串/i18n 迁移到 ARB，去掉双 lang map。
3. Web 重依赖 deferred import，降低 41 MB 体积与首屏时间。
4. 依赖季度升级、剩余 warning 清理、可观测性（登录/WS/发送成功率）。
5. 通话记录页面（当前只有消息卡片与 Hive 缓存）。
