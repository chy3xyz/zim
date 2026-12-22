pub const DatabaseConfig = struct {
    host: []const u8,
    port: u16,
    name: []const u8,
    user: []const u8,
    password: []const u8,
    max_conns: u32,
    min_conns: u32,
    /// Optional streaming replica libpq conninfo, e.g.
    /// "host=10.0.0.2 port=5432 dbname=zim user=zim password=...". Empty = no replica.
    replica_conninfo: []const u8 = "",
    /// Read-your-writes sticky window on the primary after a local write (ms).
    replica_sticky_ms: u32 = 1000,
    /// After noteWrite, wait up to this many ms for replica apply (0 = off).
    replica_lsn_wait_ms: u32 = 0,
    /// "fallback_primary" | "fail" | "retry_other_replica".
    replica_on_error: []const u8 = "fallback_primary",
};

pub const GatewayConfig = struct {
    host: []const u8,
    http_port: u16,
    ws_port: u16,
    /// OpenIM multi-terminal login policy:
    /// 0=DefaultNotKick 1=AllLoginButSameTermKick 2=SingleTerminalLogin
    /// 3=WebAndOther 4=AllLoginButSameClassKick 5=PCAndOther 6=Customize
    login_policy: u8 = 1,
    /// Per-IP WebSocket handshakes per second. Raise behind a trusted proxy
    /// (or lower it for a public edge); 0 keeps the 30/s default.
    ws_handshake_rate: u32 = 30,
    /// Hard cap on concurrent WS connections on this replica. 0 = unlimited.
    /// Over the limit the handshake is answered with HTTP 503 (keeps an accept
    /// flood from exhausting fds/memory); raise for the 10k/instance shape.
    ws_max_connections: u32 = 20_000,
    /// Shared 4 KiB WS read-buffer pool size. Buffers are reused across
    /// connections, so this bounds per-connection buffer churn instead of
    /// allocating/freeing 4 KiB per live socket. 0 = per-connection alloc.
    /// **Default 0**: zmodu's `BufferPool.acquire` uses a cancelable mutex —
    /// under contention the wait can surface `error.Canceled`, and the WS read
    /// loop treats any pool error as fatal (closes the connection). Keep 0
    /// until zmodu makes the acquire non-cancelable.
    ws_buffer_pool: u32 = 0,
    /// Stable identity for this replica. Auto-generated when empty; used by
    /// cross-replica WebSocket fanout to skip the origin instance.
    instance_id: []const u8 = "",
    /// WS client-frame dispatch path (Phase 2 of the connection/business
    /// split, see docs/architecture-split.md):
    ///   `"inline"` (default) — frames run the business handler in-process.
    ///   `"bus"` — reqIdentifier frames are published to the zmodu cluster
    ///   bus (`zim_req`) and answered via `zim_resp_<origin>`; requires
    ///   `[cluster] fanout = "zmodu"` (anything else falls back to inline
    ///   with a startup warning).
    ws_dispatch: []const u8 = "inline",
    /// Bus-mode logic target: the cluster node id whose logic workers run
    /// this replica's client frames. Empty = this replica itself. Set it on
    /// a pure comet to route frames to a dedicated logic node.
    ws_logic_node: []const u8 = "",
    /// Deployment region label (e.g. "eu-west-1"). Empty by default; surfaced
    /// in the startup log and /health so multi-region routing can be verified.
    region: []const u8 = "",
    /// CORS allowed origins: "*" (default, any origin) or a comma-separated
    /// allowlist of exact origins (scheme://host[:port]). In allowlist mode
    /// only matching Origin requests get Access-Control-Allow-Origin
    /// (reflected) plus `Vary: Origin`; preflights from any other origin get
    /// HTTP 403. Empty also means "*" for backward compatibility.
    cors_origins: []const u8 = "*",
};

pub const JwtConfig = struct {
    /// When true, startup fails if the JWT secret is still the shipped default.
    require_strong_secret: bool = false,
    secret: []const u8,
    expiry_hours: u32,
};

pub const MetricsConfig = struct {
    /// When set, `/metrics` requires `Authorization: Bearer <token>` (or
    /// `?token=`). Empty keeps it public for local Prometheus scrapes.
    token: []const u8 = "",
};

