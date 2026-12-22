const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const model = @import("model.zig");

// Track heap-allocated config strings so the module can release them on
// shutdown (SafeAllocator reports them as leaks otherwise). Old generations
// are retired rather than freed on reload: background workers may still hold
// slices returned by getConfig() after the lock is released.
var g_cfg_allocations: ?std.ArrayList([]const u8) = null;
var g_cfg_retired: ?std.ArrayList([]const u8) = null;
/// Set by main.zig before the config module starts. Enables `ZIM_CONFIG` and
/// `${ENV_VAR}` expansion without libc getenv (Zig 0.17 passes env via Init).
var g_environ: ?*const std.process.Environ.Map = null;

pub fn setEnviron(map: *const std.process.Environ.Map) void {
    g_environ = map;
}

/// Expand `${NAME}` (and `${?NAME}` for optional) from the process environment.
/// An unset required variable is an error — silently substituting a default
/// would ship a production config with the wrong database password.
pub fn expandEnv(allocator: std.mem.Allocator, content: []const u8, env: ?*const std.process.Environ.Map) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < content.len) {
        if (content[i] == '$' and i + 1 < content.len and content[i + 1] == '{') {
            const end = std.mem.indexOfScalarPos(u8, content, i + 2, '}') orelse {
                try out.append(allocator, content[i]);
                i += 1;
                continue;
            };
            const raw = content[i + 2 .. end];
            const optional = raw.len > 0 and raw[0] == '?';
            const name = if (optional) raw[1..] else raw;
            const value = if (env) |m| m.get(name) else null;
            if (value) |v| {
                try out.appendSlice(allocator, v);
            } else if (!optional) {
                // The caller logs with config context; keep the error log
                // count at zero so test runs stay clean.
                return error.MissingEnvironmentVariable;
            }
            i = end + 1;
            continue;
        }
        try out.append(allocator, content[i]);
        i += 1;
    }
    return out.toOwnedSlice(allocator);
}

pub fn configPathOverridePublic() ?[]const u8 {
    return configPathOverride();
}

fn configPathOverride() ?[]const u8 {
    const env = g_environ orelse return null;
    const path = env.get("ZIM_CONFIG") orelse return null;
    return if (path.len == 0) null else path;
}

pub fn initConfigAllocations(allocator: std.mem.Allocator) void {
    _ = allocator;
    if (g_cfg_allocations != null) return;
    g_cfg_allocations = std.ArrayList([]const u8).empty;
}

pub fn deinitConfigAllocations(allocator: std.mem.Allocator) void {
    if (g_cfg_allocations) |*list| {
        for (list.items) |s| {
            if (s.len > 0) allocator.free(s);
        }
        list.deinit(allocator);
    }
    g_cfg_allocations = null;
    if (g_cfg_retired) |*list| {
        for (list.items) |s| {
            if (s.len > 0) allocator.free(s);
        }
        list.deinit(allocator);
    }
    g_cfg_retired = null;
}

/// Move the current generation to the retired list. Safe for readers that
/// captured slices before a reload; all generations are freed at shutdown.
pub fn retireConfigAllocations(allocator: std.mem.Allocator) void {
    const current = g_cfg_allocations orelse return;
    if (g_cfg_retired == null) g_cfg_retired = std.ArrayList([]const u8).empty;
    if (g_cfg_retired) |*retired| {
        retired.appendSlice(allocator, current.items) catch {
            // On OOM keep the generation in place; reload will fail and retain
            // the old config rather than freeing live strings.
            return;
        };
    }
    var old = current;
    old.deinit(allocator);
    g_cfg_allocations = null;
}

fn dupeStr(allocator: std.mem.Allocator, s: []const u8) ![]const u8 {
    const d = try allocator.dupe(u8, s);
    if (g_cfg_allocations) |*list| {
        list.append(allocator, d) catch {};
    }
    return d;
}

