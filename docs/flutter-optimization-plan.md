# ZIM Flutter 优化方案（2026-12）

> 范围：`ui/zimapp` 主应用、`zim_common`、`zim_sdk`、`zim_organization`、`zim_working_circle`。
> 原则：先建立可度量基线，再做 **小步、可回滚、契约不变** 的重构；不进行 GetX/包的“大爆炸”重写，不改 OpenIM 线协议。

## 1. 当前基线

| 指标 | 现状 |
|---|---|
| Flutter / Dart | 3.35.7 / 3.9.2 |
| Dart 代码量 | 约 **78,379 行**（lib + 本地包） |
| 测试 | 仅 **5 个 test 声明**，集中在 `zim_sdk`；`test/widget_test.dart`、`zim_common/test` 为空 |
| 静态检查 | 应用代码 **0 error**、96 info；根目录 `flutter analyze` 另有 29 个“假 error”，来自 `zim_sdk/test` 子包依赖解析 |
| Debug APK | **277 MB**（全 ABI + Debug 符号，不能代表 release，但说明原生依赖很重） |
| 依赖 | 60+ 直接依赖，166 个可用新版本；3 套存储（SharedPreferences / Hive / sqflite）；保留未引用的 `flutter_openim_sdk` |
| 网络层 | UI/common 直接调用 `OpenIM.iMManager` **307 处**、`Apis.*` **50 处**；Dio 与 SDK 自带 HTTP 两套栈、两套 token/错误处理 |
| 最大文件 | `utils.dart` 2166、`chat_logic.dart` 1946、`message.dart` 1605、`method_channel.dart` 1248、`strings.dart` 1234 |

### 关键风险

1. **日志泄露**：`TalkerDioLogger` 在 Debug 打印请求/响应体，登录密码、token、聊天内容都可能进入日志。
2. **Token 明文存储**：`DataSp` 使用 SharedPreferences 保存登录凭证；native 未使用 Keychain/Keystore。
3. **双网络/双状态源**：`Apis` 与 `zim_sdk` 各自维护 token、超时、错误处理，容易出现“同一请求两套行为”。
4. **空 catch / 静默失败**：大量 `catch (_) {}`、`catch (e) { Logger.print }`，线上问题不可定位。
5. **平台分支散落**：`Platform.isX`、`kIsWeb`、`dart:io File` 分散在 UI、common、SDK 中，Web/desktop 每次都要救火。
6. **本地库无迁移**：`local_db.dart` 只有 `version: 1`，后续加列/改表没有 `onUpgrade`。
7. **测试门禁偏弱**：CI 只要求 0 error，且只跑非常少的 SDK 测试；业务层没有回归网。

## 2. 目标（8 周）

| 维度 | 目标 |
|---|---|
| 质量 | 应用代码 0 error、info ≤ 30；核心包单测/契约测试 ≥ 40 个；core 逻辑覆盖率 ≥ 40% |
| 架构 | UI 不再直接调用 `Apis`；平台能力只有一个入口；存储职责单一且有迁移 |
| 性能 | 冷启动、会话滚动、消息页 FPS、内存建立基线后劣化 > 10% 即阻断；arm64 release APK ≤ 60 MB |
| 稳定 | 无未捕获 async 错误；登录/会话/消息/WebSocket 冒烟全绿；crash-free ≥ 99.5% |
| 安全 | 日志无密码/token/消息体；native token 进 Keychain/Keystore；release 关闭敏感日志 |
| Web | release 构建可重复、依赖裁剪后构建时间显著下降；文件/相机/通知有明确降级 |

## 3. P0：安全与可测试底座（第 1 周）

### 3.1 日志脱敏与错误上报

- `zim_common/lib/src/utils/http_util.dart`
  - `TalkerDioLogger` 只在 `kDebugMode` 启用；
  - 对 `authorization`、`token`、`password`、`currentPassword`、`newPassword`、`verifyCode`、`content` 做 `<redacted>`；
  - release 关闭 request/response body，仅保留 method/path/status/duration；
  - 禁止把登录 URL 的响应体（含 imToken）写入日志。
