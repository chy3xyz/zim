# 多租户架构方案（企业微信式 / Future Extension）

> **状态**：设计稿（未实施）。作为后续扩展版本的设计基线，当前代码仍为单租户，
> 不改变现有 OpenIM/HTTP/WS 契约、现有部署方式和 136 项测试行为。
>
> 基线：zim Phase 131（zmodu `v0.43.21` / zent `v0.99.5` / Zig `0.17.1`）。
> 目标模型：企业微信类“一个企业 = 一个租户（Tenant/Corp）”，单 zim 实例/集群
> 可服务多个企业，企业之间默认完全隔离，显式互联能力才允许跨租户关系。
>
> 相关文档：[zent-sharding-plan.md](zent-sharding-plan.md)、
> [multi-region.md](multi-region.md)、[deployment.md](deployment.md)、
> [ROADMAP.md](ROADMAP.md)。

## 1. 当前现状（单租户）

现状已通过 Phase 131 烟测审计确认，不能直接宣称支持多租户：

| 层面 | 现状 | 影响 |
|---|---|---|
| 数据库 | `migrations/*.sql` 所有表无 `tenant_id`；`users.user_id` 全局主键；`conversations` 按 `(owner_user_id, conversation_id)`；群/消息/好友/后台/机器人等全局命名空间 | 无法在共享库中隔离租户 |
| 认证 | `TokenInfo` 仅含 `token/user_id/expire_time/platform_id`；JWT 无 tenant/aud；单套 JWT/Admin secret | 无法从身份判定租户，无法限制跨租户访问 |
| 网关/WS | `jwtAuthMiddleware` 只验 token；WS 注册表/在线状态/订阅按全局 `user_id`；`zim_ws_push` 单通道 | 同一用户 ID/连接跨租户冲突，推送和踢线可能串租户 |
| 运行时 | 单 `Config` 单例；PGMQ 固定队列 `push_notification`/`offline_push`；`zim_leases` 全局；crontask 全库清理；`/metrics` 全局 | 队列、租约、定时任务、配置、指标无法隔离 |
| 集群 | 多副本通过 `LISTEN/NOTIFY` 或 zmodu bus 同步，属于**同一租户横向扩容** | 不等于业务多租户 |
| 文档 | `docs/sqlx-migration-assessment.md` 标注“单租户，不适用”；`ROADMAP.md` 标注 per-tenant budgets 未建模 | 已明确单租户边界 |
| 可用隔离 | 每租户独立部署一套 zim + 独立 PostgreSQL/密钥/桶 | 物理隔离，运维成本线性增长 |

`organization` 模块的部门/成员是**单租户内组织架构**，不是租户隔离边界。

## 2. 企业微信式目标模型

### 2.1 实体关系

```text
Platform（运营平台 / 平台管理员）
└── Tenant / Corp（企业）
    ├── Tenant Admin（企业管理员，可多个，权限限于本企业）
    ├── Organization（部门树 / 成员关系，复用 organization 模块扩展）
    ├── Users（租户内账号，可关联手机号/邮箱/SSO）
    ├── Conversations / Groups / Messages / Friends / Office / RTC
    ├── Bots / Agents / Applets / Webhooks / Config Override
    ├── Quotas / Audit / Billing
    └── External Links（可选：与其它租户的显式外部联系人关系）
```

### 2.2 隔离原则

1. **租户是最高业务隔离边界**：默认任何查询、消息、群、好友、WS 推送、队列任务、
   定时任务、存储对象、RTC 房间、后台管理接口都不能跨出当前 `tenant_id`。
2. **身份按租户作用域**：同一手机号可以加入多个企业，各企业内是独立账号/资料/密码或
   SSO 绑定；跨企业只有显式的 `tenant_identities` / 外部联系人映射。
3. **平台面与租户面分离**：平台管理员管理租户/配额/全局配置；租户管理员只管理自己
   企业的成员、部门、群禁、应用、机器人、版本、配置覆盖等。
