# Modulith 子域配置（zmodu v0.43.21）

> 适用：zmodu `v0.43.21`（`Module.domains` + `Module.aggregate`）· zim Phase 128。

## 1. 目录与公开面基线

Phase 128 把模块元数据从 `src/modules/<name>.zig` 迁入 `src/modules/<name>/module.zig`，
让 `zmodu doctor` / `verify` / `audit` / `graph` 能发现 zim 的全部 **20 个模块**
（此前 `doctor` 报告 `modules: 0`，模块边界实际未被校验）：

- `module.zig`：`Module` 元数据、启动校验（依赖/环/子域/`allowed_dependencies`）。
- 公开入口：`api.zig` / `service.zig` / `model.zig`（默认公开面）；不再保留
  `src/modules/<name>.zig` 根 barrel（shared 文件不得直接 import 模块私有文件）。
- 组合根：`src/main.zig` / `src/tests.zig` 通过 `module.zig` 组装模块。
- 所有跨模块依赖已按实际 import 补齐到 `module.zig` 的 `.dependencies`
  （`doctor` 报告 20 模块、深度 8、0 blocking；`gateway` 为 BFF 聚合模块，15 个依赖
  仅触发 advisory `too_many_dependencies`）。
- 跨模块事务/持久化仍通过各模块公开 `service.zig` 暴露，不 import 对方
  `persistence.zig`；`auth -> admin`、`websocket -> gateway` 的私有依赖已消除
  （`websocket` 信令参与者查询改为 `main` 注入的回调 `setSignalParticipantsProvider`，
  并由 `gateway.getRtcParticipantIds` 提供实现，避免模块环）。

## 2. 已落地的子域配置

### 2.1 `gateway`：`rtc` 子域 + `handlers` 聚合目录

```zig
// src/modules/gateway/module.zig
.aggregate = &.{"handlers"},
.domains = &.{
    .{
        .name = "rtc",
        .path = "rtc",
        .public = &.{ "model.zig", "sfu.zig", "store.zig" },
    },
},
```

- `rtc_sfu.zig` → `rtc/sfu.zig`、`rtc_persistence.zig` → `rtc/store.zig`、
  RTC 结构（`RtcMeeting` / `RtcParticipant`）→ `rtc/model.zig`。
- `handlers/` 是组合层（`aggregate`）：所有 HTTP 域 handler（`handlers/*.zig`）
  可以组合 `rtc` 公开面与模块根组合文件（`dto.zig` / `sync_delta.zig` /
  `handlers.zig` / `root.zig`）；`rtc` 子域不得反向 import `handlers`。
- `gateway/api.zig`（公开入口）通过 `rtc/*` 公开面启动归档/参与者查询；
  `handlers/rtc.zig` 只 import `rtc/store.zig`、`rtc/sfu.zig`、`rtc/model.zig`。
- 旧路径 `gateway/rtc_persistence.zig` / `rtc_sfu.zig` 已删除，测试与导入同步。

### 2.2 `third`：`webhook` + `object_storage` 两个子域

```zig
.domains = &.{
    .{ .name = "webhook", .path = "webhook", .public = &.{"webhook.zig"} },
    .{ .name = "object_storage", .path = "storage", .public = &.{ "model.zig", "presign.zig" } },
},
```

- `webhook.zig` → `webhook/webhook.zig`；user/friend/group/message 的 webhook 回调
  统一通过模块公开面 `third/webhook/webhook.zig` 访问（对应 `dependencies` 已加 `third`）。
- `presign.zig` → `storage/presign.zig`；`ObjectStorageConfig` → `storage/model.zig`，
  根 `model.zig` 只做类型再导出（`api.zig` 保持既有对外 DTO）。
- 对象存储 SigV4/分片签名与 webhook 回调是两个独立变更面：后续可各自演进。

### 2.3 `push`：`vendor` 子域

```zig
.domains = &.{
    .{ .name = "vendor", .path = "vendor", .public = &.{"vendor.zig"} },
},
```

- `vendor.zig` → `vendor/vendor.zig`（FCM/APNs 真机厂商投递），与核心推送
  队列/离线投递（root 组合层 `service.zig` / `persistence.zig` / `model.zig`）分离。
- 后续如拆分 `delivery`，需先把 `push/service.zig` 中对 `root.zig` 的
  `@import("root.zig").getService()` 反转为注入，避免子域反向依赖组合层。

### 2.4 `crontask`：`webhooks` 子域

```zig
.domains = &.{
    .{ .name = "webhooks", .path = "webhooks", .public = &.{"deliver.zig"} },
},
```

- webhook 待投递事件的 curl 投递（含 0600 `--config` 传 secret）从
  `service.zig` 抽到 `webhooks/deliver.zig`；调度循环 `root.zig` 直接调用
  子域公开面，`cleanup/leases/queueDepth` 仍在根服务中。

### 2.5 `bot`：`agents` + `runtime` 两个子域

```zig
.domains = &.{
    .{ .name = "agents", .path = "agents", .public = &.{ "model.zig", "store.zig" } },
    .{ .name = "runtime", .path = "runtime", .public = &.{"worker.zig"}, .allowed = &.{"agents"} },
},
```

- `agents`：机器人模型/前缀约定（`agents/model.zig`）+ `bot_agents` 持久化
  （`agents/store.zig`，原 `persistence.zig` 迁移，不再以 persistence 命名暴露）。
