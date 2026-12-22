# 部署与运维手册

本文覆盖 zim 的生产部署：构建、配置、TLS、数据库、备份/恢复、滚动升级、回滚、容量与监控。

## 1. 运行模型

- **形态**：单进程 Modulith（19 个模块），HTTP `:10000` + WebSocket `:10001`。
- **必需依赖**：PostgreSQL 14+（`uuid-ossp` 提供 `uuid_generate_v4()`）。
- **可选**：PGMQ 扩展（离线推送队列；缺失时服务自动降级，启用方式见 §5.4）、RustFS/S3（预签名上传）、FCM/APNs 厂商推送（或 `[push] offline_url` 外部网关）。
- **状态**：业务状态全部在 PostgreSQL；进程内存只保留可重建的运行态（WS 连接表、10 秒 token 校验缓存、2005 在线状态订阅、指标、限流窗口）。

> **扩容**：跨实例在线推送已通过 PostgreSQL `LISTEN/NOTIFY` 实现 fanout（消息只携带 serverMsgID，接收实例回查数据库后推送本地连接）。HTTP 与 WS 均可水平扩展；无需 sticky session。事件总线、2005 在线状态订阅仍是进程内的，见 §9。

## 2. 构建

```bash
# 生产构建（ReleaseFast；登录吞吐约为 Debug 的 19 倍）
cd src
zig build -Doptimize=ReleaseFast --prefix /opt/zim
```

依赖 zmodu / zent 按 `build.zig.zon` 的路径解析（`../../../zig_ws/*`）。CI 使用固定 tag：

- zmodu `v0.43.21`
- zent `v0.99.5`
- Zig `0.17.1`

Docker 构建会自动 clone 这两个 tag（见 `Dockerfile` 的 `ZMODU_REF` / `ZENT_REF`）。

## 3. 配置

配置文件默认查找 `./config/config.yaml` 或 `../config/config.yaml`；生产用 `ZIM_CONFIG` 指定绝对路径：

```bash
export ZIM_CONFIG=/etc/zim/config.yaml
```

### 3.1 环境变量展开

配置值支持 `${NAME}`（必需）与 `${?NAME}`（可选，缺失展开为空）。**必需变量缺失时启动失败**，不会静默使用默认值：

```yaml
[database]
password: "${ZIM_DB_PASSWORD}"

[jwt]
secret: "${ZIM_JWT_SECRET}"
require_strong_secret: true

[metrics]
token: "${?ZIM_METRICS_TOKEN}"

[admin]
# 管理面凭证；留空回退到 [jwt] secret（启动告警）
secret: "${?ZIM_ADMIN_SECRET}"
```

### 3.2 关键配置