pub const ConfigService = struct {
    pub fn defaultConfig() model.Config {
        return model.Config{
            .database = .{
                .host = "localhost",
                .port = 5432,
                .name = "zim",
                .user = "n0x",
                .password = "",
                .max_conns = 100,
                .min_conns = 10,
            },
            .gateway = .{
                .host = "0.0.0.0",
                .http_port = 10000,
                .ws_port = 10001,
                .login_policy = 1,
                .ws_handshake_rate = 30,
                .ws_max_connections = 20_000,
                .ws_buffer_pool = 0,
                .instance_id = "",
                .region = "",
                .ws_dispatch = "inline",
                .ws_logic_node = "",
            },
            .jwt = .{
                .secret = "zim-secret-change-in-production",
                .expiry_hours = 7 * 24,
                // Secure by default: a shipped/blank secret refuses to start.
                .require_strong_secret = true,
            },
            .metrics = .{ .token = "" },
            .admin = .{ .secret = "" },
            .auth = .{
                .expose_verification_code = false,
                .code_delivery_url = "",
                .code_delivery_secret = "",
                .code_delivery_timeout_ms = 5000,
            },
            .redis = .{
                .host = "localhost",
                .port = 6379,
                .password = "",
                .db = 0,
            },
            .queue = .{
                .poll_timeout_ms = 5000,
            },
            .object_storage = .{
                .endpoint = "localhost:9000",
                .access_key = "zim",
                .secret_key = "zim-secret",
                .bucket = "zim-files",
                .region = "us-east-1",
                .use_ssl = false,
                // RustFS/custom endpoints default to path-style; AWS S3 users
                // set false for virtual-host addressing.
                .force_path_style = true,
                .public_endpoint = "",
            },
            .push = .{
                .offline_url = "",
                .offline_secret = "",
                .timeout_ms = 5000,
                .fcm_service_account_json = "",
                .fcm_project_id = "",
                .apns_key_path = "",
                .apns_key_id = "",
                .apns_team_id = "",
                .apns_topic = "",
                .apns_use_sandbox = false,
                .vendor_timeout_ms = 5000,
            },
            .webhook = .{
                .url = "",
                .secret = "",
                .enabled = false,
                .allowed_types = "",
                .denied_types = "",
                .attention_ids = "",
                .before_send_url = "",
                .before_url = "",
                .before_timeout_ms = 3000,
            },
            .rtc = .{},
            .log = .{},
            .cluster = .{},
            .bot = .{},
        };
    }

    pub fn loadConfig(allocator: std.mem.Allocator) !model.Config {
        const default_paths = &[_][]const u8{ "config/config.yaml", "../config/config.yaml" };
        const override = configPathOverride();
        const paths: []const []const u8 = if (override) |p| &.{p} else default_paths;
        var content: ?[]u8 = null;
        const io = core.getIo();
        const dir = std.Io.Dir.cwd();
        for (paths) |path| {
            const st = dir.statFile(io, path, .{}) catch continue;
            if (st.size > 1024 * 64) continue;
            const buf = allocator.alloc(u8, @intCast(st.size)) catch continue;
            const read = dir.readFile(io, path, buf) catch {
                allocator.free(buf);
                continue;
            };
            if (read.len != st.size) {
                allocator.free(buf);
                continue;
            }
            content = buf;
            break;
        }
        if (content == null) return error.ConfigFileNotFound;
        const raw = content.?;
        defer allocator.free(raw);

        // Expand `${ENV}` before parsing: secrets stay out of the file.
        const c = try expandEnv(allocator, raw, g_environ);
        defer allocator.free(c);

        var cfg = defaultConfig();
        // zmodu YamlParser — INI-style `[section]` headers (canonical)
        if (!try applyYaml(allocator, c, &cfg)) {
            // Legacy fallback: indented YAML sections
            try applyLegacy(allocator, c, &cfg);
        }
        return cfg;
    }
};