- `runtime`：消息事件检测、有界 AI 任务队列、OpenAI 兼容调用、回复投递
  （`runtime/worker.zig`）；只依赖 `agents` 公开面（`allowed = &.{"agents"}`）。
- `service.zig` 仅保留公开门面与模块生命周期（`start/stop` 委托 runtime）。

### 2.6 `group`：`notification` 子域

```zig
.domains = &.{
    .{ .name = "notification", .path = "notification", .public = &.{"notify.zig"} },
},
```

- 应用入群通知（1503/1505/1506）的 sink 注入与 JSON 构造收敛到
  `notification/notify.zig`（只依赖 `core.ContentType`，不反向依赖群模型）。
- 依赖 `model.GroupMember` 的 receiver 筛选/释放 helper 留在 `service.zig`
  根组合层；子域与主群业务解耦。

### 2.7 `websocket`：`protocol` + `transport` 两个子域

```zig
.domains = &.{
    .{ .name = "protocol", .path = "protocol", .public = &.{ "model.zig", "service.zig", "gzip.zig" } },
    .{ .name = "transport", .path = "transport", .public = &.{ "ws_conn.zig", "ws_bus.zig" }, .allowed = &.{"protocol"} },
},
```

- `protocol`：`protocol/model.zig`（`WSClient`/帧/状态类型，共享协议模型）、
  `protocol/gzip.zig`（gzip 编解码）、`protocol/service.zig`（1001–1007 业务请求处理）。
- `transport`：`transport/ws_conn.zig`（握手、注册表、帧路由与推送投递）、
  `transport/ws_bus.zig`（集群总线请求/响应桥接），只依赖 `protocol` 公开面。
- `root.zig` 组合两层，`api.zig` 保持对 gateway/push/main 的稳定公开 API；
  `sdk/client.zig`、`ws_fanout_zmodu.zig`、`comet_main.zig` 同步到新的公开路径。

### 2.8 `office`：`contracts` + `moments` / `tags` / `collects` 子域

```zig
.domains = &.{
    .{ .name = "contracts", .path = "contracts", .public = &.{"model.zig"} },
    .{ .name = "moments", .path = "moments", .public = &.{"store.zig"}, .allowed = &.{"contracts"} },
    .{ .name = "tags", .path = "tags", .public = &.{"store.zig"}, .allowed = &.{"contracts"} },
    .{ .name = "collects", .path = "collects", .public = &.{"store.zig"}, .allowed = &.{"contracts"} },
},
```

- `contracts/model.zig`：工作圈/评论/标签/收藏共享数据模型（叶子子域，无依赖）。
- `moments/store.zig`：工作圈发布/删除/列表/点赞/评论/未读/相关动态/已读时间 SQL。
- `tags/store.zig`：标签 CRUD + `tag_members` 子查询。
- `collects/store.zig`：收藏添加/删除/分页查询；`persistence.zig` 仅保留
  `client_configs` 客户端配置读取；`service.zig` 组合四个 store。

## 3. 仍需后续拆分的候选子域

`zmodu doctor` 现在对全部 20 个模块生效；以下模块内部仍有多个内聚业务面，
适合后续按同样模式（`domains` + `aggregate` + `owns`）拆分：

| 模块 | 候选子域 | 依据/前置条件 |
|------|----------|----------------|
| `admin` | `accounts` / `blocks` / `ip_policy` / `invitations` / `applets` / `config_center` | `admin/persistence.zig` 1314 行单文件；按表拆文件后可声明 `owns`（`admin_accounts`、`admin_blocks`、`ip_forbiddens` 等）校验 schema 归属 |
| `organization` | `departments`（部门树/排序） / `members`（成员/用户映射） | `persistence.zig` 558 行含两套实体，适合拆 `department`/`user` 子域 |
| `message` | `send` / `query` / `recall-edit` / `receipt` | `message/service.zig` 866 行 + `persistence.zig` 841 行；热路径跨子域需通过 `service` 公开面 |
| `group` | `membership`（成员/角色/申请） | `notification` 已拆出；群核心仍在 model/persistence/service，可按成员/申请再拆 |
| `auth` | `tokens` / `verification`（验证码/限流） / `password` | 目前 `service.zig` 493 行单文件，逻辑上三块可分离 |
| `crontask` | `cleanup` / `leases` | `webhooks` 已拆出；清理与租约仍在 `CrontaskService`，可按执行任务拆分 |

### 3.1 判定原则（modulith 最佳实践）

1. **子域 = 独立变更/事务边界**，不是按文件数量硬拆；同一事务内保持同一子域，
   跨子域只走公开文件或命名接口（`interfaces`）。
2. **`aggregate` 用于组合/适配目录**（如 gateway `handlers`）：组合层可以 import
   所有子域公开面，子域不能 import 组合层；避免把适配层伪装成业务子域。
3. **`owns` 声明 schema/表归属**：只有子域目录内出现 `sql_table_name` / zent
   `Schema("...")` 时才需要声明；同一表不得两个子域同时拥有。
4. **先消除依赖环再声明子域**：子域 `allowed` 图与模块依赖图均为有向无环；
   跨模块回调/发送者定位用 `main` 注入或事件总线，不新增反向依赖。
5. **每次改动跑 `zmodu doctor ..`**（现覆盖 20 模块）；`audit` / `deadcode` /
   `harden` 仍是 CI 门禁。