- 新增 `core/logging.dart`：统一 `Logger`、Bugly/Sentry、脱敏函数；业务代码不再直接 print 敏感对象。
- 全局错误：`FlutterError.onError`、`PlatformDispatcher.instance.onError`、`runZonedGuarded` 统一进同一个 reporter。

**验收**：登录/注册/改密/发消息四类请求日志中搜索不到明文密码或 token。

### 3.2 Token 安全存储

- 抽 `TokenStore` 接口：
  - native：`flutter_secure_storage`（Keychain / Keystore）；
  - web：明确使用 localStorage/IndexedDB，并标注 XSS 风险；后续可切 HttpOnly cookie；
  - 内存：当前会话缓存，登出必须清空。
- `DataSp` 只保留非敏感配置（语言、主题、deviceID、server config）；`loginCertificate` 不再走 SharedPreferences。
- `HttpUtil`/`zim_sdk` 的 token 注入统一由 `TokenStore` 提供，避免两套 token 状态。

**验收**：卸载 App 后 Keychain/Keystore 无残留（按产品策略清理）；SharedPreferences 中无 token。

### 3.3 统一错误模型

- 新增 `AppException`/`ZimError`：`network`、`auth`、`server(code,msg)`、`validation`、`storage`、`cancelled`、`unknown`。
- 禁止新增空 catch；现存 catch 按模块逐步改成“记录 + 映射 + 用户提示/重试”。
- `HttpUtil` 统一超时、重试（仅幂等 GET）、错误码映射；`zim_sdk` 复用同一个结果模型。
- 登录/发消息/上传等关键路径加可重试状态，避免 UI 永久 loading。

**验收**：断网、401、500、超时四种场景均有明确 UI 状态，不出现无限 loading。

### 3.4 测试/CI 底座

- 修复 `zim_sdk` 子包依赖：在 `zim_sdk` 目录执行 `flutter pub get`，CI 按包分别 `analyze`，避免根目录的 29 个假 error。
- CI 增加：
  - `dart analyze` 每包 0 error；
  - `flutter test` 根包 + `zim_sdk` + `zim_common`；
  - `scripts/smoke` 跑登录/会话/消息；
  - `flutter build apk --release --split-per-abi` 产物大小报告。
- 引入 `dependency_validator`，先清掉未使用依赖。
- **基线采集**：用 DevTools 记录冷启动、会话首屏、1000 条消息滚动、内存峰值，写入 `docs/flutter-baseline.md`。

## 4. P1：架构收敛（第 2–4 周）

### 4.1 单一 SDK 边界（最高收益）

目标调用关系：

```
UI / Controller  ->  zim_sdk（唯一领域入口）  ->  ZimHttpClient / WebSocket / LocalDB
```

- `Apis`（1007 行）迁入 `zim_sdk` 内部或 `ZimGateway`，UI 不再直接 import `apis.dart`。
- 先迁 4 个高频域：登录、会话、消息、联系人；每迁一个域跑契约 + 真机冒烟。
- `OpenIM.iMManager` 保留为兼容门面，内部委托 `zim_sdk`；逐步把 307 处调用收敛到 repository/service。
- 统一 Dio 实例：baseUrl、token、operationID、超时、重试、日志脱敏只实现一次。
- **收益**：消除双 token/双错误处理，后续换协议不动 UI。

### 4.2 平台能力层

- 新增 `PlatformCapabilities`（conditional import）：
  - `filePicker`、`camera`、`notification`、`badge`、`audio`、`websocket`、`storage`、`deviceInfo`；
  - UI 不再出现 `Platform.isAndroid`/`kIsWeb`；
  - Web 明确返回“不支持/降级”，而不是运行时抛 `UnsupportedError`。
- 清理 `zim_common`/`lib` 中的 `dart:io` 直接 import；文件/路径/网络分别封装。
- 本地开发地址统一为可配置 `AppEnvironment`，不要在 `Config` 内散落 `localhost`/`127.0.0.1`。