4. **兼容现有客户端**：默认租户（`default`）兜底；旧客户端不传租户参数仍可用。
   企业微信式多租户优先使用**企业专属域名/子域名**（如 `acme.im.example.com`）识别
   租户，Flutter/Expo OpenIM SDK 的 `apiAddr`/`wsAddr` 无需新增参数。

## 3. 总体架构

```text
                         ┌─────────────────────────────────┐
                         │ Control Plane（控制面）          │
                         │ tenants / domains / quotas /    │
                         │ isolation route / billing /     │
                         │ platform admins / migrations    │
                         └───────────────┬─────────────────┘
                                         │ tenant_id → isolation/pool
              ┌──────────────────────────┴──────────────────────────┐
              │                                                     │
   ┌──────────▼──────────┐                              ┌───────────▼──────────┐
   │ Gateway / WS 接入层   │                              │ Tenant Router / Pool  │
   │ Host / corpCode 解析  │──TenantContext──────────────▶│ shared DB / shard /   │
   │ JWT 校验 tid 一致     │                              │ schema / silo DB      │
   └──────────┬──────────┘                              └───────────┬──────────┘
              │ 业务模块（20 modules）带 TenantContext                  │
              ▼                                                     ▼
   auth/user/group/message/friend/conversation/office/organization/
   admin/bot/push/third/rtc/crontask/queue/websocket/ws_fanout/gateway
              │
              ├── EventBus payload 带 tenant_id（Worker 设置上下文）
              ├── PGMQ envelope 带 tenant_id（或按租户分队列）
              ├── WS registry key = (tenant_id, user_id)
              ├── Object key = tenant/{tenant_id}/...
              └── Metrics/audit 默认按平台聚合，租户审计落库
```

### 3.1 隔离级别（可混合）

| 模式 | 实现 | 优点 | 代价 | 适用 |
|---|---|---|---|---|
| **Shared（默认）** | 单库/单 schema，所有表带 `tenant_id`，查询强制过滤；PostgreSQL RLS 兜底 | 成本最低、支持海量中小租户 | 每个 SQL/缓存/队列都必须带租户，漏一处即越权 | 默认 SaaS 租户 |
| **Shard / Schema** | 每租户或每租户组独立 schema/数据库，连接池按 `tenant_id` 路由 | 隔离强、可独立迁移/扩容 | 迁移、备份、连接池数量上升 | 中大型/合规客户 |
| **Silo** | 每租户独立 zim 进程 + 独立 DB/对象桶（当前 zim 已可部署） | 最强物理隔离、独立发布 | 运维成本最高 | 超大型企业/私有化 |

推荐采用**混合模式**：`tenants.isolation_mode` 记录 `shared|shard|schema|silo`；控制面维护
租户到实际数据库/池的映射；共享模式仍保留全部 `tenant_id` 字段，便于后续把大客户
迁移到独立 shard/schema。

## 4. 租户识别与认证

### 4.1 租户解析优先级

1. **Host/子域名**：`acme.im.example.com` → `tenant_domains` 查 `tenant_id`（首推，
   客户端零改动，接近企业微信“企业专属入口”）。
2. **登录时企业编码**：`POST /account/login`、`/account/register`、`/account/code/send`
   增加可选 `tenantCode`/`corpCode`；未提供时按 Host 解析或落到默认租户。
3. **平台 API Header**：`X-Tenant-ID` 仅用于平台/内部 API，必须配合平台管理员 token；
   普通业务请求的租户身份以 token 的 `tid` 为准。

约束：

- 不允许仅凭请求体 `tenant_id` 做授权；解析出的租户必须与 token `tid` 一致，
  不一致返回 403（或 envelope 10005/权限错误，具体错误码在实现阶段统一）。
- 超级管理员/平台管理员可显式 `X-Tenant-ID` 模拟其它租户（审计记录 impersonation），
  普通租户管理员不可切换。

### 4.2 JWT / Token

```json
{
  "sub": "user_id",
  "tid": "tenant_uuid",
  "aud": "tenant_uuid",
  "platform": 1,
  "roles": ["user"],
  "exp": 1799999999
}
```

改造点：

- `auth_tokens` 增加 `tenant_id`；`TokenInfo` 增加 `tenant_id`；token 生成/解析/缓存均带
  `(tenant_id, token)` 维度。