/// zmodu YamlParser path: flat `section.key` -> config value.
fn applyYaml(allocator: std.mem.Allocator, content: []const u8, cfg: *model.Config) !bool {
    var parser = zmodu.YamlParser.init(allocator);
    var map = parser.parse(content) catch return false;
    defer parser.deinitMap(&map);
    if (map.count() == 0) return false;

    // Indented YAML has no `[section]` headers: YamlParser drops the
    // section prefix (it treats `push:` as an empty value/array key), so the
    // map contains flat keys like `offline_url`. Hand that shape to the
    // legacy parser instead of silently ignoring the whole file.
    var has_section_key = false;
    var it = map.iterator();
    while (it.next()) |entry| {
        if (std.mem.indexOfScalar(u8, entry.key_ptr.*, '.') != null) {
            has_section_key = true;
            break;
        }
    }
    if (!has_section_key) return false;

    if (map.get("database.host")) |v| cfg.database.host = try dupeStr(allocator, v);
    if (map.get("database.port")) |v| cfg.database.port = parseUInt(u16, v, cfg.database.port);
    if (map.get("database.name")) |v| cfg.database.name = try dupeStr(allocator, v);
    if (map.get("database.user")) |v| cfg.database.user = try dupeStr(allocator, v);
    if (map.get("database.password")) |v| cfg.database.password = try dupeStr(allocator, v);
    if (map.get("database.max_conns")) |v| cfg.database.max_conns = parseUInt(u32, v, cfg.database.max_conns);
    if (map.get("database.min_conns")) |v| cfg.database.min_conns = parseUInt(u32, v, cfg.database.min_conns);
    if (map.get("database.replica_conninfo")) |v| cfg.database.replica_conninfo = try dupeStr(allocator, v);
    if (map.get("database.replica_sticky_ms")) |v| cfg.database.replica_sticky_ms = parseUInt(u32, v, cfg.database.replica_sticky_ms);
    if (map.get("database.replica_lsn_wait_ms")) |v| cfg.database.replica_lsn_wait_ms = parseUInt(u32, v, cfg.database.replica_lsn_wait_ms);
    if (map.get("database.replica_on_error")) |v| cfg.database.replica_on_error = try dupeStr(allocator, v);

    if (map.get("gateway.host")) |v| cfg.gateway.host = try dupeStr(allocator, v);
    if (map.get("gateway.http_port")) |v| cfg.gateway.http_port = parseUInt(u16, v, cfg.gateway.http_port);
    if (map.get("gateway.ws_port")) |v| cfg.gateway.ws_port = parseUInt(u16, v, cfg.gateway.ws_port);
    if (map.get("gateway.login_policy")) |v| cfg.gateway.login_policy = parseUInt(u8, v, cfg.gateway.login_policy);
    if (map.get("gateway.ws_handshake_rate")) |v| cfg.gateway.ws_handshake_rate = parseUInt(u32, v, cfg.gateway.ws_handshake_rate);
    if (map.get("gateway.ws_max_connections")) |v| cfg.gateway.ws_max_connections = parseUInt(u32, v, cfg.gateway.ws_max_connections);
    if (map.get("gateway.ws_buffer_pool")) |v| cfg.gateway.ws_buffer_pool = parseUInt(u32, v, cfg.gateway.ws_buffer_pool);
    if (map.get("gateway.instance_id")) |v| cfg.gateway.instance_id = try dupeStr(allocator, v);
    if (map.get("gateway.region")) |v| cfg.gateway.region = try dupeStr(allocator, v);
    if (map.get("gateway.ws_dispatch")) |v| cfg.gateway.ws_dispatch = try dupeStr(allocator, v);
    if (map.get("gateway.ws_logic_node")) |v| cfg.gateway.ws_logic_node = try dupeStr(allocator, v);
    if (map.get("gateway.cors_origins")) |v| cfg.gateway.cors_origins = try dupeStr(allocator, v);

    if (map.get("jwt.secret")) |v| cfg.jwt.secret = try dupeStr(allocator, v);
    if (map.get("jwt.expiry_hours")) |v| cfg.jwt.expiry_hours = parseUInt(u32, v, cfg.jwt.expiry_hours);
    if (map.get("jwt.require_strong_secret")) |v| cfg.jwt.require_strong_secret = std.mem.eql(u8, std.mem.trim(u8, v, " \t\r\n\"'"), "true");
    if (map.get("metrics.token")) |v| cfg.metrics.token = try dupeStr(allocator, v);
    if (map.get("admin.secret")) |v| cfg.admin.secret = try dupeStr(allocator, v);

    if (map.get("auth.expose_verification_code")) |v| cfg.auth.expose_verification_code = std.mem.eql(u8, std.mem.trim(u8, v, " \t\r\n\"'"), "true");
    if (map.get("auth.code_delivery_url")) |v| cfg.auth.code_delivery_url = try dupeStr(allocator, v);
    if (map.get("auth.code_delivery_secret")) |v| cfg.auth.code_delivery_secret = try dupeStr(allocator, v);
    if (map.get("auth.code_delivery_timeout_ms")) |v| cfg.auth.code_delivery_timeout_ms = parseUInt(u32, v, cfg.auth.code_delivery_timeout_ms);
    if (map.get("auth.ip_rate_limit")) |v| cfg.auth.ip_rate_limit = parseUInt(u32, v, cfg.auth.ip_rate_limit);
    if (map.get("auth.ip_rate_window_seconds")) |v| cfg.auth.ip_rate_window_seconds = parseUInt(u32, v, cfg.auth.ip_rate_window_seconds);

    if (map.get("redis.host")) |v| cfg.redis.host = try dupeStr(allocator, v);
    if (map.get("redis.port")) |v| cfg.redis.port = parseUInt(u16, v, cfg.redis.port);
    if (map.get("redis.password")) |v| cfg.redis.password = try allocator.dupe(u8, v);
    if (map.get("redis.db")) |v| cfg.redis.db = parseUInt(u32, v, cfg.redis.db);

    if (map.get("queue.poll_timeout_ms")) |v| cfg.queue.poll_timeout_ms = parseUInt(u32, v, cfg.queue.poll_timeout_ms);

    if (map.get("object_storage.endpoint")) |v| cfg.object_storage.endpoint = try dupeStr(allocator, v);
    if (map.get("object_storage.access_key")) |v| cfg.object_storage.access_key = try dupeStr(allocator, v);
    if (map.get("object_storage.secret_key")) |v| cfg.object_storage.secret_key = try dupeStr(allocator, v);
    if (map.get("object_storage.bucket")) |v| cfg.object_storage.bucket = try dupeStr(allocator, v);
    if (map.get("object_storage.region")) |v| cfg.object_storage.region = try dupeStr(allocator, v);
    if (map.get("object_storage.use_ssl")) |v| cfg.object_storage.use_ssl = std.mem.eql(u8, std.mem.trim(u8, v, " \t\r\n"), "true");
    if (map.get("object_storage.force_path_style")) |v| cfg.object_storage.force_path_style = parseBool(v, cfg.object_storage.force_path_style);
    if (map.get("object_storage.public_endpoint")) |v| cfg.object_storage.public_endpoint = try dupeStr(allocator, v);

    if (map.get("push.offline_url")) |v| cfg.push.offline_url = try dupeStr(allocator, v);
    if (map.get("push.offline_secret")) |v| cfg.push.offline_secret = try dupeStr(allocator, v);
    if (map.get("push.timeout_ms")) |v| cfg.push.timeout_ms = parseUInt(u32, v, cfg.push.timeout_ms);
    if (map.get("push.fcm_service_account_json")) |v| cfg.push.fcm_service_account_json = try dupeStr(allocator, v);
    if (map.get("push.fcm_project_id")) |v| cfg.push.fcm_project_id = try dupeStr(allocator, v);
    if (map.get("push.apns_key_path")) |v| cfg.push.apns_key_path = try dupeStr(allocator, v);
    if (map.get("push.apns_key_id")) |v| cfg.push.apns_key_id = try dupeStr(allocator, v);
    if (map.get("push.apns_team_id")) |v| cfg.push.apns_team_id = try dupeStr(allocator, v);
    if (map.get("push.apns_topic")) |v| cfg.push.apns_topic = try dupeStr(allocator, v);
    if (map.get("push.apns_use_sandbox")) |v| cfg.push.apns_use_sandbox = parseBool(v, cfg.push.apns_use_sandbox);
    if (map.get("push.vendor_timeout_ms")) |v| cfg.push.vendor_timeout_ms = parseUInt(u32, v, cfg.push.vendor_timeout_ms);

    if (map.get("webhook.url")) |v| cfg.webhook.url = try dupeStr(allocator, v);
    if (map.get("webhook.secret")) |v| cfg.webhook.secret = try dupeStr(allocator, v);
    if (map.get("webhook.enabled")) |v| cfg.webhook.enabled = std.mem.eql(u8, std.mem.trim(u8, v, " \t\r\n"), "true");
    if (map.get("webhook.allowed_types")) |v| cfg.webhook.allowed_types = try dupeStr(allocator, v);
    if (map.get("webhook.denied_types")) |v| cfg.webhook.denied_types = try dupeStr(allocator, v);
    if (map.get("webhook.attention_ids")) |v| cfg.webhook.attention_ids = try dupeStr(allocator, v);
    if (map.get("webhook.before_send_url")) |v| cfg.webhook.before_send_url = try dupeStr(allocator, v);
    if (map.get("webhook.before_url")) |v| cfg.webhook.before_url = try dupeStr(allocator, v);
    if (map.get("webhook.before_timeout_ms")) |v| cfg.webhook.before_timeout_ms = parseUInt(u32, v, cfg.webhook.before_timeout_ms);
    if (map.get("rtc.sfu_url")) |v| cfg.rtc.sfu_url = try dupeStr(allocator, v);
    if (map.get("rtc.api_key")) |v| cfg.rtc.api_key = try dupeStr(allocator, v);
    if (map.get("rtc.api_secret")) |v| cfg.rtc.api_secret = try dupeStr(allocator, v);
    if (map.get("rtc.token_ttl_seconds")) |v| cfg.rtc.token_ttl_seconds = parseUInt(u32, v, cfg.rtc.token_ttl_seconds);
    if (map.get("rtc.webhook_secret")) |v| cfg.rtc.webhook_secret = try dupeStr(allocator, v);
    if (map.get("log.file")) |v| cfg.log.file = try dupeStr(allocator, v);
    if (map.get("log.max_size")) |v| cfg.log.max_size = std.fmt.parseInt(u64, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.log.max_size;

    if (map.get("cluster.fanout")) |v| cfg.cluster.fanout = try dupeStr(allocator, v);
    if (map.get("cluster.node_id")) |v| cfg.cluster.node_id = try dupeStr(allocator, v);
    if (map.get("cluster.port")) |v| cfg.cluster.port = parseUInt(u16, v, cfg.cluster.port);
    if (map.get("cluster.peers")) |v| cfg.cluster.peers = try dupeStr(allocator, v);
    if (map.get("cluster.secret")) |v| cfg.cluster.secret = try dupeStr(allocator, v);
    if (map.get("cluster.reconnect_ms")) |v| cfg.cluster.reconnect_ms = parseUInt(u32, v, cfg.cluster.reconnect_ms);
    if (map.get("cluster.send_timeout_ms")) |v| cfg.cluster.send_timeout_ms = parseUInt(u32, v, cfg.cluster.send_timeout_ms);

    if (map.get("bot.enabled")) |v| cfg.bot.enabled = parseBool(v, cfg.bot.enabled);
    if (map.get("bot.timeout_ms")) |v| cfg.bot.timeout_ms = parseUInt(u32, v, cfg.bot.timeout_ms);
    if (map.get("bot.max_reply_chars")) |v| cfg.bot.max_reply_chars = parseUInt(u32, v, cfg.bot.max_reply_chars);
    if (map.get("bot.workers")) |v| cfg.bot.workers = parseUInt(u32, v, cfg.bot.workers);

    return true;
}

fn parseUInt(comptime T: type, v: []const u8, default: T) T {
    return std.fmt.parseInt(T, std.mem.trim(u8, v, " \t\r\n\"'"), 10) catch default;
}

fn parseBool(v: []const u8, default: bool) bool {
    const trimmed = std.mem.trim(u8, v, " \t\r\n\"'");
    if (std.mem.eql(u8, trimmed, "true")) return true;
    if (std.mem.eql(u8, trimmed, "false")) return false;
    return default;
}

/// Legacy fallback: hand-rolled parsing of indented YAML sections.
fn applyLegacy(allocator: std.mem.Allocator, c: []const u8, cfg: *model.Config) !void {
    if (parseString(c, "host:", "database")) |v| cfg.database.host = try dupeStr(allocator, v);
    if (parseString(c, "port:", "database")) |v| {
        cfg.database.port = std.fmt.parseInt(u16, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.database.port;
    }
    if (parseString(c, "name:", "database")) |v| cfg.database.name = try dupeStr(allocator, v);
    if (parseString(c, "user:", "database")) |v| cfg.database.user = try dupeStr(allocator, v);
    if (parseString(c, "password:", "database")) |v| cfg.database.password = try dupeStr(allocator, v);
    if (parseString(c, "replica_conninfo:", "database")) |v| cfg.database.replica_conninfo = try dupeStr(allocator, v);
    if (parseString(c, "replica_sticky_ms:", "database")) |v| cfg.database.replica_sticky_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.database.replica_sticky_ms;
    if (parseString(c, "replica_lsn_wait_ms:", "database")) |v| cfg.database.replica_lsn_wait_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.database.replica_lsn_wait_ms;
    if (parseString(c, "replica_on_error:", "database")) |v| cfg.database.replica_on_error = try dupeStr(allocator, v);

    if (parseString(c, "http_port:", "gateway")) |v| {
        cfg.gateway.http_port = std.fmt.parseInt(u16, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.gateway.http_port;
    }
    if (parseString(c, "ws_port:", "gateway")) |v| {
        cfg.gateway.ws_port = std.fmt.parseInt(u16, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.gateway.ws_port;
    }
    if (parseString(c, "login_policy:", "gateway")) |v| {
        cfg.gateway.login_policy = std.fmt.parseInt(u8, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.gateway.login_policy;
    }
    if (parseString(c, "region:", "gateway")) |v| cfg.gateway.region = try dupeStr(allocator, v);
    if (parseString(c, "ws_dispatch:", "gateway")) |v| cfg.gateway.ws_dispatch = try dupeStr(allocator, v);
    if (parseString(c, "ws_logic_node:", "gateway")) |v| cfg.gateway.ws_logic_node = try dupeStr(allocator, v);

    if (parseString(c, "secret:", "jwt")) |v| cfg.jwt.secret = try dupeStr(allocator, v);
    if (parseString(c, "secret:", "admin")) |v| cfg.admin.secret = try dupeStr(allocator, v);
    if (parseString(c, "expose_verification_code:", "auth")) |v| {
        cfg.auth.expose_verification_code = std.mem.eql(u8, std.mem.trim(u8, v, " \t\r\n"), "true");
    }
    if (parseString(c, "code_delivery_url:", "auth")) |v| cfg.auth.code_delivery_url = try dupeStr(allocator, v);
    if (parseString(c, "code_delivery_secret:", "auth")) |v| cfg.auth.code_delivery_secret = try dupeStr(allocator, v);
    if (parseString(c, "code_delivery_timeout_ms:", "auth")) |v| cfg.auth.code_delivery_timeout_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.auth.code_delivery_timeout_ms;

    if (parseString(c, "endpoint:", "object_storage")) |v| cfg.object_storage.endpoint = try dupeStr(allocator, v);
    if (parseString(c, "access_key:", "object_storage")) |v| cfg.object_storage.access_key = try dupeStr(allocator, v);
    if (parseString(c, "secret_key:", "object_storage")) |v| cfg.object_storage.secret_key = try dupeStr(allocator, v);
    if (parseString(c, "bucket:", "object_storage")) |v| cfg.object_storage.bucket = try dupeStr(allocator, v);
    if (parseString(c, "region:", "object_storage")) |v| cfg.object_storage.region = try dupeStr(allocator, v);
    if (parseString(c, "use_ssl:", "object_storage")) |v| {
        const trimmed = std.mem.trim(u8, v, " \t\r\n");
        cfg.object_storage.use_ssl = std.mem.eql(u8, trimmed, "true");
    }
    if (parseString(c, "force_path_style:", "object_storage")) |v| {
        cfg.object_storage.force_path_style = parseBool(v, cfg.object_storage.force_path_style);
    }
    if (parseString(c, "public_endpoint:", "object_storage")) |v| cfg.object_storage.public_endpoint = try dupeStr(allocator, v);

    if (parseString(c, "offline_url:", "push")) |v| cfg.push.offline_url = try dupeStr(allocator, v);
    if (parseString(c, "offline_secret:", "push")) |v| cfg.push.offline_secret = try dupeStr(allocator, v);
    if (parseString(c, "timeout_ms:", "push")) |v| cfg.push.timeout_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.push.timeout_ms;
    if (parseString(c, "fcm_service_account_json:", "push")) |v| cfg.push.fcm_service_account_json = try dupeStr(allocator, v);
    if (parseString(c, "fcm_project_id:", "push")) |v| cfg.push.fcm_project_id = try dupeStr(allocator, v);
    if (parseString(c, "apns_key_path:", "push")) |v| cfg.push.apns_key_path = try dupeStr(allocator, v);
    if (parseString(c, "apns_key_id:", "push")) |v| cfg.push.apns_key_id = try dupeStr(allocator, v);
    if (parseString(c, "apns_team_id:", "push")) |v| cfg.push.apns_team_id = try dupeStr(allocator, v);
    if (parseString(c, "apns_topic:", "push")) |v| cfg.push.apns_topic = try dupeStr(allocator, v);
    if (parseString(c, "apns_use_sandbox:", "push")) |v| cfg.push.apns_use_sandbox = parseBool(v, cfg.push.apns_use_sandbox);
    if (parseString(c, "vendor_timeout_ms:", "push")) |v| cfg.push.vendor_timeout_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.push.vendor_timeout_ms;

    if (parseString(c, "url:", "webhook")) |v| cfg.webhook.url = try dupeStr(allocator, v);
    if (parseString(c, "secret:", "webhook")) |v| cfg.webhook.secret = try dupeStr(allocator, v);
    if (parseString(c, "allowed_types:", "webhook")) |v| cfg.webhook.allowed_types = try dupeStr(allocator, v);
    if (parseString(c, "denied_types:", "webhook")) |v| cfg.webhook.denied_types = try dupeStr(allocator, v);
    if (parseString(c, "attention_ids:", "webhook")) |v| cfg.webhook.attention_ids = try dupeStr(allocator, v);
    if (parseString(c, "before_send_url:", "webhook")) |v| cfg.webhook.before_send_url = try dupeStr(allocator, v);
    if (parseString(c, "before_url:", "webhook")) |v| cfg.webhook.before_url = try dupeStr(allocator, v);
    if (parseString(c, "before_timeout_ms:", "webhook")) |v| cfg.webhook.before_timeout_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.webhook.before_timeout_ms;
    if (parseString(c, "sfu_url:", "rtc")) |v| cfg.rtc.sfu_url = try dupeStr(allocator, v);
    if (parseString(c, "api_key:", "rtc")) |v| cfg.rtc.api_key = try dupeStr(allocator, v);
    if (parseString(c, "api_secret:", "rtc")) |v| cfg.rtc.api_secret = try dupeStr(allocator, v);
    if (parseString(c, "token_ttl_seconds:", "rtc")) |v| cfg.rtc.token_ttl_seconds = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.rtc.token_ttl_seconds;
    if (parseString(c, "webhook_secret:", "rtc")) |v| cfg.rtc.webhook_secret = try dupeStr(allocator, v);
    if (parseString(c, "file:", "log")) |v| cfg.log.file = try dupeStr(allocator, v);
    if (parseString(c, "max_size:", "log")) |v| cfg.log.max_size = std.fmt.parseInt(u64, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.log.max_size;
    if (parseString(c, "fanout:", "cluster")) |v| cfg.cluster.fanout = try dupeStr(allocator, v);
    if (parseString(c, "node_id:", "cluster")) |v| cfg.cluster.node_id = try dupeStr(allocator, v);
    if (parseString(c, "port:", "cluster")) |v| cfg.cluster.port = std.fmt.parseInt(u16, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.cluster.port;
    if (parseString(c, "peers:", "cluster")) |v| cfg.cluster.peers = try dupeStr(allocator, v);
    if (parseString(c, "secret:", "cluster")) |v| cfg.cluster.secret = try dupeStr(allocator, v);
    if (parseString(c, "reconnect_ms:", "cluster")) |v| cfg.cluster.reconnect_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.cluster.reconnect_ms;
    if (parseString(c, "send_timeout_ms:", "cluster")) |v| cfg.cluster.send_timeout_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.cluster.send_timeout_ms;
    if (parseString(c, "cors_origins:", "gateway")) |v| cfg.gateway.cors_origins = try dupeStr(allocator, v);
    if (parseString(c, "ip_rate_limit:", "auth")) |v| cfg.auth.ip_rate_limit = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.auth.ip_rate_limit;
    if (parseString(c, "ip_rate_window_seconds:", "auth")) |v| cfg.auth.ip_rate_window_seconds = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.auth.ip_rate_window_seconds;
    if (parseString(c, "enabled:", "bot")) |v| cfg.bot.enabled = !std.mem.eql(u8, std.mem.trim(u8, v, " \t\r\n"), "false");
    if (parseString(c, "timeout_ms:", "bot")) |v| cfg.bot.timeout_ms = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.bot.timeout_ms;
    if (parseString(c, "max_reply_chars:", "bot")) |v| cfg.bot.max_reply_chars = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.bot.max_reply_chars;
    if (parseString(c, "workers:", "bot")) |v| cfg.bot.workers = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch cfg.bot.workers;
    if (parseString(c, "enabled:", "webhook")) |v| {
        const trimmed = std.mem.trim(u8, v, " \t\r\n");
        cfg.webhook.enabled = std.mem.eql(u8, trimmed, "true");
    }
}

fn parseString(content: []const u8, key: []const u8, section: []const u8) ?[]const u8 {
    const section_start = std.mem.indexOf(u8, content, section) orelse return null;
    const search_area = content[section_start..];
    const key_pos = std.mem.indexOf(u8, search_area, key) orelse return null;
    const value_start = key_pos + key.len;
    const line_end = std.mem.indexOf(u8, search_area[value_start..], "\n") orelse search_area.len - value_start;
    return std.mem.trim(u8, search_area[value_start .. value_start + line_end], " \t\r\n\"'");
}