### 4.3 存储治理

| 数据 | 归属 |
|---|---|
| token、证书 | `TokenStore`（secure storage） |
| 语言/主题/deviceID/server config | SharedPreferences |
| 会话/消息/好友缓存 | sqflite（web 使用 ffi_web） |
| emoji/通话记录 | Hive（若保留；否则合并到 sqflite） |

- 明确 **单一写入口**，禁止同一数据同时写 SharedPreferences + Hive + sqflite。
- `local_db.dart` 增加 `onUpgrade` + 迁移测试；目标 schema v2 起可连续升级。
- 增加 10k 会话/消息的本地读写基准；批量写入使用事务。

### 4.4 文件拆分与可维护性

按优先级拆：

1. `zim_common/lib/src/utils/utils.dart`（2166）→ `time_utils` / `file_utils` / `image_utils` / `string_utils` / `platform_utils`。
2. `lib/pages/chat/chat_logic.dart`（1946）→ 继续拆 `ChatReceiptLogic`、`ChatLocalActionLogic`，保留 `ChatLogicBase` 组合。
3. `zim_sdk/lib/src/client/method_channel.dart`（1248）→ 改名 `zim_client.dart` + 按 manager 拆 handler。
4. `zim_sdk/lib/src/models/message.dart`（1605）→ 按消息类型拆 model，再用 `json_serializable`/`freezed` 生成。
5. `zim_common/lib/src/res/strings.dart`（1234）+ 两个 lang map → ARB 标准 l10n。

**拆分规则**：只搬移、不改行为；每步 `analyze` + 对应测试；禁止顺手重命名公共 API。

## 5. P1：性能与构建（第 4–6 周）

### 5.1 聊天体验

- 消息列表：
  - `ListView.builder` + `itemExtent`/`prototypeItem`；
  - 每条消息加 `RepaintBoundary`；
  - 只让消息项订阅自己的状态，避免整页 `Obx`；
  - 长列表滚动节流，避免每帧解析 JSON。
- 图片/视频：`cacheWidth`、缩略图优先、可见区域懒加载、播放器复用/暂停。
- 大 JSON（历史消息/合并转发）放 `Isolate.run`；列表 model 不可变化，减少拷贝。
- 语音/视频初始化延迟到第一次使用；媒体库按需释放。

### 5.2 启动

- 首帧只初始化必要模块：
  - Bugly、Firebase/FCM、media_kit、下载器、升级检查延后；
  - 并行化 `DataSp`、本地 DB、配置读取；
  - 去掉请求前 DNS lookup（Web 直接跳过，native 用请求失败驱动重试）。
- 启动埋点：`main`→首帧→会话首屏→WS connect→sync end。

### 5.3 安装包/Web

- `--split-per-abi`，release 仅保留 arm64 发布；
- 删除未引用的 `flutter_openim_sdk`、旧 native AAR、重复 UI 控件；
- `media_kit` 只保留实际使用的视频后端；
- `flutter build apk --analyze-size` 生成体积报告并设门禁；
- Web：重依赖（地图/扫码/媒体/相册）改 deferred import，减少 dart2js 图；目标 release 构建从“小时级”降到分钟级。

## 6. P2：质量与产品体验（第 6–8 周）

### 6.1 测试金字塔

- 纯函数单测：时间/URL/文件名/未读数/@解析/seq 比较。
- SDK 契约测试：Message、Conversation、Friend、Group、登录响应、错误码。
- Widget/golden：登录、会话列表、聊天气泡、消息状态、空态。
- 集成：登录→好友→单聊→群聊→拉取→已读→撤回（已有 `backend_integration_test.dart`，补失败/离线分支）。
- 覆盖率门禁：`zim_sdk` ≥ 50%，`zim_common` 纯函数 ≥ 60%，主应用核心 controller ≥ 40%。

### 6.2 国际化与可访问性