pub const AdminConfig = struct {
    /// Shared secret for the `X-Admin-Secret` header on the admin surface.
    ///
    /// Empty (the default) falls back to `[jwt] secret` for backward
    /// compatibility; startup logs a warning recommending a separate value so
    /// leaking the token signer does not also grant admin rights.
    secret: []const u8 = "",
};

pub const RedisConfig = struct {
    host: []const u8,
    port: u16,
    password: []const u8,
    db: u32,
};

pub const QueueConfig = struct {
    poll_timeout_ms: u32,
};

pub const ObjectStorageConfig = struct {
    endpoint: []const u8,
    access_key: []const u8,
    secret_key: []const u8,
    bucket: []const u8,
    region: []const u8,
    use_ssl: bool,
    /// true: `scheme://host/bucket/key` (RustFS/custom endpoints, default).
    /// false: `scheme://bucket.host/key` (AWS S3 virtual-host style).
    force_path_style: bool = true,
    /// Optional client-reachable `host[:port]`. When set, presigned URLs are
    /// signed for and point at this host instead of `endpoint`.
    public_endpoint: []const u8 = "",
};

pub const AuthConfig = struct {
    /// DEV ONLY: return the generated verification code in the HTTP response.
    /// Must stay false in production.
    expose_verification_code: bool = false,
    /// External SMS/email gateway. Receives
    /// {phoneNumber,email,areaCode,code}; a 2xx response confirms delivery.
    code_delivery_url: []const u8 = "",
    code_delivery_secret: []const u8 = "",
    code_delivery_timeout_ms: u32 = 5000,
    /// Per-IP limit for credential endpoints (/account/register,
    /// /account/code/send, /account/code/verify, /account/password/reset)
    /// within ip_rate_window_seconds. 0 disables; unknown IP is skipped.
    ip_rate_limit: u32 = 60,
    ip_rate_window_seconds: u32 = 60,
};

pub const PushConfig = struct {
    /// External push gateway endpoint. The worker POSTs the queued JSON
    /// envelope here and deletes the queue item only on a 2xx response.
    /// Empty = delivery disabled; queued notifications are retained.
    offline_url: []const u8 = "",
    offline_secret: []const u8 = "",
    timeout_ms: u32 = 5000,

    // ── Vendor delivery (FCM HTTP v1 + APNs token auth) ──────────
    // When `offline_url` is empty and a vendor below is configured, the
    // worker delivers queued offline pushes directly to FCM/APNs for every
    // device token stored in `fcm_tokens` (platform_id selects the vendor).
    /// Google service-account JSON: either an inline JSON document or a path
    /// to the downloaded key file. Needs `client_email`, `private_key`.
    fcm_service_account_json: []const u8 = "",
    /// Firebase project id used in the HTTP v1 send URL. Required with FCM.
    fcm_project_id: []const u8 = "",
    /// APNs provider auth key (.p8, ES256). Empty disables APNs delivery.
    apns_key_path: []const u8 = "",
    apns_key_id: []const u8 = "",
    apns_team_id: []const u8 = "",
    /// App bundle id (`apns-topic`).
    apns_topic: []const u8 = "",
    /// Apple sandbox gateway (`api.sandbox.push.apple.com`) when true.
    apns_use_sandbox: bool = false,
    /// Timeout for vendor HTTP/subprocess calls (curl, openssl).
    vendor_timeout_ms: u32 = 5000,
};

pub const WebhookConfig = struct {
    url: []const u8,
    secret: []const u8,
    enabled: bool,
    /// Message content-type filter (Go filterMsg): comma-separated single
    /// values or "start-end" intervals, e.g. "101,201-210". Empty = no filter.
    allowed_types: []const u8 = "",
    denied_types: []const u8 = "",
    /// When non-empty, type filtering only applies to messages whose sender
    /// or receiver is in this comma-separated user-id list (Go attentionIds).
    attention_ids: []const u8 = "",
    /// Before-send sync callback (Go callbackBeforeSendMsg): when non-empty,
    /// single/group message sends POST the message here and the JSON response
    /// gates the send (errCode != 0 → reject; "content" field → replace).
    before_send_url: []const u8 = "",
    /// Generic Before callback endpoint for user/friend/group/message mutation
    /// hooks. Request body: {eventType,payload}. errCode != 0 rejects.
    before_url: []const u8 = "",
    before_timeout_ms: u32 = 3000,
};