| 段 | 键 | 生产建议 |
|----|----|----------|
| `[database]` | `password` | 用 `${ZIM_DB_PASSWORD}`，不要落盘明文 |
| | `max_conns` | 每实例 20（默认）；实际占用 = `max_conns` + zent 池（`max(max_conns/2, 8)`，上限 16）。`(max_conns + zent) × 副本数` 应 < `max_connections` 的 70% |
| `[jwt]` | `secret` | ≥32 字节随机值；`require_strong_secret: true`（默认已开启）；仓库默认值/`zim-*` 前缀会被拒绝 |
| | `expiry_hours` | 24 |
| `[gateway]` | `login_policy` | 1 = 同端互踢（OpenIM 默认） |
| | `instance_id` | 每个副本唯一；空则本进程生成 |
| `[metrics]` | `token` | 非空时 `/metrics` 需要 `Authorization: Bearer` |
| `[admin]` | `secret` | 管理凭据引导源：`/admin/login`、`/auth/get_admin_token` 与内置 `admin` 账号口令共用；管理端点本身自 Phase 121 起仅认 admin token（`X-Admin-Secret` 已弃用并忽略）；**与 `[jwt] secret` 分开设置**（空 = 回退 JWT secret，启动告警） |
| `[database]` | `replica_conninfo` / `replica_sticky_ms` / `replica_lsn_wait_ms` / `replica_on_error` | 可选只读副本（libpq conninfo，空=关闭保持单主）；`ReadWritePool` + `getReadDriver()/noteWrite()` 基础设施已就绪（Phase 126，读调用点迁移 Phase 1b）；sticky 默认 1000ms，LSN 等待默认 0，副本全故障默认 `fallback_primary`；副本不可达不阻塞启动 |
| `[gateway]` | `cors_origins` | CORS 允许来源：`"*"`（默认）或逗号分隔的精确 origin；白名单模式仅回显匹配 Origin + `Vary: Origin`，其它预检返回 403 |
| `[auth]` | `ip_rate_limit` / `ip_rate_window_seconds` | 凭据端点（注册/发码/验码/改密）按客户端 IP 共享的固定窗口限流（默认 60 次 / 60 秒；0 关闭；超限返回 errCode 429）；直连部署无代理头时回退 TCP 对端地址 |
| `[bot]` | `enabled` / `timeout_ms` / `max_reply_chars` / `workers` | 自托管 bot 代理（`/agent/*`）：进程内监听发给 `bot_` 账号的单聊/群 @ 消息，调用代理配置的 OpenAI 兼容 `/chat/completions` 并以机器人账号回复 |
| `[log]` | `file` | `/var/lib/zim/logs/zim.json`；`max_size` 控制轮转 |
| `[object_storage]` | `access_key` / `secret_key` | 用 `${ZIM_S3_ACCESS_KEY}` / `${ZIM_S3_SECRET_KEY}`；`zim` / `zim-secret` 会触发启动告警 |
| | `endpoint` / `public_endpoint` | 见 §3.3；客户端直传，签名 host 必须客户端可达 |
| | `force_path_style` | RustFS/自建 `true`（默认）；AWS S3 `false` |
| `[webhook]` | `url` / `secret` | 开启前确认回调端幂等 |

### 3.3 对象存储（RustFS vs AWS S3）

对象上传是**客户端直传**：`POST /object/auth_sign` 返回预签名 URL → 客户端 `PUT` → `POST /object/access_url` 生成读取 URL。服务端不代理对象流量，因此签名 URL 中的 host 必须是**客户端可达**的地址。

| 配置 | RustFS（自建） | AWS S3 |
|------|----------------|--------|
| `endpoint` | `rustfs.internal:9000`（服务端内网地址） | `s3.<region>.amazonaws.com` |
| `force_path_style` | `true`（默认） | `false`（虚拟主机风格） |
| `region` | 任意，但需与部署一致（参与签名 scope） | 桶所在区域，如 `us-west-2` |
| `use_ssl` | 内网可 `false`；公网必须 `true` | `true` |
| `public_endpoint` | 客户端可达的 `host[:port]`（NAT/反代）；留空则用 `endpoint` | 一般留空 |

地址形态：

- `force_path_style: true` → `https://host/bucket/key`，签名 `Host: host`（RustFS/自定义端口默认）。
- `force_path_style: false` → `https://bucket.host/key`，签名 `Host: bucket.host`（AWS S3）。
- `public_endpoint` 非空时，URL 与 SigV4 的 `Host` 都使用它；`endpoint` 仅服务端内部保留。TLS 仍由 `use_ssl` 决定，证书必须覆盖 `public_endpoint` 的域名。

> 常见故障：客户端上传 403 或连接超时。若 `endpoint` 是 Docker/K8s 内部名（如 `rustfs:9000`），客户端无法解析 → 设置 `public_endpoint` 为负载均衡/反代地址（例如 `files.example.com:8443`），并确认证书与所选路径风格。

### 3.4 启动自检

- 弱 JWT secret + `require_strong_secret: true` → **拒绝启动**。
- 配置文件存在但解析失败 / 必需环境变量缺失 → **拒绝启动**（不再回退默认值）。
- 配置热加载失败 → 保留旧配置并告警，不会切到默认值。

## 4. TLS 与反向代理

zim 只监听明文 HTTP/WS，TLS 由反向代理终止。`deploy/nginx/zim.conf` 提供完整示例：

- `/` → `127.0.0.1:10000`，带 `X-Request-ID`
- `/ws` → `127.0.0.1:10001/`，`Upgrade`/`Connection` 头与 1h 读超时
- `/metrics` 仅内网网段可访问
- 登录接口独立限流（5 r/s 每 IP）

客户端地址：

```text
HTTP: https://chat.example.com
WS:   wss://chat.example.com/ws
```

## 5. 数据库

### 5.1 迁移