- 统一 ARB/`AppLocalizations`；禁止页面硬编码中英文。
- 支持 textScaler、屏幕阅读器 semantics、对比度、RTL。
- 统一品牌资源生成脚本（`tool/generate_zim_branding.dart`）作为图标唯一来源。

### 6.3 依赖与升级

- 移除/替换：`flutter_openim_sdk`（未引用）、`sound_mode`（discontinued）、`search_keyword_text`、`chat_listview`（0.0.x）。
- 区分 direct/transitive，锁版本，季度升级；git 依赖固定 commit 并在 CI 缓存。
- 目标直接依赖从 60+ 降到 45 以下。

### 6.4 观测性

- 崩溃/ANR/卡顿上报带脱敏 breadcrumbs；
- 关键链路 metrics：登录耗时、WS 重连次数、消息发送成功率、本地 DB 耗时；
- 发布前 smoke + 灰度；线上 crash-free 看板。

## 7. 执行顺序

| 周 | 内容 | 交付 |
|---|---|---|
| 1 | 日志脱敏、TokenStore、错误模型、CI 包级门禁、基线 | P0 安全/门禁报告 |
| 2 | `Apis` 4 域迁入 SDK、统一 HTTP/token | 登录/会话/消息/联系人只走 SDK |
| 3 | PlatformCapabilities、存储治理、DB v2 | Web/桌面不再散落 Platform 分支 |
| 4 | utils/chat/message/method_channel 拆分 | 单文件 ≤ 1000 行，行为回归通过 |
| 5 | 聊天列表/图片/启动性能 | 基线劣化 ≤ 10%，FPS 达标 |
| 6 | 依赖裁剪、split-per-abi、Web deferred | release 体积/构建时间报告 |
| 7 | 测试金字塔、golden、覆盖率 | 40+ 测试，核心覆盖率达标 |
| 8 | i18n/a11y/观测性收尾 | 9 分验收清单 |

## 8. 验收清单

- [ ] `flutter analyze` 应用/核心包 0 error，info ≤ 30
- [ ] `flutter test` 根包 + `zim_sdk` + `zim_common` 全绿，测试 ≥ 40
- [ ] 日志/SharedPreferences 中无明文 token/密码
- [ ] UI 层不再直接调用 `Apis`；`OpenIM.iMManager` 调用集中到 SDK 门面
- [ ] Web/iOS/Android/macOS 平台能力均有明确实现或降级
- [ ] 本地 DB 支持连续迁移，10k 消息读写基准通过
- [ ] release arm64 APK ≤ 60 MB，Web release 构建可重复
- [ ] 登录→好友→单聊→群聊→已读→撤回冒烟全绿
- [ ] crash-free ≥ 99.5%，关键链路有 metric

## 9. 已落地（简易版 P0）

- 请求日志关闭 body/header 输出，删除登录/FCM token 日志；`LoginCertificate.toString` 不再输出 token。
- 新增 `zim_common/lib/src/utils/token_store.dart`：native 使用 Keychain/Keystore，旧 SharedPreferences 凭证一次性迁移；Web 保持原存储兼容。
- 新增 `zim_common/test/zim_common_test.dart`，CI 增加 zim_common 安全测试。
- 修复 `zim_sdk` Web SQLite 依赖声明，保证子包测试/构建可解析。
- 当前应用代码静态检查：0 error、53 条 warning/info（均为存量问题，无新增 error）。

## 10. 第二轮落地（统一网络 / 平台层 / 拆分 / 性能 / 体积）

### 10.1 统一 HTTP 与 token

- `zim_sdk` 的 `ZimHttpClient` 改为公开、单一 Dio：`HttpUtil`（业务 API）与 `ApiService` 共用同一个 `baseUrl`、token header、超时、错误解析和重试拦截器。
- 文件上传/下载保留独立的 `HttpUtil.dio`（multipart/流式），它不参与 JSON token 状态。
- `setToken(null)` 会移除 token header，避免启动/登出阶段发送 `token: null`。
- 新增 `zim_sdk/test/http_client_test.dart`，覆盖 baseUrl 归一化、token 覆盖与清空。