- 登录限流、验证码、IP 白名单/黑名单按 `(tenant_id, key)` 隔离；平台级限流仍可保留。
- `jwtAuthMiddleware` 解析 token 后校验 `tenant_id == requestTenant`，并把
  `TenantContext` 放入请求属性/线程上下文；`helpers.getAuthenticatedUserID` 返回带租户
  身份，业务层不得从请求体信任 `userID`/`tenant_id`。
- 管理员：`admin_accounts` 增加 `tenant_id`（平台管理员可为 NULL/0）；`/admin/login`
  与 `requireAdminCaller` 区分 platform scope 与 tenant scope。
- 验证码/密码重置：按租户用户表查询，不能跨租户按手机号匹配。

### 4.3 WS 握手

- 连接 URL（HTTP Host）解析租户，或 `?tenantID=...`/`?corpCode=...`（与 `?v=` 的
  base64 JSON 兼容）作为兜底；
- token 的 `tid` 必须与连接租户一致；
- `WSClient` 增加 `tenant_id`；注册表 key 从 `user_id` 改为
  `(tenant_id, user_id)`；
- 可靠投递、在线状态（2005 订阅）、踢线、跨副本 fanout、presence 回调均携带
  `tenant_id`；`ws_bus` 信封增加 `tid`，虚拟客户端带租户上下文；
- `ws_fanout` 的 `LISTEN/NOTIFY` 通道与消息 payload 增加 `tenant_id`，或按
  `tenant_id` 分通道/分片；接收端投递前再次校验租户。

## 5. 数据模型与存储

### 5.1 控制面表（新增）

```sql
CREATE TABLE tenants (
    tenant_id       UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    corp_code       VARCHAR(32) NOT NULL UNIQUE,      -- 企业编码，登录/邀请用
    name            VARCHAR(255) NOT NULL,
    status          SMALLINT NOT NULL DEFAULT 1,      -- 1 active / 2 suspended / 3 deleted
    isolation_mode  VARCHAR(16) NOT NULL DEFAULT 'shared', -- shared|shard|schema|silo
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE tenant_domains (
    domain     VARCHAR(255) PRIMARY KEY,
    tenant_id  UUID NOT NULL REFERENCES tenants(tenant_id),
    is_primary BOOLEAN NOT NULL DEFAULT FALSE
);

CREATE TABLE tenant_configs (
    tenant_id  UUID NOT NULL REFERENCES tenants(tenant_id),
    key        VARCHAR(128) NOT NULL,
    value      JSONB NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (tenant_id, key)
);
```

另外建议：

- `tenants_default` 默认租户固定 UUID/短码，启动时自动创建，保证升级兼容；
- `tenant_quotas`（用户/群/消息速率/存储/连接数/机器人数量等）；
- `tenant_admins` 或在 `admin_accounts` 增加 `tenant_id`；
- `tenant_audit_logs`（租户级操作审计，可按租户删除/导出）；
- `tenant_identities`（手机号/邮箱/SSO 到租户内 user 的映射，允许同手机号加入多个企业）。

### 5.2 业务表租户化

所有业务表增加 `tenant_id UUID NOT NULL`，并把唯一约束改为租户内唯一：

```sql
-- 示例
ALTER TABLE users ADD COLUMN tenant_id UUID NOT NULL DEFAULT '...default...';
ALTER TABLE users DROP CONSTRAINT users_pkey;
ALTER TABLE users ADD PRIMARY KEY (tenant_id, user_id);
CREATE UNIQUE INDEX users_tenant_phone_uq ON users(tenant_id, area_code, telephone)
    WHERE telephone <> '';

ALTER TABLE conversations ADD COLUMN tenant_id UUID NOT NULL DEFAULT '...default...';
CREATE UNIQUE INDEX conversations_tenant_owner_conv_uq
    ON conversations(tenant_id, owner_user_id, conversation_id);

ALTER TABLE groups ADD COLUMN tenant_id UUID NOT NULL DEFAULT '...default...';
-- group_members/group_requests 同理，FK 使用 (tenant_id, group_id)
```

实施注意：