启动时按 `migrations/*.sql` 文件名顺序自动应用，并记录在 `schema_migrations`。迁移是幂等的；升级前先备份（§6）。

### 5.2 连接与健康

- 连接池 8–50，`PQreset` 自动重连。
- `/health`：进程 + 数据库状态（JSON，含每项检查）。
- `/live`：仅进程存活（k8s livenessProbe）。
- `/ready`：实际执行 `SELECT 1`（k8s readinessProbe / LB 健康检查）。

### 5.3 数据保留

- 消息默认保留 **30 天**（crontask 每小时清理）；撤回消息与过期 token 同步清理。
- 增量版本日志保留 **7 天**，更旧的客户端自动 full-refresh。
- 需要更长保留时，调大清理参数并评估 `messages` 表分区（当前单表 + `(conversation_id, seq)` 索引）。

### 5.4 PGMQ（可选，离线推送队列）

离线推送通过 PostgreSQL 的 `pgmq` 扩展排队（`push_notification` / `offline_push`
两个队列）。基础 compose **不安装**该扩展：服务降级运行——消息仍落库、登录后照常
同步，但离线推送不入队，首次触发时日志出现：

```json
{"event":"db_query_failed","module":"db_postgres","err":"ERROR:  schema \"pgmq\" does not exist"}
```

需要离线推送队列时叠加覆盖层（只替换 postgres 镜像；数据目录仍是 PostgreSQL 16，
可直接复用现有 `pgdata`）：

```bash
docker compose -f docker-compose.yaml -f docker-compose.pgmq.yaml up -d --build
```

- 镜像：`ghcr.io/pgmq/pg16-pgmq:v1.13.2`（官方 PGMQ 构建；用 `.env` 的
  `PGMQ_IMAGE` / `PGMQ_IMAGE_TAG` 覆盖）。
- 首次初始化（空 `pgdata`）自动执行 `deploy/postgres/pgmq/init-pgmq.sql`：
  `CREATE EXTENSION pgmq` + 创建 `push_notification` / `offline_push` 队列。
- 已初始化过的基础栈（`pgdata` 已有数据）不会重跑 init 脚本。执行一次幂等脚本：

```bash
docker compose -f docker-compose.yaml -f docker-compose.pgmq.yaml up -d
docker compose exec -T postgres psql -U zim -d zim < deploy/postgres/pgmq/init-pgmq.sql
docker compose restart zim
```

验证：

```bash
# 1) 扩展与队列存在
docker compose exec -T postgres psql -U zim -d zim \
  -c "SELECT extversion FROM pg_extension WHERE extname = 'pgmq';" \
  -c "SELECT queue_name FROM pgmq.list_queues();"

# 2) 触发一次离线消息（收件人没有 WS 连接）后队列长度 +1
docker compose exec -T postgres psql -U zim -d zim \
  -c "SELECT queue_length FROM pgmq.metrics('offline_push');"

# 3) crontask 每 5 分钟上报一次深度
curl -fsS http://127.0.0.1:10000/metrics | grep zim_queue_depth
```

说明：

- 扩展缺失时 `zim_queue_depth` 为 0，push worker 不消费队列；未配置
  `[push] offline_url` 或 FCM/APNs 时队列只堆积、不投递，属于预期（消息本身不受影响）。
- PGMQ 是纯 PostgreSQL 扩展，无需额外进程；多副本共享同一队列，天然竞争消费（§9）。
- 只想验证而不想换镜像时，也可在任意已装 `pgmq` 的 PostgreSQL 上执行
  `deploy/postgres/pgmq/init-pgmq.sql`（systemd 部署同理）。
- 镜像的 PostgreSQL 主版本必须与基础栈 / 现有 `pgdata` 一致（默认 16；升级
  PostgreSQL 大版本时同步改 `PGMQ_IMAGE`）。
- **与 PITR 覆盖层叠加（§6）**：`docker-compose.pitr.yaml` 现在直接以 PGMQ 官方镜像
  为基底安装 WAL-G，并挂载同一份 `init-pgmq.sql`，两者不再互斥。叠加时把 PGMQ
  文件放在前面、PITR 文件放在最后（PITR 决定最终 postgres `image`/`build`）：

  ```bash
  docker compose -f docker-compose.yaml \
    -f docker-compose.pgmq.yaml -f docker-compose.pitr.yaml up -d --build
  ```

  验证同时生效：

  ```bash
  docker compose -f docker-compose.yaml \
    -f docker-compose.pgmq.yaml -f docker-compose.pitr.yaml \
    exec -T postgres sh -c \
    'wal-g --version && psql -U zim -d zim -c "SELECT queue_name FROM pgmq.list_queues();"'
  ```