### 10.2 平台能力收口

- 新增 `zim_common/lib/src/utils/platform_caps.dart`：`PlatformCaps` 统一提供 `isWeb/isAndroid/isIOS/isMacOS/isLinux/isWindows/isMobile/isDesktop`。
- 应用与 `zim_common` 中 41 处 `Platform.isX` 全部改为 `PlatformCaps.isX`；`dart:io` 仅保留在真正操作文件/路径的模块。

### 10.3 大文件拆分（只搬移、不改行为）

| 文件 | 拆分前 | 拆分后 |
|---|---|---|
| `zim_sdk/lib/src/models/message.dart` | 1605 | 393 + `message_elements.dart` 650 + `message_advanced.dart` 395 + `message_kv.dart` 298 + `message_content.dart` 186 |
| `zim_common/lib/src/utils/utils.dart` | 2167 | 921 + `utils_media.dart` 245 + `utils_message_parse.dart` 448 + `utils_preview.dart` 720 |
| `lib/pages/chat/chat_logic.dart` | 1946 | 1589 + `chat_lifecycle_logic.dart` 362 |

- `message.dart` 与 `utils.dart` 使用 `part` 共享库作用域，`IMUtils` 公共 API 通过薄委托保持不变，外部调用点零改动。
- `chat_logic.dart` 的生命周期/监听器抽到 `ChatLifecycleLogic` mixin；`ChatLogic` 组合顺序为 send → display → history → mention → lifecycle。

### 10.4 聊天列表性能

- 消息列表与会话列表关闭 `addAutomaticKeepAlives`：列表项没有需要保活的 Widget 状态，长历史下可减少 element/render 树常驻。
- 消息列表 `cacheExtent` 默认 800；定位引用消息时仍按需扩大。
- 会话列表保持 `itemExtent: 68`（固定行高，滚动布局 O(1)）。

### 10.5 Release 体积

- `android/app/build.gradle` 的 release 开启 `minifyEnabled true` + `shrinkResources true`（R8 规则沿用 `proguard-rules.pro`，已包含 OpenIM / JPush / Bugly）。
- 修复 release 注册失败：`flutter_native_splash` 从 `dev_dependencies` 移到 `dependencies`（dev 插件的 Android 模块不参与 release，但 Flutter 仍生成其注册代码，导致 `compileReleaseJavaWithJavac` 找不到包）。
- 直接依赖裁剪 5 个：`animated_text_kit`、`gesture_password_widget`、`visibility_detector`、`chat_listview`、`photo_manager`（后四个仍作为传递依赖存在，`chat_listview` 彻底移除）。
- 已移除 `defaultConfig.ndk.abiFilters`：它与 Flutter `--split-per-abi` 的 Gradle split 配置冲突（`Conflicting configuration ... in ndk abiFilters cannot be present when splits abi filters are set`）。ABI 选择交给 split/AAB，而不是在 `defaultConfig` 写死。
- 实测（2026-12-02，R8 + `--split-per-abi`）：
  - 通用 APK **88.0 MB**（包含三套预编译原生库，其中 `libmpv.so` 三 ABI 合计约 39.9 MB）。
  - `app-arm64-v8a-release.apk` **58.9 MB** ← 生产分发目标
  - `app-armeabi-v7a-release.apk` 55.8 MB
  - `app-x86_64-release.apk` 62.1 MB（模拟器验证用）
- 体积目标：arm64 单 ABI release ≤ 60 MB，**已达成**。
- release 包已在 x86_64 模拟器安装并冷启动验证：自动登录成功，会话列表正常，无 `E/flutter` / `FATAL`。
- Web release：`build/web` **41 MB**（CanvasKit 26 MB、`main.dart.js` 9.2 MB、assets 5 MB、sqlite3.wasm 0.7 MB），dart2js 编译 177.6s。Wasm dry-run 仅提示 `flutter_keyboard_visibility_web` 使用 `dart:html`（JS 构建不受影响，本项目不启用 Wasm）。
- iOS/macOS 仍受本机 Xcode 不完整限制，未做平台编译验证。

