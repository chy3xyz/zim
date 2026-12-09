<div align="center">

# zim

**用 Zig 重写的、兼容 OpenIM 的即时通讯服务端。**

单进程 · 仅依赖 PostgreSQL · OpenIM 线协议 · 官方 SDK E2E · 生产级加固

[![CI](https://github.com/chy3xyz/zim/actions/workflows/ci.yml/badge.svg)](https://github.com/chy3xyz/zim/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Zig 0.17.1](https://img.shields.io/badge/zig-0.17.1-orange.svg)](https://ziglang.org)
[![PostgreSQL 14+](https://img.shields.io/badge/postgresql-14%2B-336791.svg)](https://www.postgresql.org)
[![Docs](https://img.shields.io/badge/docs-index-2ea44f.svg)](docs/README.md)

[English](README.md) · [简体中文](README_CN.md)

</div>

## zim 是什么？

zim 是用 Zig 从零重写的 [OpenIM Server](https://github.com/openimsdk/open-im-server)。
原版部署需要 10+ 个 Go 微服务以及 MongoDB、Redis、Kafka；zim 将其收敛为一个
**单进程 Modulith 二进制**，只依赖 **PostgreSQL**（JSONB、`LISTEN/NOTIFY`、
可选 PGMQ），同时保留 OpenIM 的 HTTP 与 WebSocket 线协议，现有 SDK 和客户端
无需改动即可接入。

后端 **100% Zig**（CI 会拒绝 `.go` 文件），包含 19 个模块、238 条 HTTP 路由注册、
104 项后端测试，以及通过真实 HTTP/WebSocket 驱动服务器的端到端测试。

> **状态：** pre-1.0。单区域 IM 链路已按生产标准加固，但 24 小时 soak、
> 异地 WAL-G/S3 恢复演练与外部渗透测试仍待完成。见
> [docs/ROADMAP.md](docs/ROADMAP.md)。

## 为什么选择 zim？

- **单进程、单数据库。** 不需要运维 MongoDB、Redis 或 Kafka。JSONB 承担文档
  存储，`LISTEN/NOTIFY` 承担跨节点总线，PGMQ（可选）承担离线队列。
- **线协议兼容，而非"看起来像"。** OpenIM 的请求/响应信封、camelCase DTO、
  conversationID、seq 语义、WebSocket `?v=` 握手、protobuf 推送帧和 gzip/GOB
  传输均已实现。
- **用真实客户端验证。** 内置 Zig SDK 在 CI 中跑发送/接收 E2E；Flutter
  `zim_sdk` 针对真实后端跑完整的注册 → 登录 → 加好友 → 发消息 → 同步 →
  已读回执链路；官方 `openim-sdk-core`（Go）也已在本地交叉验证中通过
  connect/send/push 路径。
- **生产级默认值。** 环境变量展开且启动即校验、强密钥门禁、登录/WS 限流、
  CSP 与安全响应头、请求 ID、`/live` `/ready` `/health` `/metrics`、JSON 日志
  与轮转、Docker/systemd/nginx/k8s 交付物、逻辑备份与 WAL-G PITR 工具包。
- **并发下可控。** zent 层可用时，所有多语句写入均运行在 `TxClient` 上（legacy
  `db_postgres.Tx` 保留为回退）：发消息 + 会话同步、建群/邀请/转让/解散、
  好友接受/删除、用户注销级联、RTC 创建/关闭/取消/结束。会话 upsert 使用
  `GREATEST` 单调表达式；请求级 arena 与零泄漏测试让内存所有权显式化。
- **无需 sticky session 的水平扩展。** 基于 PostgreSQL `LISTEN/NOTIFY` 的跨副本
  WebSocket fanout、单实例定时任务租约、token 校验缓存。

## 功能矩阵

| 领域 | 能力 | 状态 |
|------|------|------|
| 核心 IM | 用户、资料、搜索、在线状态；好友申请、备注、黑名单；群主/管理员角色、禁言、入群审批、@所有人 与 @提及 标记；会话、seq 与未读数 | 稳定 |
| 消息 | 文本、图片、语音、视频、文件、合并、名片、位置、引用、自定义、正在输入、自定义表情；编辑、撤回、删除；已读回执；64 KB 限制；内容类型过滤 | 稳定 |
| 同步 | 基于 seq 的拉取（WS 1001–1007）、好友/群/会话增量同步、保留版本日志并在过期时自动全量回退、群资料哨兵、成员批量同步 | 稳定 |
| 通知 | OpenIM 系统通知区间 1201–1599（好友/群/用户/会话事件）、2101 撤回通知、2001 业务通知、独立 `n_*` 会话且不污染未读角标 | 稳定 |
| 实时通道 | WebSocket protobuf、gzip/GOB、`?v=` 握手、2001 推送 map、2002 踢线、2003 登出、2004 后台状态、2005 在线状态订阅、2100 服务端配置 | 稳定 |
| RTC 会议 | 22 个端点：创建/加入/离开/关闭/信息/列表、参与者、静音/视频、踢人、转让主持、布局、录制、邀请/接受/拒绝/取消、1004 信令、SFU token + webhook（LiveKit） | 控制面稳定；媒体服务器外部依赖 |
| 企业功能 | 工作圈、标签、收藏；组织架构部门、成员与导入；管理后台 API（注册开关、用户封禁、版本管理、默认好友/群、通知账号） | 稳定；open-im-chat 为子集 |
| 存储与推送 | S3/RustFS 预签名上传、FCM 与 APNs 厂商推送、PGMQ 离线队列、免打扰抑制 | 已实现；厂商需配置凭证 |
| 回调 | 同步 `BeforeSendMsg` 钩子（放行 / 拒绝 / 改写）与完整 After 事件 webhook 矩阵 | 稳定 |
| 运维 | JSON 访问/错误/慢查询日志与轮转、Prometheus 指标、配置热加载、清理定时任务、单实例租约、备份/恢复与 PITR 工具包 | 稳定 |
| 扩展 | 多副本 WebSocket fanout、单实例任务选举、无 sticky session 依赖；单区域拓扑 | 稳定；多区域为设计阶段 |

## 架构

```mermaid
flowchart LR
  C["Flutter / Expo / Web<br/>OpenIM SDKs"]

  subgraph ZIM["zim — 单个 Zig 进程"]
    direction TB
    GW["gateway<br/>HTTP :10000 · 238 条路由"]
    WS["websocket<br/>WS :10001 · protobuf · gzip"]
    IM["auth · user · friend · group<br/>message · conversation"]
    ENT["office · organization · admin"]
    SUP["push · queue · third · crontask"]
    INF["db_postgres · event_bus · config"]
    FAN["ws_fanout"]
  end

  PG[("PostgreSQL<br/>JSONB · LISTEN/NOTIFY<br/>PGMQ 可选")]
  S3[("S3 / RustFS")]
  V["FCM / APNs"]

  C -->|HTTP JSON| GW
  C <-->|WebSocket| WS
  GW --> IM
  GW --> ENT
  WS --> SUP
  WS --> FAN
  IM --> INF
  ENT --> INF
  SUP --> INF
  FAN --> PG
  INF --> PG
  SUP --> PG
  SUP --> S3
  SUP --> V
```

### 模块

| 层 | 模块 |
|----|------|
| 核心 | `config`（INI/YAML、`${ENV}` 展开、热加载）、`event_bus`（类型化同步/异步总线）、`db_postgres`（libpq 连接池、事务、迁移） |
| IM | `auth`（JWT、token 存储、7 种登录策略、验证码）、`user`、`friend`、`group`、`message`、`conversation` |
| 企业 | `office`（工作圈、标签、收藏）、`organization`（部门、成员、导入）、`admin`（管理员登录、封禁、版本、默认项） |
| 通道 | `gateway`（HTTP 服务器、路由、鉴权/CORS/安全中间件）、`websocket`（OpenIM 实时协议）、`ws_fanout`（跨副本推送） |
| 投递 | `push`（在线 WS + 离线队列 + FCM/APNs）、`queue`（PGMQ）、`third`（S3 预签名、设备 token、日志、webhook 队列） |
| 运维 | `crontask`（清理、webhook 投递、保留策略、租约、配置轮询） |

ORM 层位于 `src/zent_schemas.zig` / `src/zent_db.zig`，不作为应用模块计数。
详见 [docs/modulith-architecture.md](docs/modulith-architecture.md) 与
[docs/zent-migration.md](docs/zent-migration.md)。

## 快速开始

**前置条件：** Zig **0.17.1**、PostgreSQL **14+**（已在 16–18 验证）、libpq
头文件，以及两个 path 依赖。

```bash
# 1. 克隆 zim 与 path 依赖（build.zig.zon 要求的目录布局）
git clone https://github.com/chy3xyz/zim.git
cd zim
mkdir -p ../zig_ws
git clone --branch v0.43.12 https://github.com/chy3xyz/zmodu.git ../zig_ws/zigmodu
git clone --branch snap-2026-12-09  https://github.com/chy3xyz/zent.git  ../zig_ws/zent

# 2. 创建数据库与角色（默认用户 n0x，数据库 zim）
createuser -s n0x
createdb -O n0x zim
#    或修改 config/config.yaml 的 [database]；迁移会在启动时自动应用

# 3. 构建运行
cd src
zig build
./zig-out/bin/zim          # HTTP :10000，WebSocket :10001
# zig build run            # 等价启动方式

# 4. 测试（PostgreSQL 不可达时集成测试优雅跳过）
zig build test
```

也可以使用 Docker：

```bash
cp .env.example .env       # 填写数据库 / JWT / 管理员密钥
docker compose up -d --build
curl -fsS http://localhost:10000/ready
# 可选管理控制台：docker compose --profile admin up -d
```

将 OpenIM 客户端指向 `http://localhost:10000` 与 `ws://localhost:10001`：

```dart
Zim.iMManager.initSDK(
  apiAddr: 'http://localhost:10000',
  wsAddr:  'ws://localhost:10001',
  platformID: 1, // iOS=1，Android=2，Web=5
  // ...
);
```

仓库内的 [`ui/zimapp`](ui/zimapp) Flutter 客户端包含
[`zim_sdk`](ui/zimapp/zim_sdk)——专为本后端编写的纯 Dart SDK；其
`backend_integration_test.dart` 即 CI 的 E2E 套件。

### 配置

运行时配置位于 [`config/config.yaml`](config/config.yaml)，涵盖数据库、网关
端口、JWT、管理后台、指标、对象存储、推送、webhook、RTC、队列与日志。要点：

- `${VAR}` 要求环境变量存在（缺失则启动失败）；`${?VAR}` 为可选。
- `ZIM_CONFIG=/path/to/config.yaml` 可指定其他配置文件。
- `[jwt] require_strong_secret: true` 会拒绝仓库内置/弱密钥。
- 配置文件变化会触发热加载；端口与连接池大小需要重启生效。

### 部署

构建、TLS、数据库容量、备份/恢复、滚动升级、回滚与监控见
[docs/deployment.md](docs/deployment.md)。现成资产：

- [`Dockerfile`](Dockerfile) + [`docker-compose.yaml`](docker-compose.yaml)
- [`deploy/systemd/zim.service`](deploy/systemd/zim.service)
- [`deploy/nginx/zim.conf`](deploy/nginx/zim.conf)（TLS、HSTS、限流）
- [`deploy/k8s/zim.yaml`](deploy/k8s/zim.yaml)（2 副本、PDB、探针）
- [`deploy/observability/`](deploy/observability)（Prometheus 告警、Grafana 面板）
- [`scripts/backup.sh`](scripts/backup.sh)、[`scripts/restore.sh`](scripts/restore.sh)、
  [`docs/pitr.md`](docs/pitr.md)

## 兼容性

| 接口面 | 状态 |
|--------|------|
| OpenIM HTTP API | `{errCode, errMsg, data}` 信封、camelCase DTO、conversationID、seq/未读语义；238 条路由注册 |
| OpenIM WebSocket | `?v=<base64url JSON>` 握手（兼容 `sendID`/`userID` query 回退）、JSON 信封 + protobuf、gzip/GOB、1001–1007、2001–2005、2100 与 2101 |
| 官方 `openim-sdk-core`（Go） | 本地交叉验证已跑通 connect → login → send → push |
| 内置 Zig SDK | `sdk_smoke`：gzip GOB 握手 → 1001 → 1003 → 2001 推送，CI 常态执行 |
| Flutter `zim_sdk` | 针对真实服务器跑注册/登录/好友/消息/同步/已读链路，CI 常态执行 |
| OpenIM Flutter demo | `ui/zimapp` 基于 OpenIM Flutter demo；见 [docs/flutter-feature-map.md](docs/flutter-feature-map.md) |

尚未完全对齐：完整的 `open-im-chat` 管理面、RTC 媒体传输（zim 提供会议状态、
token 与信令，媒体交给 LiveKit）、多区域路由。见
[docs/ROADMAP.md](docs/ROADMAP.md)。

## 性能

数据来自 macOS 工作站上的 ReleaseFast 构建（短压测为 Apple Silicon，10 分钟 soak
为 Intel i9）与本机 PostgreSQL。这些是容量信号，不代表 24 小时稳定性资格。

| 场景 | 吞吐 | 延迟 / 说明 |
|------|-----:|-------------|
| 10 分钟 soak（20 用户、100 WS 连接） | **1,161.9 msg/s** | 383,511 条消息，**0 HTTP/WS 错误**，p99 中位 46.6 ms（最差 66.1 ms）；WS 1,100/1,100 |
| HTTP 压测（20 用户、20 线程、10 s） | **1,082 msg/s** | 10,834 请求，**0 错误**，p50 17.3 / p95 29.4 / p99 39.4 ms |
| WS 握手 + 1001（150 连接 @15/s） | **150/150** | p50 1.8 / p95 6.2 / p99 10.8 ms |
| 进程内基准：登录（PBKDF2） | ~75 ops/s | PBKDF2 的固有成本 |
| 进程内基准：好友申请 | ~2,667 ops/s | 200 次迭代 |
| 进程内基准：建群 | ~2,740 ops/s | 200 次迭代 |
| 进程内基准：发消息 | ~1,070 ops/s | 事务插入 + 会话同步 |

10 分钟 soak 预热后 RSS 稳定在 20.4–23.4 MB，没有线性增长。该轮还发现并修复了一个
真实的跨副本 fanout bug（`pg_notify` 的结果检查不接受 `SELECT`），现由双实例
cluster smoke 常态覆盖。在宣称长期稳定性之前仍需完成 24 小时 soak，流程见
[docs/soak.md](docs/soak.md)；完整方法与历史见
[docs/benchmark.md](docs/benchmark.md)。

## 测试与 CI

| 门禁 | 证明什么 |
|------|----------|
| `zig build test` | 104 项后端测试：单元、契约（Testkit）、PostgreSQL 集成、事务、迁移、RTC、管理面、同步与 protobuf 往返 |
| `zig fmt --check` | 格式稳定 |
| `zmodu audit` / `zmodu deadcode` | 模块边界与无死声明 |
| 冒烟套件 | 启动 + `/health`、真实 WS 握手 + 1001、gzip/GOB、Zig SDK 收发、1004 信令范围、双实例 fanout |
| Flutter job | `dart analyze` 零 error、SDK/契约测试、真实后端 E2E |
| Docker job | 生产镜像可构建 |
| `scripts/ci.sh` | 本地完整门禁（`RUN_SOAK=1` 可加 60 秒 soak） |

GitHub Actions 在每次 push 与 PR 上运行后端门禁、Docker 构建与 Flutter E2E
job。提交 PR 前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 文档

完整索引见 [docs/README.md](docs/README.md)。常用入口：

- [架构](docs/modulith-architecture.md) · [zent 迁移](docs/zent-migration.md)
- [部署](docs/deployment.md) · [PITR](docs/pitr.md) · [24h soak](docs/soak.md) · [多区域](docs/multi-region.md)
- [安全审计](docs/security-audit.md) · [生产就绪评估](docs/production-readiness.md) · [完成度](docs/completeness.md)
- [RTC 信令](docs/rtc-signalling.md) · [RTC 客户端](docs/rtc-client.md) · [RTC 媒体方案](docs/rtc-media-plan.md)
- [Flutter 功能地图](docs/flutter-feature-map.md) · [Flutter UI](docs/flutter-ui.md)
- [更新日志](CHANGELOG.md) · [路线图](docs/ROADMAP.md)

## 路线图

zim 目前可作为单区域 IM 后端使用。剩余工作记录在
[docs/ROADMAP.md](docs/ROADMAP.md)，包括：

- 24 小时 soak 资格验证与 WAL-G/S3 恢复演练
- 使用真实凭证完成 LiveKit/RustFS/FCM/APNs 端到端验证
- 外部渗透测试
- Flutter Android/iOS 正式构建与签名
- 持续跟踪工具链/依赖 CVE

## 参与贡献

欢迎贡献。请先阅读 [CONTRIBUTING.md](CONTRIBUTING.md) 与
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)。简而言之：后端仅限 Zig、每个 PR
只做一件事、SQL 全参数化、分配器所有权显式、行为变更必须带测试。CI 与本地
`bash scripts/ci.sh` 使用同一套门禁。

## 安全

请通过 GitHub Security Advisories 私下报告漏洞，不要开公开 issue。支持版本、
范围、响应时限与加固默认值见 [SECURITY.md](SECURITY.md)；最新的代码与配置
审查见 [docs/security-audit.md](docs/security-audit.md)。

## 许可证

[MIT](LICENSE)。第三方声明：[`ui/zimapp/NOTICE.md`](ui/zimapp/NOTICE.md) 与
[`ui/admin/NOTICE.md`](ui/admin/NOTICE.md)。