1. **先加列带默认租户，再回填，再切主键/索引/外键**；迁移过程保持旧代码可运行；
2. **ID 策略**：
   - 推荐内部 `user_id`/`group_id`/`msg_id` 保持全局 UUID，OpenIM 协议/前端改动最小；
     租户隔离靠每表 `tenant_id` 和查询条件；
   - 若企业内要可读 `staff_id`，单独字段/映射，不要把可重复工号直接当全局主键；
   - 若坚持租户内短 ID，则所有派生键（会话 `si_/sg_/n_`、群、通知会话、队列 key）
     必须带租户前缀，避免跨租户碰撞。
3. **RLS 兜底（共享库）**：

```sql
ALTER TABLE messages ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation_messages ON messages
USING (tenant_id = current_setting('app.tenant_id')::uuid);
```

请求进入事务时设置 `SELECT set_config('app.tenant_id', $1, true)`（仅当前事务有效），
借出/归还连接要清理 session；zent v0.99.5 默认 `reset_session_on_release=true` 可作一层
保护，但仍需专门测试连接池复用不串租户。

4. **查询层强约束**：
   - 所有 persistence 方法显式接收租户上下文或 `tenant_id`；
   - 新 SQL 统一 `WHERE tenant_id = $N`，禁止不带租户条件的全表查询；
   - 提供租户隔离负向测试：A 租户 token 访问 B 租户的 user/message/conversation/group/
     friend/office/admin/bot/RTC 等全部返回不可见/拒绝。

### 5.3 与 zent 分片/连接池的衔接

当前 `zent_db` 使用单 `ConnPool(PostgresDriver)`（可选只读副本）；多租户扩展设计：

- 控制面查 `tenants.isolation_mode` 与租户到 DSN/pool 的映射；
- `shared`：继续单池，SQL 带 `tenant_id`；
- `shard/schema`：使用 zent `PoolSet(PostgresDriver)` + `StringShardRouter`
  （或每租户独立 `ConnPool`），增加 `zent_db.getDriverForTenant(tenant_id)`；
- `silo`：网关/API 层直接路由到独立 zim 实例，调用方无感知（DNS/网关完成）；
- `ReadWritePool` 继续按池提供只读副本；租户迁移由控制面导出/导入工具完成；
- zent `ShardedEnv`/`PooledEnv` 为测试 assembler，不作为生产路由方案。

## 6. 运行时组件租户化

| 组件 | 方案 |
|---|---|
| **Config** | 全局默认值 + `tenant_configs` 覆盖；热加载按租户 generation；租户配置读取通过 `TenantConfig`，不得直接读全局单例绕过 |
| **EventBus** | 事件 envelope 增加 `tenant_id`；emit/subscribe 带租户；async WorkerPool 任务开始时设置 `TenantContext`，结束后恢复；平台事件（tenant_created/deleted）显式单独类型 |
| **PGMQ / queue** | 固定队列可在消息 JSON 加 `tenant_id`，消费时设置上下文；高隔离需求按租户分队列或 `tenant_id % N` 分片；队列长度/指标按租户或 shard 统计 |
| **crontask / leases** | `zim_leases` 主键改 `(tenant_id, name)` 或平台任务带 `tenant_id=NULL`；清理/清理版本日志按租户分片遍历；单租户任务失败不影响其他租户 |
| **WebSocket / WS registry** | `WSClient.tenant_id`；registry key `(tenant_id, user_id)`；连接数、在线状态、kick、背景状态、2005 订阅、presence 全部带租户 |
| **ws_bus / ws_fanout** | 总线主题/envelope 带 `tenant_id`；fanout 通道 payload/过滤校验租户；跨副本推送只投本租户连接；`origin` 去重保持 |
| **Push** | FCM/APNs token 按 `(tenant_id,user_id,platform)`；离线队列 payload 带租户；DND/背景/在线判断按租户；`offline_url` 可租户级覆盖 |
| **Third / Object storage** | 对象 key 强制 `tenant/{tenant_id}/...`；可按租户映射独立 bucket/凭据；webhook 事件/payload 带租户；日志/FCM token 租户内查询 |
| **RTC** | `rtc_meetings`/participants/invites 加 `tenant_id`；LiveKit room 名加 `tenant_{id}_` 前缀；SFU token grant 带租户房间；租户级 LiveKit 配置可覆盖；录制 egress 输出前缀隔离 |
| **Admin** | 平台管理员 vs 租户管理员；封禁、注册开关、默认用户/群、版本、邀请码、IP 策略、配置中心、多管理员账号全部在租户内；`admin_accounts.tenant_id` 不为空时作用域受限 |
| **Bot** | `bot_agents` 租户内；机器人 ID/好友豁免仅在同租户生效；AI 队列/worker 设置租户上下文；每个租户可独立模型/URL/Key/配额 |
| **Core / Cache / 限流** | `TenantContext` 或线程上下文字段；token cache、登录/验证码/IP 限流、配置缓存、幂等键均带租户维度；禁止全局按 `user_id` 缓存跨租户值 |
| **Observability** | 日志带 `tenant_id`（可选采样）；审计日志按租户落库；Prometheus 不直接为每个租户建 label（基数爆炸），只保留平台级/聚合指标，租户用量走计量表 |

