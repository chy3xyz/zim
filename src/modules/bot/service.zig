//! Self-hosted bot agents (Phase 121).
//!
//! A bot agent is a robot IM account (`users.app_manager_level = 2`, userID
//! prefixed `bot_`) plus an OpenAI-compatible chat configuration stored in
//! `bot_agents`. Unlike the Go chat service (webhook callbacks from a
//! separate IM server into a separate bot service), zim is one process:
//! sending a text message to a bot (single chat) or @-mentioning a bot in a
//! group enqueues an in-process AI job; a small worker pool calls the
//! agent's `/chat/completions` endpoint and posts the answer back as the bot
//! user. No external chat/bot service is required (zim self-bootstrap).

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const config_mod = @import("../config/api.zig");
const message_mod = @import("../message/api.zig");
const group_mod = @import("../group/api.zig");

const persistence = @import("persistence.zig");
pub const AgentCreateInput = persistence.AgentCreateInput;
pub const AgentUpdateInput = persistence.AgentUpdateInput;
pub const getAgent = persistence.getAgent;
pub const agentExists = persistence.agentExists;
pub const createAgent = persistence.createAgent;
pub const updateAgent = persistence.updateAgent;
pub const deleteAgents = persistence.deleteAgents;
pub const listAgents = persistence.listAgents;
pub const countAgents = persistence.countAgents;
pub const Agent = persistence.Agent;

/// OpenIM robot account prefix (Go chat constant.AgentUserIDPrefix = "bot_").
pub const agent_prefix = "bot_";

/// True when `user_id` is a bot agent userID (prefix convention).
pub fn isAgentUserId(user_id: []const u8) bool {
    return std.mem.startsWith(u8, user_id, agent_prefix);
}

const max_workers: usize = 8;
/// Bounded backlog: a burst when every worker is blocked on a slow LLM call
/// must not grow memory without limit; excess jobs are dropped with a log.
const max_queue: usize = 256;

const JobKind = enum { single, group };

const Job = struct {
    kind: JobKind,
    agent_id: []u8,
    peer_id: []u8,
    group_id: []u8,
    prompt: []u8,

    fn deinit(self: *Job, allocator: std.mem.Allocator) void {
        allocator.free(self.agent_id);
        allocator.free(self.peer_id);
        allocator.free(self.group_id);
        allocator.free(self.prompt);
        self.* = undefined;
    }
};

var g_allocator: std.mem.Allocator = undefined;
var g_queue: std.ArrayList(Job) = .empty;
var g_queue_mutex: std.atomic.Mutex = .unlocked;
var g_running = std.atomic.Value(bool).init(false);
var g_threads: [max_workers]?std.Thread = @splat(null);
var g_worker_count: usize = 0;

fn lockQueue() void {
    while (!g_queue_mutex.tryLock()) std.atomic.spinLoopHint();
}

pub fn init() !void {
    g_allocator = core.getAllocator();
    const cfg = config_mod.getConfig().bot;
    const want: usize = @intCast(std.math.clamp(cfg.workers, 1, max_workers));
    g_queue = .empty;
    g_running.store(true, .release);
    var started: usize = 0;
    for (0..want) |i| {
        g_threads[i] = std.Thread.spawn(.{}, workerLoop, .{}) catch |err| {
            core.logJson(.{ .event = "bot_worker_spawn_failed", .module = "bot", .level = "error", .err = @errorName(err) });
            break;
        };
        started += 1;
    }
    g_worker_count = started;
    if (started == 0) {
        g_running.store(false, .release);
        return error.BotWorkerSpawnFailed;
    }
    core.logJson(.{ .event = "bot_workers_ready", .module = "bot", .workers = started, .enabled = cfg.enabled });
}

pub fn deinit() void {
    g_running.store(false, .release);
    for (0..max_workers) |i| {
        if (g_threads[i]) |t| t.join();
        g_threads[i] = null;
    }
    g_worker_count = 0;
    lockQueue();
    for (g_queue.items) |*job| job.deinit(g_allocator);
    g_queue.deinit(g_allocator);
    g_queue = .empty;
    g_queue_mutex.unlock();
    g_allocator = undefined;
}