## 6. 备份与恢复

```bash
# 备份（校验 + 轮转 + 可选 S3）
DATABASE_URL=postgres://zim:***@db:5432/zim \
  BACKUP_DIR=/var/backups/zim RETENTION_DAYS=14 \
  scripts/backup.sh

# 恢复（会覆盖目标库）
CONFIRM=yes DATABASE_URL=postgres://zim:***@db:5432/zim \
  scripts/restore.sh /var/backups/zim/zim-20261202T030000Z.dump
```

建议：

- 每日全量 + WAL 归档（PITR），`archive_timeout=60` 下 RPO ≤ 60s；完整方案见 `docs/pitr.md`：
  `deploy/postgres/pitr/`（WAL-G 配置、basebackup/restore/retention、
  `docker-compose.pitr.yaml`）。快速启用：
  ```bash
  PITR=1 PGDATA=/var/lib/postgresql/16/main scripts/backup.sh
  ```
- 备份与数据库分离存储（对象存储/另一可用区）。
- 每季度做一次**恢复演练**（`docs/pitr.md` §6），并记录恢复耗时。

## 7. 部署

### 7.1 systemd

```bash
useradd --system --home /var/lib/zim zim
install -d -o zim -g zim /opt/zim /etc/zim /var/lib/zim/logs
install -m 0755 zig-out/bin/zim /opt/zim/zim
# Production config: every secret comes from the env file. Do not deploy the
# repository's local-dev config/config.yaml unchanged (it contains a dev JWT).
install -m 0644 deploy/config/docker.yaml /etc/zim/config.yaml
# Adjust [database] host to localhost for a local PostgreSQL, then fill:
install -m 0600 deploy/systemd/zim.env /etc/zim/zim.env   # ZIM_DB_PASSWORD / ZIM_JWT_SECRET / ZIM_ADMIN_SECRET / ZIM_S3_*
install -m 0644 deploy/systemd/zim.service /etc/systemd/system/zim.service
systemctl daemon-reload && systemctl enable --now zim
```

### 7.2 Docker Compose

```bash
cp .env.example .env       # 必填：POSTGRES_PASSWORD / ZIM_JWT_SECRET / ZIM_ADMIN_SECRET
$EDITOR .env               # 可选：ZIM_S3_*、LIVEKIT_*、端口、资源上限
docker compose up -d --build
docker compose ps          # healthy = /ready passed

# 可选管理控制台（静态站点，:8080；浏览器直连宿主 :10000）
docker compose --profile admin up -d --build

# PITR 覆盖层（WAL-G 归档），与基础文件组合使用
docker compose -f docker-compose.yaml -f docker-compose.pitr.yaml config

# PGMQ 覆盖层（离线推送队列，可选），与基础文件组合使用；详见 §5.4
docker compose -f docker-compose.yaml -f docker-compose.pgmq.yaml config

# PITR + PGMQ 叠加（PGMQ 在前，PITR 最后；两者已可同时使用）
docker compose -f docker-compose.yaml \
  -f docker-compose.pgmq.yaml -f docker-compose.pitr.yaml config
```

默认包含：`restart: unless-stopped`、postgres/zim/admin 健康检查、json-file
日志轮转（`LOG_MAX_SIZE` / `LOG_MAX_FILE`）、容器资源上限（`*_MEM_LIMIT` /
`*_CPUS`）、`stop_grace_period`（zim 45s，覆盖 40s 优雅停机）以及
`depends_on: service_healthy` 启动顺序。所有变量见 `.env.example`。

## 8. 升级与回滚

**滚动升级（单活拓扑）**

1. `scripts/backup.sh`
2. 构建新二进制（`ReleaseFast`）
3. 停旧进程（SIGTERM，最多 40s 优雅停机；WS 客户端会自动重连）
4. 启动新进程；迁移自动应用
5. 验证 `/ready`、`/health`、一次登录 + 发消息 + WS 1001