## 7. 模块改造清单（20 模块）

| 模块 | 必须改动 |
|---|---|
| `gateway` | Host/corp 解析中间件、登录/注册租户参数、JWT 校验 tid、错误映射、OpenAPI 租户说明、公开路径/管理路径 scoping |
| `auth` | token 带 tid、解析/缓存/限流/验证码/密码重置按租户；平台管理员与租户管理员认证 |
| `user` | users/commands/在线状态/搜索/统计按租户；注册默认部门/默认配置按租户 |
| `friend` | 好友/申请/黑名单/增量同步按租户 |
| `group` | 群/成员/角色/申请/通知/搜索/统计按租户；群 ID 生成/权限在租户内 |
| `conversation` | 会话 upsert/列表/已读/增量同步按租户 |
| `message` | 消息/seq/通知/回执/搜索/统计/热路径 SQL 全部带租户；WS/HTTP 路径保持请求 arena 与租户上下文并存 |
| `office` | 工作圈/评论/点赞/标签/收藏/未读按租户 |
| `organization` | 部门树/成员/用户映射作为租户内部组织架构；每租户独立根部门 |
| `admin` | 管理员/封禁/IP 策略/版本/默认项/邀请码/配置中心/applet 租户化；平台级管理另设 scope |
| `bot` | Agent CRUD/运行时/队列/群自动加入/回复按租户 |
| `push` | 设备 token/离线队列/DND/在线过滤/厂商分发按租户 |
| `third` | 对象存储 key 前缀/租户凭据、FCM token、日志、webhook 事件、预签名签发校验租户归属 |
| `rtc` | room/participant/invite/录制/webhook/token 租户化 |
| `queue` | 消息 envelope 带 tenant；或按租户分队列/分片 |
| `crontask` | 租约按租户；清理/同步版本日志/token 清理/队列深度/热加载按租户或平台 |
| `websocket` | 连接握手租户、连接/在线/订阅/信令/fanout 租户化 |
| `ws_fanout` / `ws_bus` | 通道/envelope/发送目标/虚拟客户端带租户；平台隔离 |
| `config` | 租户配置覆盖加载/热加载/弱密钥检查；配置中心租户作用域 |
| `db_postgres` / `zent_db` | 租户路由（shared/shard/silo）、事务租户一致、迁移按租户/全局协调、RLS session 设置 |
| `core` | TenantContext、租户感知事件/日志/指标/限流/cache key 辅助函数 |

## 8. 分期路线（作为后续扩展版本）

> 每个阶段都必须保持默认租户兼容、现有 OpenIM 协议兼容、`scripts/ci.sh`
> 全门禁与 136 项以上测试绿色；每阶段具备独立回滚开关。

### Phase 0：租户基础层（零行为变化）
- 新增 `tenants`/`tenant_domains`/`tenant_configs` 表与默认租户种子；
- `core` 增加 `TenantContext`/线程上下文；`config`/`gateway` 增加默认租户解析；
- 所有请求默认 `default` 租户，现有客户端/测试不改；
- 验收：136 项测试、ci.sh 全绿、烟测 0 泄漏。