fn workerLoop() void {
    while (g_running.load(.acquire)) {
        var job: ?Job = null;
        lockQueue();
        if (g_queue.items.len > 0) job = g_queue.orderedRemove(0);
        g_queue_mutex.unlock();

        if (job) |*j| {
            processJob(j);
            j.deinit(g_allocator);
        } else {
            std.Io.sleep(core.getIo(), .{ .nanoseconds = 5_000_000 }, .real) catch {};
        }
    }
}

fn getString(root: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = root.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn getInt(root: std.json.ObjectMap, key: []const u8, default: i64) i64 {
    const v = root.get(key) orelse return default;
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => default,
    };
}

fn extractTextPrompt(allocator: std.mem.Allocator, content: []const u8) ![]u8 {
    if (std.json.parseFromSlice(std.json.Value, allocator, content, .{})) |parsed| {
        defer parsed.deinit();
        if (parsed.value == .object) {
            if (parsed.value.object.get("content")) |v| {
                if (v == .string) return allocator.dupe(u8, v.string);
            }
        }
    } else |_| {}
    return allocator.dupe(u8, content);
}

fn enqueueJob(kind: JobKind, agent_id: []const u8, peer_id: []const u8, group_id: []const u8, prompt: []const u8) void {
    const alloc = g_allocator;
    const aid = alloc.dupe(u8, agent_id) catch return;
    const pid = alloc.dupe(u8, peer_id) catch {
        alloc.free(aid);
        return;
    };
    const gid = alloc.dupe(u8, group_id) catch {
        alloc.free(aid);
        alloc.free(pid);
        return;
    };
    const pr = alloc.dupe(u8, prompt) catch {
        alloc.free(aid);
        alloc.free(pid);
        alloc.free(gid);
        return;
    };
    var job = Job{ .kind = kind, .agent_id = aid, .peer_id = pid, .group_id = gid, .prompt = pr };

    lockQueue();
    if (g_queue.items.len >= max_queue) {
        g_queue_mutex.unlock();
        job.deinit(alloc);
        core.logJson(.{ .event = "bot_queue_full", .module = "bot", .level = "warn", .agent = agent_id });
        return;
    }
    g_queue.append(alloc, job) catch {
        g_queue_mutex.unlock();
        job.deinit(alloc);
        return;
    };
    g_queue_mutex.unlock();
}

/// EventBus `.message_sent` subscriber: detects messages addressed to a bot
/// agent and queues an AI reply job. Bots never answer other bots (loop guard).
pub fn onMessageSent(ev: core.Event) void {
    if (!g_running.load(.acquire)) return;
    const cfg = config_mod.getConfig().bot;
    if (!cfg.enabled) return;
    // Fast path: agent ids are prefixed `bot_`. Skip JSON parsing for messages
    // that cannot involve an agent (the vast majority of traffic).
    if (std.mem.indexOf(u8, ev.payload, "bot_") == null) return;

    const parse_alloc = g_allocator;
    const parsed = std.json.parseFromSlice(std.json.Value, parse_alloc, ev.payload, .{}) catch return;
    defer parsed.deinit();
    if (parsed.value != .object) return;
    const root = parsed.value.object;

    const sender = getString(root, "sender_id") orelse return;
    const receiver = getString(root, "receiver_id") orelse "";
    const group_id = getString(root, "group_id") orelse "";
    const content = getString(root, "content") orelse "";
    const content_type = getInt(root, "content_type", @backingInt(message_mod.ContentType.text));
    const session_type = getInt(root, "session_type", 1);

    if (isAgentUserId(sender)) return; // never reply to another bot
    if (sender.len == 0) return;

    if (session_type == 1) {
        if (content_type != @backingInt(message_mod.ContentType.text)) return;
        if (!isAgentUserId(receiver)) return;
        const prompt = extractTextPrompt(parse_alloc, content) catch return;
        defer parse_alloc.free(prompt);
        enqueueJob(.single, receiver, sender, "", prompt);
        return;
    }

    if (session_type == 2) {
        if (content_type != @backingInt(message_mod.ContentType.at_text)) return;
        if (group_id.len == 0) return;
        const inner = std.json.parseFromSlice(std.json.Value, parse_alloc, content, .{}) catch return;
        defer inner.deinit();
        if (inner.value != .object) return;
        const obj = inner.value.object;
        const text = blk: {
            if (obj.get("text")) |v| if (v == .string) break :blk v.string;
            if (obj.get("content")) |v| if (v == .string) break :blk v.string;
            break :blk content;
        };
        const at_val = obj.get("atUserList") orelse obj.get("atUserIdList") orelse obj.get("at_user_id_list") orelse return;
        if (at_val != .array) return;
        for (at_val.array.items) |item| {
            if (item != .string) continue;
            if (!isAgentUserId(item.string)) continue;
            enqueueJob(.group, item.string, sender, group_id, text);
        }
    }
}