**回滚**

- 代码：切回上一版二进制。
- 数据：迁移只向前。若新版本已写入不兼容数据，用 `scripts/restore.sh` 回到升级前备份（会丢失升级后写入）。

## 9. 容量与高可用

| 部署 | 适用 | 说明 |
|------|------|------|
| 单实例 | 内网 / <1k 在线 | 最简单；重启期间 WS 断连自动重连 |
| 单活 + LB 故障切换 | 1k–1w 在线 | 最简单；HTTP 可多副本 |
| 多副本（任意路由） | ≥1k 在线 | 在线推送经 `pg_notify('zim_ws_push')` 跨实例投递，无需 sticky |

完整的 3 副本 compose + nginx 拓扑、连接预算与实测结果见
[`docs/cluster-deployment.md`](cluster-deployment.md)。要点：副本提升的是**并发
上限**（单副本 zent 池 12 个写事务，超出即 `PoolExhausted`），消息吞吐受共享
PostgreSQL 限制；上线前务必应用 `022_messages_server_msg_id_index.sql`。

跨副本机制：

- 发送实例只向**本机没有连接**的接收者发布通知（单聊 1 个，群聊按 120 个用户 ID 分块，避开 NOTIFY 8KB 上限）。
- 接收实例按 `server_msg_id` 回查 `messages`，只推给本机持有的连接。
- 通知带 `origin`，发送实例跳过自己的回声。
- 管理员封禁的踢线同样跨实例广播。
- **crontask** 用 `zim_leases` 表做单实例选举：每次任务先抢 10 分钟租约，崩溃后租约过期由其他实例接管。
- **2005 在线状态订阅**仍是进程内订阅；跨实例的在线状态通过 `user_online_status` 表读取（连接断开时更新）。
- **离线推送队列**（PGMQ）是竞争消费：一个离线消息只会被一个实例投递，符合预期。
- **文件上传**走对象存储预签名 URL，不经过 zim 进程，带宽不随副本数线性增长。

## 10. 监控与告警

| 指标 | 含义 | 建议告警 |
|------|------|----------|
| `zim_http_requests_total` | 请求量 | 5xx 比例 > 1% |
| `zim_http_request_duration_seconds` | 延迟直方图 | p99 > 500ms |
| `zim_ws_connections` | 在线 WS 连接 | 突降（实例掉线） |
| `zim_messages_sent_total` | 发送量 | 突降 50% |
| `zim_queue_depth` | PGMQ 堆积 | > 10k 持续 10 分钟 |
| `zim_db_query_duration_seconds` | DB 延迟 | p99 > 100ms |

日志：

- 每请求一行 JSON（`event=http_request`，含 `request_id`），可经 nginx `X-Request-ID` 贯穿。
- 慢查询 `event=db_slow_query`（≥200ms）。
- 启动 `event=zim_startup`（版本 / 框架版本）。

## 11. 故障排查

| 现象 | 排查 |
|------|------|
| 启动即退出 | 看 stderr：弱 JWT secret、缺失 `${ENV}`、配置解析失败 |
| `/ready` 503 | PostgreSQL 不可达 / 连接池耗尽（看 `db_conn_failed`） |
| WS 握手 401/断开 | token 过期；反向代理未透传 `Upgrade`/`Connection` |
| 登录慢 | PBKDF2 固有成本；确认使用 ReleaseFast，检查登录限流 |
| 消息延迟 | `zim_queue_depth`、`db_slow_query`、连接池 `max_conns` |
| 推送丢失（多副本） | 见 §9：跨实例在线推送尚未 fanout |

## 12. 上线检查清单

- [ ] `require_strong_secret: true` 且 secret 随机 ≥32 字节
- [ ] `[metrics] token` 已设置，`/metrics` 仅内网可达
- [ ] TLS 已启用，HTTP 强制跳转 HTTPS
- [ ] 数据库密码来自环境变量，配置文件权限 0600
- [ ] 备份任务 + 恢复演练完成
- [ ] `/live` `/ready` 接入编排系统
- [ ] 日志落盘 + 轮转 + 采集
- [ ] 压测：目标在线数的 1.5 倍连接 + 24h soak
- [ ] 升级/回滚演练完成