### Phase 1：数据层隔离
- 迁移给全部业务表加 `tenant_id`（默认租户回填），调整复合主键/唯一键/FK/索引；
- persistence 方法签名强制 `tenant_id`/`TenantContext`，非租户 SQL 清理；
- 共享库加 RLS 策略与连接池 session 重置测试；
- 验收：跨租户负向 SQL 测试、租户迁移/回滚演练、现有功能回归。

### Phase 2：认证、网关、WS 与后台隔离
- Host/子域名/企业编码解析；JWT `tid`/`aud`；token/验证码/限流/审计租户化；
- WS 握手/registry/在线状态/2005 subscription/kick/presence 租户化；
- 平台管理员 vs 租户管理员，`/admin/*`、`/agent/*`、`/organization/*`、配置中心 scoping；
- 验收：租户 A/B 双向越权矩阵全部拒绝；租户专属域名 E2E；默认租户兼容。

### Phase 3：运行时隔离与租户配置
- 事件总线、PGMQ、crontask/leases、fanout/ws_bus、push、third/object storage、RTC 租户化；
- 租户配置覆盖、配额/限流、按租户计量/审计；
- 验收：多租户并发消息/群/推送/队列/定时任务测试，租户 A 的清理/队列/推送不影响 B；
- 性能基线：对比单租户同参数压测，确认租户过滤/RLS 开销可接受。

### Phase 4：大规模隔离与运营能力
- `zent_db` 接入 `PoolSet`/`StringShardRouter` 租户路由（shared → shard/schema）；
- 大客户 silo 迁移工具（租户导出/导入/校验/切换 DNS）；
- 企业注册/邀请/SSO/部门同步、数据导出、租户注销与数据删除、备份恢复；
- 外部联系人/互联互通独立模型（和控制面映射），禁止直接跨租户 JOIN 聊天数据；
- 验收：shard/schema 主从 E2E、silo 迁移演练、租户删除后残留扫描。

## 9. 关键设计决策与开放问题

1. **用户 ID 策略**：全局 UUID 主键 + 可选租户内 `staff_id` 映射，优先兼容现有
   OpenIM SDK；若必须租户内短 ID，所有会话/群/通知派生键带租户前缀。
2. **同一手机号多企业**：每企业独立 `users` 行；全局 `tenant_identities` 仅做登录/SSO
   解析，不做跨租户资料共享。
3. **平台管理员越权风险**：所有 impersonation 必须审计；租户删除走软删+延迟物理清理；
   租户级备份/导出需校验权限。
4. **RLS 与连接池**：连接 session 变量、事务边界、zent reset 行为需专项测试；失败
   fail-closed，不得回退到无租户条件查询。
5. **队列/事件/Leases 全局单例**：Phase 3 前必须完成；否则后台任务会处理错租户或
   互相阻塞；`zim_leases` 的主键变更需要迁移兼容旧数据。
6. **`sync_changes` 触发器与租户化**：版本日志触发器在数据库层写入，`tenant_id` 必须
   从行或事务上下文传递；跨租户全局版本号需重新设计或按租户独立版本序列。
7. **性能与基数**：租户条件会降低索引选择性，复合索引以 `tenant_id` 为前导列；
   Prometheus 不按租户打 label；租户限流/配额要做热点隔离。
8. **运维兼容**：现有单租户部署继续使用默认租户；`isolation_mode=silo` 可按租户部署
   独立 zim/DB，控制面只做路由与生命周期。

## 10. 非目标（本方案不包含）

- 不做跨租户共享聊天/群/好友数据（除显式外部联系人关系层）；
- 不做跨租户消息联邦或跨企业群聊（属于独立产品能力）；
- 不改变 OpenIM 客户端协议字段命名（如需租户参数，以域名/Host 优先，最小化 SDK 改动）；
- 不把多租户与多区域混为一谈：多区域方案见 [multi-region.md](multi-region.md)，
  多租户只解决业务/数据隔离；两者可组合（每租户独立 shard + 区域只读副本）。