fn truncateUtf8(s: []const u8, max_chars: usize) []const u8 {
    if (max_chars == 0 or s.len <= max_chars) return s;
    var count: usize = 0;
    var i: usize = 0;
    while (i < s.len and count < max_chars) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        if (i + n > s.len) break;
        i += n;
        count += 1;
    }
    return s[0..i];
}

/// Call the agent's OpenAI-compatible `/chat/completions` endpoint and return
/// the first choice's message content (allocated on `allocator`).
fn callChatCompletion(allocator: std.mem.Allocator, agent: Agent, prompt: []const u8, cfg: config_mod.BotConfig) ![]u8 {
    const base = std.mem.trimEnd(u8, agent.url, "/");
    if (base.len == 0) return error.AgentUrlEmpty;
    const url = if (std.mem.endsWith(u8, base, "/chat/completions"))
        try allocator.dupe(u8, base)
    else
        try std.fmt.allocPrint(allocator, "{s}/chat/completions", .{base});
    defer allocator.free(url);

    const Msg = struct { role: []const u8, content: []const u8 };
    var msgs_buf: [2]Msg = undefined;
    var msgs: []const Msg = undefined;
    if (agent.prompts.len > 0) {
        msgs_buf[0] = .{ .role = "system", .content = agent.prompts };
        msgs_buf[1] = .{ .role = "user", .content = prompt };
        msgs = msgs_buf[0..2];
    } else {
        msgs_buf[0] = .{ .role = "user", .content = prompt };
        msgs = msgs_buf[0..1];
    }
    const body = try std.json.Stringify.valueAlloc(allocator, .{ .model = agent.model, .messages = msgs }, .{});
    defer allocator.free(body);

    var client = zmodu.http.HttpClient.init(allocator, core.getIo(), 1, @intCast(cfg.timeout_ms));
    defer client.deinit();
    var req = zmodu.http.HttpClient.HttpRequest.init(allocator, "POST", url);
    defer req.deinit();
    try req.setHeader("Content-Type", "application/json");
    if (agent.api_key.len > 0) {
        const auth = try std.fmt.allocPrint(allocator, "Bearer {s}", .{agent.api_key});
        defer allocator.free(auth);
        try req.setHeader("Authorization", auth);
    }
    try req.setBody(body);

    var resp = client.request(req) catch |err| return err;
    defer resp.deinit();
    if (!resp.isSuccess()) {
        core.logJson(.{
            .event = "bot_ai_http_error",
            .module = "bot",
            .level = "warn",
            .agent = agent.user_id,
            .status = resp.status_code,
        });
        return error.AiHttpStatus;
    }

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{}) catch return error.AiBadJson;
    defer parsed.deinit();
    if (parsed.value != .object) return error.AiBadJson;
    const choices = parsed.value.object.get("choices") orelse return error.AiNoChoices;
    if (choices != .array or choices.array.items.len == 0) return error.AiNoChoices;
    const first = choices.array.items[0];
    if (first != .object) return error.AiNoChoices;
    const message = first.object.get("message") orelse return error.AiNoChoices;
    if (message != .object) return error.AiNoChoices;
    const content = message.object.get("content") orelse return error.AiNoChoices;
    if (content != .string) return error.AiNoChoices;
    return allocator.dupe(u8, content.string);
}