/// RTC media plane (SFU). LiveKit-first, SFU-agnostic: the gateway only needs
/// the SFU's HTTP API base and an API key/secret pair. An empty `sfu_url`
/// keeps the deployment signalling-only (join still works, no sfuToken).
pub const RtcConfig = struct {
    /// SFU HTTP API base, e.g. `https://livekit.example.com` (no trailing slash
    /// required). The LiveKit Twirp paths are appended by rtc_sfu.zig.
    sfu_url: []const u8 = "",
    api_key: []const u8 = "",
    api_secret: []const u8 = "",
    /// Access-token lifetime in seconds (default 6 hours).
    token_ttl_seconds: u32 = 6 * 60 * 60,
    /// Shared secret the SFU webhook bridge must send in `X-SFU-Secret`.
    /// Empty disables the webhook endpoint (503).
    webhook_secret: []const u8 = "",
};

/// Cross-replica WebSocket fanout transport (evaluation prototype, see
/// `docs/zmodu-cluster-evaluation.md`).
///
/// `fanout = "postgres"` (default) keeps the LISTEN/NOTIFY path in
/// `modules/ws_fanout.zig`; `"zmodu"` switches it to zmodu's
/// `DistributedEventBus` (TCP, optionally HMAC-authenticated) and carries the
/// message body inline so the receiving replica does not re-read `messages`.
/// Self-hosted bot agents (Phase 121, `/agent/*` + in-process AI replies).
pub const BotConfig = struct {
    /// Master switch for the message_sent -> AI reply pipeline.
    enabled: bool = true,
    /// Per-request timeout for the OpenAI-compatible chat completions call.
    timeout_ms: u32 = 30_000,
    /// Upper bound on a stored bot reply (UTF-8 code points); longer answers
    /// are truncated so a runaway model cannot blow up a message.
    max_reply_chars: u32 = 4000,
    /// Worker threads answering bot messages (1..8).
    workers: u32 = 2,
};

pub const ClusterConfig = struct {
    /// `"postgres"` | `"zmodu"`. Anything else falls back to `"postgres"` with
    /// a startup warning.
    fanout: []const u8 = "postgres",
    /// This replica's id on the cluster bus. Empty → `[gateway] instance_id`,
    /// then a generated `zim-<hex>` id.
    node_id: []const u8 = "",
    /// Cluster bus listen port. Dedicated to the bus; must differ from
    /// `[gateway] http_port` / `ws_port` on every replica.
    port: u16 = 17000,
    /// Comma-separated static peers, `"<id>@<host>:<port>"` (the `@<id>` is
    /// required — a bus peer keyed by host cannot be matched to its id).
    peers: []const u8 = "",
    /// 32-byte pre-shared key as 64 hex chars. Empty = unauthenticated bare
    /// frames (development only; startup warns).
    secret: []const u8 = "",
    /// Reconnect sweep interval for peers whose socket dropped.
    reconnect_ms: u32 = 5000,
    /// Per-peer outbound write bound. The bus holds one global peer-registry
    /// lock across the fan-out, so a peer that stops reading must fail fast
    /// (its failure counter then quarantines it) instead of parking every
    /// publish for the bus default of 5 000 ms. 0 keeps the bus default.
    send_timeout_ms: u32 = 500,
};

pub const Config = struct {
    database: DatabaseConfig,
    gateway: GatewayConfig,
    jwt: JwtConfig,
    metrics: MetricsConfig = .{},
    admin: AdminConfig = .{},
    auth: AuthConfig = .{},
    redis: RedisConfig,
    queue: QueueConfig,
    object_storage: ObjectStorageConfig,
    push: PushConfig = .{},
    webhook: WebhookConfig,
    rtc: RtcConfig = .{},
    log: LogConfig = .{},
    cluster: ClusterConfig = .{},
    bot: BotConfig = .{},
};

pub const LogConfig = struct {
    /// JSON log file path (empty = stderr only). Rotates to `<file>.1`.
    file: []const u8 = "",
    /// Rotation threshold in bytes.
    max_size: u64 = 64 * 1024 * 1024,
};