### 10.6 本轮验证

- 主应用 `dart analyze lib`：**0 error**，53 条存量 warning/info（16 warning + 37 info）。
- `zim_common`：**0 error**，48 条 info；`zim_sdk`：**0 error**，32 条存量 warning/info。
- `zim_common` 4 个测试、`zim_sdk` 11 个测试（协议契约 + content 编解码 + push codec + 共享 HTTP client）全部通过。
- 真实后端 E2E（注册/登录/好友/发消息/编辑消息/会话）通过，并断言服务端 `content` 与 `is_edit`。
- arm64/v7a/x86_64 release 拆分包构建成功；x86_64 包在模拟器冷启动、自动登录、会话列表验证通过。
- CI `frontend` job 增加 `http_client_test.dart`。

### 10.7 消息 content 契约修复（关键）

- **现象**：REST/官方 SDK 把消息 payload 放在单个 `content` 字符串里；Flutter 方法通道发送时读取 `msg['content']`，但 `Message.toJson()` 只有 `textElem` 等元素字段 → 服务端实际收到空文本/空媒体内容（DB 中 `it_a_*` 最新消息 content 为空）。
- **修复**：新增 `zim_sdk/lib/src/models/message_content.dart`：
  - `Message.toJson()` 写入官方 `content`（文本 `{"content":"..."}`，媒体为元素 JSON）；
  - `Message.fromJson()` 在元素缺失时用 `content` 重建 text/at/quote/图片/语音/视频/文件/合并/名片/位置/自定义/表情/通知；
  - 兼容旧 zim 数据的纯文本 content；通知保留 `detail` 语义。
- **编辑**：补齐方法通道 `modifyMessage`（`/msg/modify_message`）+ 聊天长按 `Edit` 入口，服务端写入 `is_edit/edit_time`，UI 同步更新气泡。
- **本地缓存**：`ZimLocalDB._serialize` 将 bool 转 0/1，消除 Android sqflite 的 `Invalid argument false with type bool` 警告（未来版本会直接抛异常）。
- **验证**：真实后端 E2E 断言服务端 `content` 含文本、REST 回读 `textElem`、`modifyMessage` 后 `isEdit=true` 且内容为新文本。

### 10.8 WS 实时推送最小闭环

- **问题**：`ZimWsClient.messageStream` 无订阅者；WS 握手未带 `sendID/token` query，服务端直接拒绝；服务端 2001 为 protobuf，Flutter 无解码。
- **修复**：
  - `ws_transport_io/web` 在 URL 上补 `sendID/token/platformID`（与后端 `parseHandshake` 对齐）；
  - 握手成功后不再重复发送 legacy `Login`（避免重复注册/踢线）；
  - `ZimSdkMethodChannel` 订阅 `messageStream`，新增 `PushCodec` 解码 2001 `PushMessages` map → `MsgData` → `Message`；
  - 新消息写入本地 SQLite、回调 `OnAdvancedMsgListener.onRecvNewMessage`、拉取并回调会话列表/总未读；
  - 2002 → `onKickedOffline`，2003 → `onUserTokenExpired`。
- **验证**：真实后端 E2E 新增“B 在线发给 A，A 通过 WS 2001 收到并解析文本”断言，通过。

## 11. 不做/风险控制

- 不做 GetX → Riverpod/Bloc 的整体迁移（收益不足以抵消风险）。
- 不把 `package:openim` 改名（会破坏 import/路由/本地包路径），只改用户可见品牌。
  > 后续更新（2026-12）：该决定已被推翻 —— 应用包名已从 `openim` 改为 `zimapp`，全部 `package:zimapp/...` 自引用同步重写；本条保留为历史记录。
- 不为“纯架构”改 OpenIM 请求/响应契约；所有契约变更必须先跑 SDK 契约测试。
- 大重构必须按域切片，每片可独立回滚；禁止一次提交同时改网络、模型和 UI。