fn processJob(job: *Job) void {
    const cfg = config_mod.getConfig().bot;
    if (!cfg.enabled) return;

    var arena_state = std.heap.ArenaAllocator.init(g_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Worker threads have no HTTP request arena: make this job's arena the
    // thread-local request allocator so every service result allocated during
    // the AI call + reply send (message rows, profiles, group lookups) is
    // reclaimed when the job ends instead of leaking on the global allocator.
    core.setRequestAllocator(arena);
    defer core.setRequestAllocator(null);

    const agent = (persistence.getAgent(arena, job.agent_id) catch |err| {
        core.logJson(.{ .event = "bot_agent_lookup_failed", .module = "bot", .level = "warn", .agent = job.agent_id, .err = @errorName(err) });
        return;
    }) orelse {
        core.logJson(.{ .event = "bot_agent_missing", .module = "bot", .level = "warn", .agent = job.agent_id });
        return;
    };
    if (agent.url.len == 0) {
        core.logJson(.{ .event = "bot_agent_unconfigured", .module = "bot", .level = "warn", .agent = job.agent_id });
        return;
    }

    const reply_raw = callChatCompletion(arena, agent, job.prompt, cfg) catch |err| {
        core.logJson(.{
            .event = "bot_ai_failed",
            .module = "bot",
            .level = "warn",
            .agent = job.agent_id,
            .peer = job.peer_id,
            .err = @errorName(err),
        });
        return;
    };
    const reply = truncateUtf8(reply_raw, cfg.max_reply_chars);
    const content = std.json.Stringify.valueAlloc(arena, .{ .content = reply }, .{}) catch return;

    if (job.kind == .group) {
        if (!group_mod.isMember(job.group_id, agent.user_id)) {
            group_mod.addMember(job.group_id, agent.user_id, job.peer_id) catch |err| {
                core.logJson(.{ .event = "bot_group_join_failed", .module = "bot", .level = "warn", .agent = agent.user_id, .group = job.group_id, .err = @errorName(err) });
            };
        }
        _ = message_mod.sendMessage(.{
            .send_id = agent.user_id,
            .group_id = job.group_id,
            .session_type = .group,
            .content_type = .text,
            .content = content,
            .sender_nickname = agent.nickname,
            .sender_face_url = agent.face_url,
        }) catch |err| {
            core.logJson(.{ .event = "bot_reply_failed", .module = "bot", .level = "warn", .agent = agent.user_id, .group = job.group_id, .err = @errorName(err) });
            return;
        };
        core.logJson(.{ .event = "bot_reply_sent", .module = "bot", .agent = agent.user_id, .group = job.group_id, .chars = reply.len });
        return;
    }

    _ = message_mod.sendMessage(.{
        .send_id = agent.user_id,
        .recv_id = job.peer_id,
        .session_type = .single,
        .content_type = .text,
        .content = content,
        .sender_nickname = agent.nickname,
        .sender_face_url = agent.face_url,
    }) catch |err| {
        core.logJson(.{ .event = "bot_reply_failed", .module = "bot", .level = "warn", .agent = agent.user_id, .peer = job.peer_id, .err = @errorName(err) });
        return;
    };
    core.logJson(.{ .event = "bot_reply_sent", .module = "bot", .agent = agent.user_id, .peer = job.peer_id, .chars = reply.len });
}

// ============================================================
// Unit tests (pure helpers; no DB)
// ============================================================

test "bot: text prompt extraction accepts envelope and raw fallback" {
    const allocator = std.testing.allocator;
    const envelope = try extractTextPrompt(allocator, "{\"content\":\"hello bot\"}");
    defer allocator.free(envelope);
    try std.testing.expectEqualStrings("hello bot", envelope);

    const raw = try extractTextPrompt(allocator, "plain text");
    defer allocator.free(raw);
    try std.testing.expectEqualStrings("plain text", raw);
}

test "bot: utf8 truncation keeps code point boundaries" {
    const s = "hello \xF0\x9F\x98\x80 world";
    try std.testing.expectEqualStrings("hello", truncateUtf8(s, 5));
    try std.testing.expectEqualStrings("hello \xF0\x9F\x98\x80", truncateUtf8(s, 7));
    try std.testing.expectEqualStrings(s, truncateUtf8(s, 100));
}
