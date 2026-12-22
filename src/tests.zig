const std = @import("std");
// zim integration + contract tests (Phase 44: friend/black/apply contract alignment)
// NOTE: keep tests independent of HTTP server state; they use direct module calls + Testkit.
const core = @import("core");
const zmodu = @import("zmodu");
const gateway = @import("modules/gateway/api.zig");
const auth_svc = @import("modules/auth/service.zig");

// Pull the opt-in zmodu fanout adapter's own tests (wire shape, peer parsing,
// secret parsing — no sockets) into the test binary.
test {
    _ = @import("modules/ws_fanout_zmodu.zig");
    _ = @import("modules/ws_fanout/api.zig");
    _ = @import("modules/websocket/transport/ws_bus.zig");
}

// ============================================================
// Core event bus — sync dispatch
// ============================================================
test "core event bus sync dispatch + targeting" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();

    const eb = core.getEventBus();
    var got = std.atomic.Value(bool).init(false);
    const Handler = struct {
        var flag: *std.atomic.Value(bool) = undefined;
        fn onEvent(ev: core.Event) void {
            _ = ev;
            flag.store(true, .release);
        }
    };
    Handler.flag = &got;

    try eb.subscribe(.user_created, Handler.onEvent, "test");
    try std.testing.expectEqual(@as(usize, 1), eb.getEventCount());

    // publish an event directly (caller-owned payload, no copy semantics)
    eb.publish(.{
        .type = .user_created,
        .source_module = "test",
        .target_module = null,
        .payload = "payload",
        .timestamp = 1,
    });
    try std.testing.expect(got.load(.acquire));

    // targeted event should NOT reach the handler
    got.store(false, .release);
    eb.publish(.{
        .type = .user_created,
        .source_module = "test",
        .target_module = "other",
        .payload = "payload",
        .timestamp = 1,
    });
    try std.testing.expect(!got.load(.acquire));
    try std.testing.expect(eb.getPublishedCount() == 2);
}

test "core event bus sync emit releases owned payload" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();

    const eb = core.getEventBus();
    var got = std.atomic.Value(bool).init(false);
    const Handler = struct {
        var flag: *std.atomic.Value(bool) = undefined;
        fn onEvent(ev: core.Event) void {
            _ = ev;
            flag.store(true, .release);
        }
    };
    Handler.flag = &got;
    try eb.subscribe(.user_created, Handler.onEvent, "test-sync-own");
    // No async subscribers: emit() must release its global payload copy.
    eb.emit(.user_created, "test", "{\"payload\":\"sync\"}");
    try std.testing.expect(got.load(.acquire));
}

// ============================================================
// Core event bus — async dispatch on the WorkerPool
// ============================================================
test "core event bus async dispatch frees payload" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();

    const eb = core.getEventBus();
    var got = std.atomic.Value(bool).init(false);
    const Handler = struct {
        var flag: *std.atomic.Value(bool) = undefined;
        fn onEvent(ev: core.Event) void {
            _ = ev;
            flag.store(true, .release);
        }
    };
    Handler.flag = &got;

    try eb.subscribeAsync(.message_sent, Handler.onEvent, "test");
    eb.emit(.message_sent, "test", "{\"user_id\":\"u1\"}");

    var waited: u32 = 0;
    while (!got.load(.acquire) and waited < 5000) : (waited += 1) {
        std.Thread.yield() catch {};
    }
    try std.testing.expect(got.load(.acquire));
}

// ============================================================
// Auth login brute-force limiter
// ============================================================
test "security: weak JWT + object-storage secret predicates" {
    const config_mod = @import("modules/config/api.zig");
    // Too short / blank.
    try std.testing.expect(config_mod.isWeakJwtSecret(""));
    try std.testing.expect(config_mod.isWeakJwtSecret("short"));
    // Generic placeholders.
    try std.testing.expect(config_mod.isWeakJwtSecret("change-me-in-production"));
    try std.testing.expect(config_mod.isWeakJwtSecret("changeme-in-production"));
    // Every value this repository has shipped as a default.
    try std.testing.expect(config_mod.isWeakJwtSecret("zim-local-admin-2026-7f3c9a2e4b1d"));
    try std.testing.expect(config_mod.isWeakJwtSecret("zim-secret"));
    try std.testing.expect(config_mod.isWeakJwtSecret("zim-secret-change-in-production"));
    // The whole zim-* namespace is a default, regardless of length.
    try std.testing.expect(config_mod.isWeakJwtSecret("zim-local-admin-2026-0123456789abcdef"));
    try std.testing.expect(config_mod.isWeakJwtSecret("ZIM-UPPER-CASE-DEFAULT-2026"));
    // A real operator-generated secret is accepted.
    try std.testing.expect(!config_mod.isWeakJwtSecret("a-strong-random-production-secret"));
    try std.testing.expect(!config_mod.isWeakJwtSecret("1058111009174d54b713714055ccbbb58f05edc0ebaef0ad405d14ae6868a491"));

    // Object storage: shipped RustFS/S3 defaults are rejected.
    try std.testing.expect(config_mod.isWeakObjectStorageSecret("zim", "zim-secret"));
    try std.testing.expect(config_mod.isWeakObjectStorageSecret("zim", "a-long-random-bucket-secret"));
    try std.testing.expect(config_mod.isWeakObjectStorageSecret("AKIAEXAMPLE", "zim-secret"));
    try std.testing.expect(config_mod.isWeakObjectStorageSecret("admin", "s3-custom-secret"));
    try std.testing.expect(config_mod.isWeakObjectStorageSecret("AKIAEXAMPLE", "short"));
    try std.testing.expect(!config_mod.isWeakObjectStorageSecret("", ""));
    try std.testing.expect(!config_mod.isWeakObjectStorageSecret("AKIAEXAMPLE", "a-strong-random-bucket-secret"));
}

test "security: constant-time secret compare + admin secret fallback" {
    const config_mod = @import("modules/config/api.zig");

    // Constant-time compare: equality, differing content, prefix/suffix and
    // length mismatches all behave like a normal equality operator.
    try std.testing.expect(core.secretEquals("", ""));
    try std.testing.expect(core.secretEquals("admin-secret", "admin-secret"));
    try std.testing.expect(!core.secretEquals("admin-secret", "admin-secreT"));
    try std.testing.expect(!core.secretEquals("admin-secret", "admin-secret-longer"));
    try std.testing.expect(!core.secretEquals("admin-secret-longer", "admin-secret"));
    try std.testing.expect(!core.secretEquals("", "x"));

    // [admin] secret when set; otherwise the legacy [jwt] secret fallback.
    var cfg = config_mod.defaultConfig();
    cfg.jwt.secret = "jwt-signing-secret-0123456789abcdef";
    cfg.admin.secret = "";
    try std.testing.expect(config_mod.adminSecretIsFallback(cfg));
    try std.testing.expectEqualStrings(
        "jwt-signing-secret-0123456789abcdef",
        config_mod.effectiveAdminSecret(cfg),
    );

    cfg.admin.secret = "separate-admin-secret-0123456789ab";
    try std.testing.expect(!config_mod.adminSecretIsFallback(cfg));
    try std.testing.expectEqualStrings(
        "separate-admin-secret-0123456789ab",
        config_mod.effectiveAdminSecret(cfg),
    );
}

test "auth: password change upgrades storage and invalidates old password" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const uid = try ctx.register("pwd_upgrade");

    try std.testing.expect(try auth_mod.changePassword(uid, "test1234", "newpass99"));
    const user = (try user_mod.getUser(uid)).?;
    // PBKDF2 encoded hashes are much longer than a 32-char MD5 digest.
    try std.testing.expect(user.password_hash.len > 32);
    try std.testing.expectError(error.InvalidPassword, auth_mod.loginWithPassword(uid, "test1234", 1));
    _ = try auth_mod.loginWithPassword(uid, "newpass99", 1);
}

test "auth login limiter blocks after max attempts per user" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();
    auth_svc.initLoginLimiter(allocator);
    defer auth_svc.deinitLoginLimiter();

    // 5 failed attempts are allowed, the 6th is blocked.
    for (0..5) |_| {
        try std.testing.expect(auth_svc.loginAllowed("limiter_user"));
        auth_svc.recordLoginFailure("limiter_user");
    }
    try std.testing.expect(!auth_svc.loginAllowed("limiter_user"));
    // Other users are unaffected.
    try std.testing.expect(auth_svc.loginAllowed("other_user"));
}

// ============================================================
// WebSocket protobuf codec round-trip
// ============================================================
test "WS protobuf MsgData round-trip" {
    const allocator = std.testing.allocator;
    const sdkws = @import("sdkws");

    const msg = sdkws.MsgData{
        .send_id = "userA",
        .recv_id = "userB",
        .client_msg_id = "c1",
        .server_msg_id = "s1",
        .content = "hello protobuf",
        .content_type = 101,
        .session_type = 1,
        .seq = 42,
        .send_time = 1234567890,
        .sender_nickname = "Alice",
        .options = &.{ .{ .key = "isHistory", .value = false }, .{ .key = "isUnreadCount", .value = true } },
        .at_user_id_list = &.{"userB"},
        .attached_info = "attached",
        .ex = "ext",
    };
    const bytes = try msg.encode(allocator);
    defer allocator.free(bytes);

    const d = try sdkws.MsgData.decode(bytes, allocator);
    defer d.freeDecoded(allocator);

    try std.testing.expectEqualStrings("userA", d.send_id);
    try std.testing.expectEqualStrings("userB", d.recv_id);
    try std.testing.expectEqualStrings("hello protobuf", d.content);
    try std.testing.expectEqual(@as(i64, 42), d.seq);
    try std.testing.expectEqual(@as(i64, 1234567890), d.send_time);
    try std.testing.expectEqual(@as(i32, 101), d.content_type);
    try std.testing.expectEqualStrings("Alice", d.sender_nickname);
    try std.testing.expectEqual(@as(usize, 2), d.options.len);
    try std.testing.expectEqualStrings("isHistory", d.options[0].key);
    try std.testing.expectEqual(@as(usize, 1), d.at_user_id_list.len);
    try std.testing.expectEqualStrings("userB", d.at_user_id_list[0]);
    try std.testing.expectEqualStrings("attached", d.attached_info);
    try std.testing.expectEqualStrings("ext", d.ex);
}

test "WS protobuf: PushMessages round-trip (2001 payload)" {
    const allocator = std.testing.allocator;
    const sdkws = @import("sdkws");

    const entries = [_]sdkws.PushMsgsEntry{.{
        .conversation_id = "si_userA_userB",
        .pull = .{
            .msgs = &.{.{
                .send_id = "userA",
                .recv_id = "userB",
                .server_msg_id = "server-1",
                .content = "{\"content\":\"hi\"}",
                .content_type = 101,
                .session_type = 1,
                .seq = 7,
            }},
            .is_end = true,
            .end_seq = 7,
        },
    }};
    const push = sdkws.PushMessages{ .msgs = &entries };
    const bytes = try push.encode(allocator);
    defer allocator.free(bytes);

    const decoded = try sdkws.PushMessages.decode(bytes, allocator);
    defer {
        for (decoded.msgs) |e| e.deinit(allocator);
        allocator.free(decoded.msgs);
        allocator.free(decoded.notification_msgs);
    }
    try std.testing.expectEqual(@as(usize, 1), decoded.msgs.len);
    try std.testing.expectEqualStrings("si_userA_userB", decoded.msgs[0].conversation_id);
    try std.testing.expectEqual(@as(usize, 1), decoded.msgs[0].pull.msgs.len);
    try std.testing.expectEqual(@as(i64, 7), decoded.msgs[0].pull.end_seq);
    try std.testing.expectEqualStrings("server-1", decoded.msgs[0].pull.msgs[0].server_msg_id);
    try std.testing.expectEqualStrings("userB", decoded.msgs[0].pull.msgs[0].recv_id);
    try std.testing.expectEqualStrings("{\"content\":\"hi\"}", decoded.msgs[0].pull.msgs[0].content);
}

// ============================================================
// WS protobuf: protocol message round-trips (reqs decode back,
// server-only resps verified by encode + field assertions)
// ============================================================
test "WS protobuf: protocol req/resp round-trips" {
    const allocator = std.testing.allocator;
    const sdkws = @import("sdkws");

    // PullMessageBySeqsReq with nested SeqRange list
    const pull = sdkws.PullMessageBySeqsReq{
        .user_id = "userX",
        .order = 1,
        .seq_ranges = &.{
            .{ .conversation_id = "sg_g1", .begin = 10, .end = 20, .num = 11 },
            .{ .conversation_id = "si_a_b", .begin = 1, .end = 5, .num = 5 },
        },
    };
    const pull_bytes = try pull.encode(allocator);
    defer allocator.free(pull_bytes);
    const pull_dec = try sdkws.PullMessageBySeqsReq.decode(pull_bytes, allocator);
    defer {
        allocator.free(pull_dec.user_id);
        for (pull_dec.seq_ranges) |sr| allocator.free(sr.conversation_id);
        allocator.free(pull_dec.seq_ranges);
    }
    try std.testing.expectEqualStrings("userX", pull_dec.user_id);
    try std.testing.expectEqual(@as(i32, 1), pull_dec.order);
    try std.testing.expectEqual(@as(usize, 2), pull_dec.seq_ranges.len);
    try std.testing.expectEqualStrings("sg_g1", pull_dec.seq_ranges[0].conversation_id);
    try std.testing.expectEqual(@as(i64, 20), pull_dec.seq_ranges[0].end);
    try std.testing.expectEqual(@as(i64, 5), pull_dec.seq_ranges[1].num);

    // GetMaxSeqReq round-trip
    const max_req = sdkws.GetMaxSeqReq{ .user_id = "userY" };
    const max_bytes = try max_req.encode(allocator);
    defer allocator.free(max_bytes);
    const max_dec = try sdkws.GetMaxSeqReq.decode(max_bytes, allocator);
    defer allocator.free(max_dec.user_id);
    try std.testing.expectEqualStrings("userY", max_dec.user_id);

    // GetSeqMessageReq round-trip
    const seq_req = sdkws.GetSeqMessageReq{ .user_id = "u", .conversation_id = "sg_g2", .seq = 99 };
    const seq_bytes = try seq_req.encode(allocator);
    defer allocator.free(seq_bytes);
    const seq_dec = try sdkws.GetSeqMessageReq.decode(seq_bytes, allocator);
    defer {
        allocator.free(seq_dec.user_id);
        allocator.free(seq_dec.conversation_id);
    }
    try std.testing.expectEqualStrings("sg_g2", seq_dec.conversation_id);
    try std.testing.expectEqual(@as(i64, 99), seq_dec.seq);

    // Server-only resp types: encode must not crash and must produce bytes
    const usr_req = sdkws.UserSendMsgResp{ .server_msg_id = "s1", .client_msg_id = "c1", .send_time = 1234 };
    const usr = try usr_req.encode(allocator);
    defer allocator.free(usr);
    try std.testing.expect(usr.len > 0);
    const gmax = [_]sdkws.SeqMapEntry{.{ .conversation_id = "si_a_b", .seq = 42 }};
    const gmin = [_]sdkws.SeqMapEntry{.{ .conversation_id = "si_a_b", .seq = 7 }};
    const gres_req = sdkws.GetMaxSeqResp{ .max_seqs = &gmax, .min_seqs = &gmin };
    const gres = try gres_req.encode(allocator);
    defer allocator.free(gres);
    try std.testing.expect(gres.len > 0);
}

test "WS 1007 last-message response encodes multiple map entries" {
    const allocator = std.testing.allocator;
    const sdkws = @import("sdkws");
    const pb = sdkws.pb;

    const entries = [_]sdkws.LastMessageEntry{
        .{ .conversation_id = "si_a_b", .msg = .{ .send_id = "a", .recv_id = "b", .content = "one" } },
        .{ .conversation_id = "sg_g", .msg = .{ .send_id = "b", .group_id = "g", .content = "two" } },
    };
    const encoded = try (sdkws.GetLastMessageResp{ .msgs = &entries }).encode(allocator);
    defer allocator.free(encoded);

    var dec = pb.Decoder.init(encoded);
    var map_entries: usize = 0;
    while (!dec.eof()) {
        const tag = try dec.decodeTag();
        try std.testing.expectEqual(@as(u32, 1), tag.field_number);
        const entry_bytes = try dec.decodeBytesSlice();
        var ed = pb.Decoder.init(entry_bytes);
        var key: []const u8 = "";
        while (!ed.eof()) {
            const etag = try ed.decodeTag();
            if (etag.field_number == 1) key = try ed.decodeBytesSlice() else try ed.skipField(etag.wire_type);
        }
        try std.testing.expect(key.len > 0);
        map_entries += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), map_entries);
}

test "WS gzip per-message round-trip" {
    const allocator = std.testing.allocator;
    const gz = @import("modules/websocket/protocol/gzip.zig");
    const input = "{\"reqIdentifier\":1001,\"payload\":\"compressed websocket message with repeated text repeated text\"}";
    const compressed = try gz.compress(allocator, input);
    defer allocator.free(compressed);
    try std.testing.expect(compressed.len > 2);
    try std.testing.expectEqual(@as(u8, 0x1f), compressed[0]);
    try std.testing.expectEqual(@as(u8, 0x8b), compressed[1]);
    const decompressed = try gz.decompress(allocator, compressed);
    defer allocator.free(decompressed);
    try std.testing.expectEqualStrings(input, decompressed);
    try std.testing.expectError(error.InvalidGzip, gz.decompress(allocator, "not-gzip"));
}

test "WS 1001/1002 map responses encode upstream wire shape" {
    const allocator = std.testing.allocator;
    const sdkws = @import("sdkws");
    const pb = sdkws.pb;

    const max_entries = [_]sdkws.SeqMapEntry{
        .{ .conversation_id = "si_a_b", .seq = 9 },
        .{ .conversation_id = "sg_g", .seq = 4 },
    };
    const min_entries = [_]sdkws.SeqMapEntry{.{ .conversation_id = "si_a_b", .seq = 1 }};
    const seq_bytes = try (sdkws.GetMaxSeqResp{ .max_seqs = &max_entries, .min_seqs = &min_entries }).encode(allocator);
    defer allocator.free(seq_bytes);
    var seq_dec = pb.Decoder.init(seq_bytes);
    var max_count: usize = 0;
    var min_count: usize = 0;
    while (!seq_dec.eof()) {
        const tag = try seq_dec.decodeTag();
        _ = try seq_dec.decodeBytesSlice();
        if (tag.field_number == 1) max_count += 1;
        if (tag.field_number == 2) min_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), max_count);
    try std.testing.expectEqual(@as(usize, 1), min_count);

    const grouped = [_]sdkws.PullMsgsEntry{
        .{ .conversation_id = "si_a_b", .msgs = .{ .msgs = &.{.{ .content = "x" }}, .is_end = true } },
        .{ .conversation_id = "sg_g", .msgs = .{ .msgs = &.{.{ .content = "y" }}, .is_end = true } },
    };
    const pull_bytes = try (sdkws.PullMessageBySeqsResp{ .msgs = &grouped }).encode(allocator);
    defer allocator.free(pull_bytes);
    var pull_dec = pb.Decoder.init(pull_bytes);
    var pull_count: usize = 0;
    while (!pull_dec.eof()) {
        const tag = try pull_dec.decodeTag();
        try std.testing.expectEqual(@as(u32, 1), tag.field_number);
        _ = try pull_dec.decodeBytesSlice();
        pull_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), pull_count);
}

test "GOB request decode + ownership contract" {
    const allocator = std.testing.allocator;
    const gob = @import("modules/gob.zig");
    const encoded = try gob.encodeReq(.{
        .req_identifier = 1001,
        .token = "token-value",
        .send_id = "sender-value",
        .operation_id = "operation-value",
        .msg_incr = "incr-value",
        .data = "payload",
    }, allocator);
    defer allocator.free(encoded);

    const decoded = try gob.decodeReq(encoded, allocator);
    try std.testing.expectEqual(@as(i32, 1001), decoded.req_identifier);
    try std.testing.expectEqualStrings("token-value", decoded.token);
    try std.testing.expectEqualStrings("sender-value", decoded.send_id);
    try std.testing.expectEqualStrings("payload", decoded.data);
    // String fields borrow `encoded`; freeReq releases only owned `data`.
    gob.freeReq(decoded, allocator);
}

// ============================================================
// Message content-type filter (Go filterMsg isInInterval)
// ============================================================
test "message: content-type filter intervals (single/range)" {
    const msg_svc = @import("modules/message/service.zig");
    // Single values and ranges
    try std.testing.expect(msg_svc.contentTypeInIntervals(101, "101,201-210"));
    try std.testing.expect(msg_svc.contentTypeInIntervals(205, "101,201-210"));
    try std.testing.expect(msg_svc.contentTypeInIntervals(210, "101,201-210"));
    try std.testing.expect(!msg_svc.contentTypeInIntervals(102, "101,201-210"));
    try std.testing.expect(!msg_svc.contentTypeInIntervals(211, "101,201-210"));
    try std.testing.expect(!msg_svc.contentTypeInIntervals(101, ""));
    // Whitespace tolerance
    try std.testing.expect(msg_svc.contentTypeInIntervals(101, " 101 , 201-210 "));
    // Malformed entries are skipped
    try std.testing.expect(!msg_svc.contentTypeInIntervals(300, "abc,201-"));
}

// ============================================================
// Mark-as-read advances the reader's conversation has_read_seq
// (Go MarkMsgsAsRead: is_read + SetHasReadSeq)
// ============================================================

test "message: mark-as-read advances conversation has_read_seq" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const message_mod = @import("modules/message/api.zig");
    const conversation_mod = @import("modules/conversation/api.zig");

    const a = try ctx.register("mr_a");
    const b = try ctx.register("mr_b");
    try ctx.makeFriends(a, b);

    const m1 = try message_mod.sendMessage(.{ .send_id = a, .recv_id = b, .session_type = .single, .content_type = .text, .content = "one" });
    const m2 = try message_mod.sendMessage(.{ .send_id = a, .recv_id = b, .session_type = .single, .content_type = .text, .content = "two" });
    const conv_id = m1.conversation_id;

    // B's conversation starts unread (has_read_seq = 0, max_seq = m2.seq)
    const conv_b = (try conversation_mod.getConversation(b, conv_id)).?;
    try std.testing.expectEqual(@as(i64, 0), conv_b.has_read_seq);
    try std.testing.expect(conv_b.max_seq >= m2.seq);

    // B marks both messages read → has_read_seq advances to m2.seq
    try std.testing.expect(message_mod.markMessageRead(b, conv_id, m2.seq));
    const conv_b_read = (try conversation_mod.getConversation(b, conv_id)).?;
    try std.testing.expectEqual(m2.seq, conv_b_read.has_read_seq);
}
// ============================================================
// Read receipts enter the messages table but do NOT overwrite
// the peer's conversation preview (syncConversationTx skips them)
// ============================================================
test "message: read receipt does not overwrite conversation preview" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const message_mod = @import("modules/message/api.zig");
    const conversation_mod = @import("modules/conversation/api.zig");

    const a = try ctx.register("rr_a");
    const b = try ctx.register("rr_b");
    try ctx.makeFriends(a, b);

    const m1 = try message_mod.sendMessage(.{ .send_id = a, .recv_id = b, .session_type = .single, .content_type = .text, .content = "preview keeper" });
    const conv_id = m1.conversation_id;

    // B sends a read receipt to A (as /msg/mark_msgs_as_read does).
    const receipt_content = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"conversationID\":\"{s}\",\"hasReadSeq\":{d}}}", .{ conv_id, m1.seq });
    _ = try message_mod.sendMessage(.{
        .send_id = b,
        .recv_id = a,
        .session_type = .notification,
        .content_type = .read_receipt,
        .content = receipt_content,
        .options = .{ .is_not_notification = true },
    });

    // A's conversation preview still shows the original message.
    const conv_a = (try conversation_mod.getConversation(a, conv_id)).?;
    // latest_msg is the JSON envelope — assert the original text survives in it.
    try std.testing.expect(std.mem.indexOf(u8, conv_a.latest_msg, "preview keeper") != null);

    // Delivery: the 2200 receipt notification is pullable by the peer from
    // the n_ notification conversation (Go HasReadReceipt flow).
    const model = @import("modules/message/model.zig");
    const n_conv = try model.getConversationID(b, a, "", .single, true);
    const pulled = try message_mod.getMessages(n_conv, 0, 10);
    var receipt_pulled = false;
    for (pulled) |m| {
        if (m.content_type == .read_receipt and std.mem.eql(u8, m.sender_id, b)) {
            receipt_pulled = true;
            try std.testing.expect(std.mem.indexOf(u8, m.content, "hasReadSeq") != null);
        }
    }
    try std.testing.expect(receipt_pulled);
    try std.testing.expect(std.mem.indexOf(u8, conv_a.latest_msg, "preview keeper") != null);
    try std.testing.expect(std.mem.indexOf(u8, conv_a.latest_msg, "hasReadSeq") == null);
}

// ============================================================
// Integration: real PostgreSQL pipeline (needs a running PG)
// (register → login → friend → group → message → conversation)
// Skips gracefully when PostgreSQL is unavailable.
// ============================================================
test "integration: auth→friend→group→message pipeline (PostgreSQL)" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();

    // One async subscriber makes the bus own + free event payload copies.
    const Noop = struct {
        fn h(_: core.Event) void {}
    };
    try core.getEventBus().subscribeAsync(.message_sent, Noop.h, "itest");

    const config_mod = @import("modules/config/api.zig");
    const db_mod = @import("modules/db_postgres/service.zig");
    const user_mod = @import("modules/user/api.zig");
    const auth_mod = @import("modules/auth/api.zig");
    const friend_mod = @import("modules/friend/api.zig");
    const group_mod = @import("modules/group/api.zig");
    const message_mod = @import("modules/message/api.zig");
    const conversation_mod = @import("modules/conversation/api.zig");
    const event_bus_mod = @import("modules/event_bus/api.zig");

    config_mod.init() catch return;
    defer config_mod.deinit();
    db_mod.init() catch {
        std.log.warn("[integration] PostgreSQL unavailable — skipping", .{});
        db_mod.deinit();
        return;
    };
    defer db_mod.deinit();
    event_bus_mod.init() catch {};
    defer event_bus_mod.deinit();
    user_mod.init() catch return;
    defer user_mod.deinit();
    conversation_mod.init() catch return;
    defer conversation_mod.deinit();
    auth_mod.init() catch return;
    defer auth_mod.deinit();
    friend_mod.init() catch return;
    defer friend_mod.deinit();
    group_mod.init() catch return;
    defer group_mod.deinit();
    message_mod.init() catch return;
    defer message_mod.deinit();

    // Arena for all service results (no per-call frees needed)
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    core.setRequestAllocator(arena.allocator());
    defer core.setRequestAllocator(null);

    const suffix = core.unixNowMillis();
    const uid_a = try std.fmt.allocPrint(arena.allocator(), "it_a_{d}", .{suffix});
    const uid_b = try std.fmt.allocPrint(arena.allocator(), "it_b_{d}", .{suffix});

    // Register both users (PBKDF2 password path)
    _ = try auth_mod.registerWithPassword("IT Alice", "test1234", "", null, null, uid_a);
    _ = try auth_mod.registerWithPassword("IT Bob", "test1234", "", null, null, uid_b);

    // Login + token round-trip
    const tok_b = try auth_mod.loginWithPassword(uid_b, "test1234", 1);
    const parsed = try auth_mod.parseToken(tok_b.token);
    try std.testing.expectEqualStrings(uid_b, parsed.user_id);

    // Profile lookup
    const user_a = (try user_mod.getUser(uid_a)).?;
    try std.testing.expectEqualStrings("IT Alice", user_a.nickname);

    // Message to a non-friend must be rejected
    try std.testing.expectError(error.NotFriend, message_mod.sendMessage(.{
        .send_id = uid_a,
        .recv_id = uid_b,
        .session_type = .single,
        .content_type = .text,
        .content = "should be rejected",
    }));

    // Friend request A→B, accept (transactional)
    _ = try friend_mod.sendFriendRequest(uid_a, uid_b, "hi");
    try friend_mod.respondFriendRequest(uid_a, uid_b, true, "ok");
    const friends = try friend_mod.getFriends(uid_a);
    var found: bool = false;
    for (friends) |f| {
        if (std.mem.eql(u8, f.friend_user_id, uid_b)) found = true;
    }
    try std.testing.expect(found);

    // Group create with initial member (transactional)
    const grp = try group_mod.createGroup(.{
        .group_name = "IT Group",
        .creator_user_id = uid_a,
        .member_user_ids = &.{uid_b},
    });
    const members = try group_mod.getGroupMembers(grp.group_id);
    try std.testing.expectEqual(@as(usize, 2), members.len);

    // Message A→B (friend check passes now)
    const msg = try message_mod.sendMessage(.{
        .send_id = uid_a,
        .recv_id = uid_b,
        .session_type = .single,
        .content_type = .text,
        .content = "integration msg",
    });
    try std.testing.expect(msg.seq > 0);

    // Conversation auto-created with the message as latest
    const conv = (try conversation_mod.getConversation(uid_a, msg.conversation_id)).?;
    try std.testing.expect(std.mem.indexOf(u8, conv.latest_msg, "integration msg") != null);
}

// ============================================================
// Multi-terminal login policies (pure logic)
// ============================================================
test "multi-terminal login policies" {
    const ws_root = @import("modules/websocket/root.zig");
    // DefaultNotKick: nothing kicked
    try std.testing.expect(!ws_root.shouldKickOld(0, 1, 1, true));
    // AllLoginButSameTermKick: same platform reconnect kicks
    try std.testing.expect(ws_root.shouldKickOld(1, 1, 1, true));
    try std.testing.expect(ws_root.shouldKickOld(1, 1, 2, true)); // any old client kicked
    try std.testing.expect(!ws_root.shouldKickOld(1, 1, 2, false)); // no same-platform yet
    // SingleTerminalLogin: always kick old
    try std.testing.expect(ws_root.shouldKickOld(2, 2, 1, false));
    // WebAndOther: web coexists; non-web kicks old non-PC on same platform
    try std.testing.expect(!ws_root.shouldKickOld(3, 2, 5, true));
    try std.testing.expect(ws_root.shouldKickOld(3, 2, 2, true));
    try std.testing.expect(!ws_root.shouldKickOld(3, 3, 2, true)); // existing PC protected
    // AllLoginButSameClassKick: same class kicks regardless of platform
    try std.testing.expect(ws_root.shouldKickOld(4, 1, 2, false)); // both Mobile
    try std.testing.expect(!ws_root.shouldKickOld(4, 1, 5, false)); // Mobile vs Web
    // PCAndOther: PC coexists
    try std.testing.expect(!ws_root.shouldKickOld(5, 1, 3, true)); // new PC not kicked... (new PC → no kick)
    try std.testing.expect(ws_root.shouldKickOld(5, 2, 2, true)); // same mobile reconnects
}

// ============================================================
// Gateway HTTP contract (Testkit — no network binding)
// ============================================================
fn buildTestServer(allocator: std.mem.Allocator) !struct { server: zmodu.http.Server, catalog: zmodu.http.RouteCatalog } {
    // g_registered_paths is a process-global — initialize it on a static
    // allocator so per-test arenas cannot dangle it after deinit.
    try gateway.initRegisteredPaths(std.heap.page_allocator);
    const io = std.testing.io;

    var server = zmodu.http.Server.init(io, allocator, 0);
    // NOTE: production mounts requestArenaMiddleware here, but tests manage the
    // request arena via IntegrationCtx — mounting it would reset requestAllocator
    // to null after each dispatch (leaking later service results onto the global
    // allocator), so it is intentionally omitted.
    try server.addMiddleware(.{ .func = gateway.corsMiddleware });
    try server.addMiddleware(.{ .func = gateway.jwtAuthMiddleware });

    const AppState = struct {
        gateway: gateway.GatewayRoutes.State,
    };
    var app_state = AppState{ .gateway = .{} };
    var router = zmodu.http.Router(AppState).init(io, allocator, &server, &app_state);
    var scoped = router.scope("");
    try scoped.mountAll(.{.{ .Mod = gateway.GatewayRoutes, .state = &app_state.gateway }});
    const catalog = try router.finish();
    return .{ .server = server, .catalog = catalog };
}

test "gateway HTTP contract: health/metrics/public" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    core.initMetrics();
    defer core.deinit();
    defer gateway.deinit();

    var holder = try buildTestServer(allocator);
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    // /health — OpenIM envelope, status UP (liveness ok, db reported DOWN pre-init)
    var resp = try zmodu.http.Testkit.dispatch(&holder.server, .GET, "/health", null);
    defer resp.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 200), resp.status_code);
    try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"status\"") != null);

    // /live — liveness only (does not touch PostgreSQL)
    var live = try zmodu.http.Testkit.dispatch(&holder.server, .GET, "/live", null);
    defer live.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 200), live.status_code);
    try std.testing.expect(std.mem.indexOf(u8, live.body, "\"status\":\"ok\"") != null);

    // /metrics — Prometheus text
    var mresp = try zmodu.http.Testkit.dispatch(&holder.server, .GET, "/metrics", null);
    defer mresp.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 200), mresp.status_code);
    try std.testing.expect(std.mem.startsWith(u8, mresp.body, "# HELP"));
}

test "gateway HTTP contract: auth + 404 + CORS" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();
    defer gateway.deinit();

    var holder = try buildTestServer(allocator);
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    // Protected route without token -> 401 envelope (HTTP 200 + errCode)
    var auth = try zmodu.http.Testkit.dispatch(&holder.server, .POST, "/user/get_users_info", "{\"userIDs\":[]}");
    defer auth.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 200), auth.status_code);
    try std.testing.expect(std.mem.indexOf(u8, auth.body, "\"errCode\":401") != null);

    // Unknown path -> 404 envelope
    var notfound = try zmodu.http.Testkit.dispatch(&holder.server, .GET, "/nope", null);
    defer notfound.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 200), notfound.status_code);
    try std.testing.expect(std.mem.indexOf(u8, notfound.body, "\"errCode\":404") != null);

    // OPTIONS preflight -> 204
    var options = try zmodu.http.Testkit.dispatch(&holder.server, .OPTIONS, "/msg/send_msg", null);
    defer options.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 204), options.status_code);
}

// ============================================================
// Shared PG integration bootstrap (A2: module-level test coverage)
// Initializes the same module chain as the pipeline test. Returns
// null (caller skips) when PostgreSQL is unavailable.
// ============================================================
const IntegrationCtx = struct {
    /// Heap-allocated so its address stays stable after `init` returns
    /// (the request allocator holds a pointer into it).
    arena_ptr: *std.heap.ArenaAllocator,
    suffix: i64,

    fn init(allocator: std.mem.Allocator) ?IntegrationCtx {
        core.init(allocator, std.testing.io) catch return null;
        core.initMetrics();

        const config_mod = @import("modules/config/api.zig");
        const db_mod = @import("modules/db_postgres/service.zig");
        const user_mod = @import("modules/user/api.zig");
        const conversation_mod = @import("modules/conversation/api.zig");
        const auth_mod = @import("modules/auth/api.zig");
        const friend_mod = @import("modules/friend/api.zig");
        const group_mod = @import("modules/group/api.zig");
        const message_mod = @import("modules/message/api.zig");
        const event_bus_mod = @import("modules/event_bus/api.zig");
        const queue_mod = @import("modules/queue/api.zig");
        const push_mod = @import("modules/push/api.zig");
        const office_mod = @import("modules/office/api.zig");
        const organization_mod = @import("modules/organization/api.zig");
        const third_mod = @import("modules/third/api.zig");
        const bot_mod = @import("modules/bot/service.zig");

        config_mod.init() catch return null;
        db_mod.init() catch {
            std.log.warn("[integration] PostgreSQL unavailable — skipping", .{});
            db_mod.deinit();
            config_mod.deinit();
            core.deinit();
            return null;
        };
        event_bus_mod.init() catch {};
        user_mod.init() catch return null;
        conversation_mod.init() catch return null;
        auth_mod.init() catch return null;
        friend_mod.init() catch return null;
        group_mod.init() catch return null;
        message_mod.init() catch return null;
        queue_mod.init() catch return null;
        push_mod.init() catch return null;
        office_mod.init() catch return null;
        organization_mod.init() catch return null;
        third_mod.init() catch return null;
        bot_mod.init() catch return null;

        // One async subscriber makes the bus own + free event payload copies
        // (dispatchAsync is the last consumer; without it, emit() copies leak).
        const Noop = struct {
            fn h(_: core.Event) void {}
        };
        core.getEventBus().subscribeAsync(.message_sent, Noop.h, "a2it") catch {};
        core.getEventBus().subscribeAsync(.message_modified, Noop.h, "a2it") catch {};
        core.getEventBus().subscribeAsync(.message_recalled, Noop.h, "a2it") catch {};

        const arena_ptr = allocator.create(std.heap.ArenaAllocator) catch return null;
        arena_ptr.* = std.heap.ArenaAllocator.init(allocator);
        core.setRequestAllocator(arena_ptr.allocator());

        // zent ORM layer — same DB, so it initializes whenever PostgreSQL is
        // reachable; migrated persistence paths (collects, statistics DTO
        // scans) then exercise the zent driver in every integration test.
        const zent_db = @import("zent_db.zig");
        const zcfg = config_mod.getConfig().database;
        zent_db.init(allocator, zcfg.host, zcfg.port, zcfg.name, zcfg.user, zcfg.password) catch |err| {
            std.log.warn("[integration] zent layer unavailable ({s}) — legacy paths", .{@errorName(err)});
        };

        return .{ .arena_ptr = arena_ptr, .suffix = core.unixNowMillis() };
    }

    fn deinit(self: *IntegrationCtx) void {
        // Stop bot workers first, while the request arena is still current: an
        // in-flight AI job may still be sending a reply through message_mod
        // (allocating via serviceAllocator, which falls back to the global
        // allocator once the request allocator is cleared).
        @import("modules/bot/service.zig").deinit();
        core.setRequestAllocator(null);
        const config_mod = @import("modules/config/api.zig");
        const db_mod = @import("modules/db_postgres/service.zig");
        const user_mod = @import("modules/user/api.zig");
        const conversation_mod = @import("modules/conversation/api.zig");
        const auth_mod = @import("modules/auth/api.zig");
        const friend_mod = @import("modules/friend/api.zig");
        const group_mod = @import("modules/group/api.zig");
        const message_mod = @import("modules/message/api.zig");
        const event_bus_mod = @import("modules/event_bus/api.zig");
        const queue_mod = @import("modules/queue/api.zig");
        const push_mod = @import("modules/push/api.zig");
        const office_mod = @import("modules/office/api.zig");
        const organization_mod = @import("modules/organization/api.zig");
        const third_mod = @import("modules/third/api.zig");
        message_mod.deinit();
        third_mod.deinit();
        organization_mod.deinit();
        office_mod.deinit();
        push_mod.deinit();
        queue_mod.deinit();
        group_mod.deinit();
        friend_mod.deinit();
        auth_mod.deinit();
        conversation_mod.deinit();
        user_mod.deinit();
        event_bus_mod.deinit();
        // zent pool closes before db_postgres: migrated paths must not touch
        // it after this point (the guard in deinit makes it idempotent).
        @import("zent_db.zig").deinit();
        db_mod.deinit();
        config_mod.deinit();
        const gw_root = @import("modules/gateway/root.zig");
        gw_root.deinit(); // release RTC in-memory rooms (global allocator)
        self.arena_ptr.deinit();
        std.testing.allocator.destroy(self.arena_ptr);
        core.deinit();
    }

    fn uid(self: *IntegrationCtx, tag: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.arena_ptr.allocator(), "a2_{s}_{d}", .{ tag, self.suffix });
    }

    /// Register a user with a unique id, returning its uid.
    fn register(self: *IntegrationCtx, tag: []const u8) ![]const u8 {
        const auth_mod = @import("modules/auth/api.zig");
        const id = try self.uid(tag);
        const nickname = try std.fmt.allocPrint(self.arena_ptr.allocator(), "A2 {s}", .{tag});
        _ = try auth_mod.registerWithPassword(nickname, "test1234", "", null, null, id);
        return id;
    }

    /// Make a and b friends (request + accept).
    fn makeFriends(self: *IntegrationCtx, a: []const u8, b: []const u8) !void {
        _ = self;
        const friend_mod = @import("modules/friend/api.zig");
        _ = try friend_mod.sendFriendRequest(a, b, "hi");
        try friend_mod.respondFriendRequest(a, b, true, "ok");
    }
};

// ============================================================
// zent ORM pilot: pooled zent client ↔ zim persistence interop
// on the same `users` table (two independent PostgreSQL stacks)
// ============================================================
test "zent: ORM client interops with zim persistence on users" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    const zent = @import("zent");
    const user_mod = @import("modules/user/api.zig");

    const client = zent_db.getClient() orelse {
        std.log.warn("[zent] layer not initialized — skipping", .{});
        return;
    };
    const UserClient = @TypeOf(client.user);
    const user_info = UserClient.entity_info;
    const preds = client.user.predicates;
    const uid = try ctx.uid("zentpilot");

    // 1) zent Create → real row in zim's users table
    var created = try zent.crud_helpers.create(client.user, .{
        .user_id = uid,
        .nickname = "Zent Pilot",
        .gender = 2,
    });
    defer zent_db.deinitRow(user_info, &created);
    try std.testing.expectEqualStrings(uid, created.user_id);

    // 2) zim persistence reads the zent-written row (cross-stack read;
    // result strings live in the request arena — no manual free)
    const u = (try user_mod.getUser(uid)).?;
    try std.testing.expectEqualStrings("Zent Pilot", u.nickname);

    // 3) zent Update → zim sees the change
    const n_updated = try zent.crud_helpers.update(client.user, .{ .nickname = "Zent Pilot v2" }, .{preds.user_idEQ(.{ .string = uid })});
    try std.testing.expectEqual(@as(usize, 1), n_updated);
    const u_after = (try user_mod.getUser(uid)).?;
    try std.testing.expectEqualStrings("Zent Pilot v2", u_after.nickname);

    // 4) zent read-back (typed entity, string pk) + cleanup via zent delete
    var fetched = (try zent.crud_helpers.first(client.user, .{preds.user_idEQ(.{ .string = uid })})).?;
    defer zent_db.deinitRow(user_info, &fetched);
    try std.testing.expectEqual(@as(i64, 2), fetched.gender);
    try std.testing.expectEqualStrings("Zent Pilot v2", fetched.nickname);

    const n_del = try zent.crud_helpers.delete(client.user, .{preds.user_idEQ(.{ .string = uid })});
    try std.testing.expectEqual(@as(usize, 1), n_del);
    try std.testing.expect((try user_mod.getUser(uid)) == null);
}

// ============================================================
// zent migration slice 1: collects — the service layer runs on
// the zent-backed persistence (INSERT..RETURNING DTO scan, typed
// entity delete, aliased-column list scan) end to end
// ============================================================
test "zent: collects CRUD through office service" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    if (zent_db.getClient() == null) {
        std.log.warn("[zent] layer not initialized — skipping", .{});
        return;
    }

    const office_mod = @import("modules/office/api.zig");
    const arena = ctx.arena_ptr.allocator();
    const a = try ctx.register("col_a");

    // addCollect → INSERT..RETURNING scanned into model.Collect by column name
    const c1 = try office_mod.addCollect(a, "msg", "{\"text\":\"first\"}", "uuid-1");
    try std.testing.expect(c1.create_time > 0);
    const c2 = try office_mod.addCollect(a, "card", "{\"text\":\"second\"}", "uuid-2");
    const other = try ctx.register("col_b");
    const c3 = try office_mod.addCollect(other, "msg", "{\"text\":\"other user\"}", "uuid-3");

    // getCollects (all types) — zent driver list scan, IN clause omitted
    const all = try office_mod.getCollects(arena, a, &.{}, 1, 10);
    try std.testing.expectEqual(@as(usize, 2), all.len);

    // getCollects (type filter) — dynamic IN clause through the zent driver
    const filtered = try office_mod.getCollects(arena, a, &.{"msg"}, 1, 10);
    try std.testing.expectEqual(@as(usize, 1), filtered.len);
    try std.testing.expectEqualStrings("uuid-1", filtered[0].uuid);

    // ownership check: delete uses id AND user_id predicates — the other
    // user's row must survive a foreign delete attempt
    _ = try office_mod.removeCollect(a, &.{c2.id});
    const after_del = try office_mod.getCollects(arena, a, &.{}, 1, 10);
    try std.testing.expectEqual(@as(usize, 1), after_del.len);

    // cleanup (typed entity delete: id + user_id predicates)
    _ = try office_mod.removeCollect(a, &.{c1.id});
    _ = try office_mod.removeCollect(other, &.{c3.id});
    const final_rows = try office_mod.getCollects(arena, a, &.{}, 1, 10);
    try std.testing.expectEqual(@as(usize, 0), final_rows.len);
}

// ============================================================
// zent migration slice 2: auth tokens / verification codes /
// fcm tokens / webhook events — service layer on the zent-backed
// persistence (driver exec for SQL-computed writes, DTO scans
// for reads)
// ============================================================
test "zent: auth token + verification code + fcm + webhook lifecycle" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[zent] layer not initialized — skipping", .{});
        return;
    }

    const core_mod = core;
    const auth_mod = @import("modules/auth/api.zig");
    const third_mod = @import("modules/third/api.zig");
    const arena = ctx.arena_ptr.allocator();

    // -- auth_tokens: login stores → parseToken reads → forceLogout deletes --
    const uid = try ctx.register("tok_a");
    const tok = try auth_mod.loginWithPassword(uid, "test1234", 3);
    const parsed = try auth_mod.parseToken(tok.token);
    try std.testing.expectEqualStrings(uid, parsed.user_id);
    try std.testing.expectEqual(@as(i32, 3), parsed.platform_id);
    try std.testing.expect(parsed.expire_time > core_mod.unixNowSeconds());

    auth_mod.forceLogout(uid);
    try std.testing.expectError(error.InvalidToken, auth_mod.parseToken(tok.token));

    // -- auth_verification_codes: create → 60s rate limit → wrong code
    //    (not consumed) → correct code (consumed) --
    const email = try std.fmt.allocPrint(arena, "a2_vc_{d}@test.dev", .{ctx.suffix});
    const code = try auth_mod.sendVerificationCode(null, email, null);
    try std.testing.expectEqual(@as(usize, 6), code.len);
    try std.testing.expectError(error.CodeTooFrequent, auth_mod.sendVerificationCode(null, email, null));

    // wrong code must not consume the stored code (1/1e6 collision guard)
    const probe = if (std.mem.eql(u8, code, "999999")) "999998" else "999999";
    try std.testing.expect(!auth_mod.verifyCode(null, email, null, probe));
    try std.testing.expect(auth_mod.verifyCode(null, email, null, code));
    try std.testing.expect(!auth_mod.verifyCode(null, email, null, code)); // one-time use

    // after consumption the target is free again — resend + consume to clean up
    const code2 = try auth_mod.sendVerificationCode(null, email, null);
    try std.testing.expect(auth_mod.verifyCode(null, email, null, code2));

    // -- fcm_tokens: upsert on (user_id, platform_id) + per-platform read --
    try third_mod.saveFCMToken(uid, 2, "fcm-token-aaa");
    try std.testing.expectEqualStrings("fcm-token-aaa", (try third_mod.getFCMToken(uid, 2)).?);
    try third_mod.saveFCMToken(uid, 2, "fcm-token-bbb");
    try std.testing.expectEqualStrings("fcm-token-bbb", (try third_mod.getFCMToken(uid, 2)).?);
    try std.testing.expect((try third_mod.getFCMToken(uid, 9)) == null);

    // -- webhook_events: queue → pending scan → mark delivered --
    const payload = try std.fmt.allocPrint(arena, "{{\"tag\":{d}}}", .{ctx.suffix});
    try third_mod.queueWebhookEvent("zent_slice2_test", payload);
    var found: ?i32 = null;
    var pending = try third_mod.getPendingWebhookEvents(arena, 100);
    for (pending.events) |ev| {
        if (std.mem.eql(u8, ev.event_type, "zent_slice2_test") and std.mem.eql(u8, ev.payload, payload)) found = ev.id;
    }
    try std.testing.expect(found != null);
    try third_mod.markWebhookEventDelivered(found.?);
    pending = try third_mod.getPendingWebhookEvents(arena, 100);
    for (pending.events) |ev| {
        if (ev.id == found.?) return error.DeliveredEventStillPending;
    }
}

// ============================================================
// Verification code: phone target with a non-empty area code
// round-trips (Phase 79 fix — verify used to hardcode the area
// code away, so any code sent with one could never be verified)
// ============================================================
test "verification code: area-code phone target round-trips" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const arena = ctx.arena_ptr.allocator();
    const phone = try std.fmt.allocPrint(arena, "138{d:0>8}", .{@mod(ctx.suffix, 100000000)});
    const code = try auth_mod.sendVerificationCode(phone, null, "86");
    try std.testing.expect(auth_mod.verifyCode(phone, null, "86", code));
}

// ============================================================
// zent migration slice 3: office work moments + tags — service
// layer on the zent-backed persistence (12-column WorkMoment
// DTO scans, JSONB writes via driver exec, per-tag member
// subqueries)
// ============================================================
test "zent: office work moment + tag lifecycle through service" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[zent] layer not initialized — skipping", .{});
        return;
    }

    const office_mod = @import("modules/office/api.zig");
    const arena = ctx.arena_ptr.allocator();
    const a = try ctx.register("wm_a"); // author
    const b = try ctx.register("wm_b"); // friend / liker / commenter
    try ctx.makeFriends(a, b);

    // create with @b → create_time set, empty like/comment arrays
    const at_json = try std.fmt.allocPrint(arena, "[\"{s}\"]", .{b});
    const wm = try office_mod.createWorkMoment(.{
        .user_id = a,
        .content = "hello moment",
        .metas = "[]",
        .permission = "0",
        .at_user_ids = at_json,
        .permission_user_ids = "[]",
    });
    try std.testing.expect(wm.create_time > 0);

    // get re-reads with the users JOIN → author profile attached
    const got = (try office_mod.getWorkMoment(wm.id)).?;
    try std.testing.expectEqualStrings("hello moment", got.content);
    try std.testing.expectEqualStrings("A2 wm_a", got.nickname);

    // like is idempotent-guarded: first succeeds, duplicate is a no-op
    try std.testing.expect(office_mod.likeWorkMoment(wm.id, b, "A2 wm_b", ""));
    try std.testing.expect(!office_mod.likeWorkMoment(wm.id, b, "A2 wm_b", ""));
    const liked = (try office_mod.getWorkMoment(wm.id)).?;
    // PG jsonb text output normalizes separators (": "), so match the bare id
    try std.testing.expect(std.mem.indexOf(u8, liked.like_users, b) != null);

    // comment appends into the JSONB array
    try std.testing.expect(office_mod.addComment(wm.id, b, "A2 wm_b", "", null, null, null, "nice!"));
    const commented = (try office_mod.getWorkMoment(wm.id)).?;
    try std.testing.expect(std.mem.indexOf(u8, commented.comments, "nice!") != null);

    // unread: author sees like/comment activity, @'d user sees the moment
    try std.testing.expect(office_mod.getUnreadWorkMomentsCount(a) > 0);
    try std.testing.expect(office_mod.getUnreadWorkMomentsCount(b) > 0);
    office_mod.clearUnreadWorkMoments(a, 3);
    try std.testing.expectEqual(@as(u32, 0), office_mod.getUnreadWorkMomentsCount(a));

    // send list (own) and recv list (friend feed, permission '0' default)
    const send_list = try office_mod.getSendWorkMoments(arena, a, b, 1, 10);
    try std.testing.expectEqual(@as(usize, 1), send_list.len);
    const recv_list = try office_mod.getRecvWorkMoments(arena, b, 1, 10);
    try std.testing.expect(recv_list.len >= 1);
    try std.testing.expect(std.mem.indexOf(u8, recv_list[0].content, "hello moment") != null);
    try std.testing.expect((try office_mod.getRecvWorkMomentsCount(b)) >= 1);

    // relevant feed (own moments) contains it
    const relevant = try office_mod.findRelevantWorkMoments(arena, a, 1, 10);
    try std.testing.expect(relevant.len >= 1);

    // tags: create with member → getTags fills user_id_list from tag_members
    const tag = try office_mod.createTag(.{ .user_id = a, .tag_name = "friends", .user_ids = &.{b} });
    try std.testing.expectEqualStrings("friends", tag.tag_name);
    var tags = try office_mod.getTags(arena, a);
    try std.testing.expectEqual(@as(usize, 1), tags.len);
    try std.testing.expectEqual(@as(usize, 1), tags[0].user_id_list.len);
    try std.testing.expectEqualStrings(b, tags[0].user_id_list[0]);

    // update: rename + add members
    try std.testing.expect(try office_mod.updateTag(.{ .tag_id = tag.id, .tag_name = "best", .add_user_ids = &.{a} }));
    tags = try office_mod.getTags(arena, a);
    try std.testing.expectEqualStrings("best", tags[0].tag_name);
    try std.testing.expectEqual(@as(usize, 2), tags[0].user_id_list.len);

    // unlike + delete work moment; delete tag
    try std.testing.expect(office_mod.unlikeWorkMoment(wm.id, b));
    try std.testing.expect(office_mod.deleteWorkMoment(wm.id, a));
    try std.testing.expect((try office_mod.getWorkMoment(wm.id)) == null);
    try std.testing.expect(try office_mod.deleteTag(tag.id));
    tags = try office_mod.getTags(arena, a);
    try std.testing.expectEqual(@as(usize, 0), tags.len);
}

// ============================================================
// A2-T1: friend blacklist — add/remove + message blocking
// ============================================================
test "friend blacklist blocks messages both ways until removed" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const friend_mod = @import("modules/friend/api.zig");
    const message_mod = @import("modules/message/api.zig");

    const a = try ctx.register("blk_a");
    const b = try ctx.register("blk_b");
    const c = try ctx.register("blk_c");

    // A blocks C (no friendship needed to block)
    try friend_mod.addBlack(a, c);
    const blacks = try friend_mod.getBlacks(a);
    var blocked_c = false;
    for (blacks) |bl| {
        if (std.mem.eql(u8, bl.block_user_id, c)) blocked_c = true;
    }
    try std.testing.expect(blocked_c);

    // A->C and C->A messages both rejected while blocked
    try std.testing.expectError(error.Blacklisted, message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = c,
        .session_type = .single,
        .content_type = .text,
        .content = "blocked",
    }));
    try std.testing.expectError(error.Blacklisted, message_mod.sendMessage(.{
        .send_id = c,
        .recv_id = a,
        .session_type = .single,
        .content_type = .text,
        .content = "blocked",
    }));

    // A and B are friends — unaffected by the blacklist
    try ctx.makeFriends(a, b);
    const ok = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .session_type = .single,
        .content_type = .text,
        .content = "fine",
    });
    try std.testing.expect(ok.seq > 0);

    // Unblock C: C->A now fails only because they are not friends
    _ = try friend_mod.removeBlack(a, c);
    try std.testing.expectError(error.NotFriend, message_mod.sendMessage(.{
        .send_id = c,
        .recv_id = a,
        .session_type = .single,
        .content_type = .text,
        .content = "not friend anymore",
    }));
}

test "friend: chatRelation snapshot combines direction blocks and friendship" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const friend_mod = @import("modules/friend/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const a = try ctx.register("rel_a");
    const b = try ctx.register("rel_b");

    // Batch user lookup (friend/JSSDK read paths): found users returned, unknown
    // ids skipped, empty input returns an empty slice.
    const batch = try user_mod.getUsersByIds(&.{ a, b, "no_such_user_batch" });
    try std.testing.expectEqual(@as(usize, 2), batch.len);
    const empty_batch = try user_mod.getUsersByIds(&.{});
    try std.testing.expectEqual(@as(usize, 0), empty_batch.len);

    // Strangers: neither blocked nor friends.
    var rel = friend_mod.chatRelation(a, b);
    try std.testing.expect(!rel.blocked());
    try std.testing.expect(!rel.friends);

    // Friends: symmetric.
    try ctx.makeFriends(a, b);
    rel = friend_mod.chatRelation(a, b);
    try std.testing.expect(rel.friends);
    try std.testing.expect(friend_mod.chatRelation(b, a).friends);

    // A blocks B: addBlack drops the friendship; direction is relative to the
    // first argument (blocked_self for A->B, blocked_peer for B->A).
    try friend_mod.addBlack(a, b);
    rel = friend_mod.chatRelation(a, b);
    try std.testing.expect(rel.blocked_self);
    try std.testing.expect(!rel.blocked_peer);
    try std.testing.expect(!rel.friends);
    const rev = friend_mod.chatRelation(b, a);
    try std.testing.expect(!rev.blocked_self);
    try std.testing.expect(rev.blocked_peer);
    try std.testing.expect(rev.blocked());
    _ = try friend_mod.removeBlack(a, b);
}

// ============================================================
// A2-T2: group dismissal — members removed, messages rejected
// ============================================================
test "group: sendGuard + member ids + member count summary" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const group_mod = @import("modules/group/api.zig");
    const a = try ctx.register("grp_guard_a");
    const b = try ctx.register("grp_guard_b");
    const c = try ctx.register("grp_guard_c");
    const gid = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "grp_guard_{d}", .{ctx.suffix});
    _ = try group_mod.createGroup(.{
        .group_id = gid,
        .group_name = "Guard Group",
        .creator_user_id = a,
        .member_user_ids = &.{b},
    });
    defer _ = group_mod.dismissGroup(gid) catch {};

    // One-query guard: existing member vs non-member vs missing group.
    const member_guard = group_mod.sendGuard(gid, a);
    try std.testing.expect(member_guard.exists);
    try std.testing.expect(member_guard.is_member);
    try std.testing.expectEqual(@as(i64, 0), member_guard.mute_end_time);
    const outsider_guard = group_mod.sendGuard(gid, c);
    try std.testing.expect(outsider_guard.exists);
    try std.testing.expect(!outsider_guard.is_member);
    const missing_guard = group_mod.sendGuard("no_such_group_id", a);
    try std.testing.expect(!missing_guard.exists);

    // Lightweight member ids (no profile columns).
    const ids = try group_mod.getMemberIds(gid);
    try std.testing.expectEqual(@as(usize, 2), ids.len);
    var saw_a = false;
    var saw_b = false;
    for (ids) |uid| {
        if (std.mem.eql(u8, uid, a)) saw_a = true;
        if (std.mem.eql(u8, uid, b)) saw_b = true;
    }
    try std.testing.expect(saw_a and saw_b);

    // Group + member count summary in one query; timestamps must be real
    // epoch seconds (regression for COUNT-column parse alignment).
    const summary = group_mod.getGroupWithMemberCount(gid).?;
    try std.testing.expectEqual(@as(i64, 2), summary.member_count);
    try std.testing.expect(summary.group.create_time > 1_000_000_000);
    try std.testing.expect(summary.group.updated_at > 1_000_000_000);
    try std.testing.expectEqual(@as(i64, 2), group_mod.getGroup(gid).?.member_count);
}

test "group dismiss removes members and blocks further messages" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const group_mod = @import("modules/group/api.zig");
    const message_mod = @import("modules/message/api.zig");

    const a = try ctx.register("grp_a");
    const b = try ctx.register("grp_b");

    const grp = try group_mod.createGroup(.{
        .group_name = "A2 Group",
        .creator_user_id = a,
        .member_user_ids = &.{b},
    });
    const members_before = try group_mod.getGroupMembers(grp.group_id);
    try std.testing.expectEqual(@as(usize, 2), members_before.len);

    // Member message works before dismissal
    const ok = try message_mod.sendMessage(.{
        .send_id = b,
        .recv_id = a,
        .group_id = grp.group_id,
        .session_type = .group,
        .content_type = .text,
        .content = "in group",
    });
    try std.testing.expect(ok.seq > 0);

    // Dismiss: members gone, group gone
    try std.testing.expect(try group_mod.dismissGroup(grp.group_id));
    try std.testing.expectEqual(@as(usize, 0), (try group_mod.getGroupMembers(grp.group_id)).len);
    try std.testing.expect(!group_mod.isMember(grp.group_id, b));

    // Post-dismissal message rejected (group row is physically deleted —
    // matches Go: dismissed group reports group-not-found)
    try std.testing.expectError(error.GroupNotFound, message_mod.sendMessage(.{
        .send_id = b,
        .recv_id = a,
        .group_id = grp.group_id,
        .session_type = .group,
        .content_type = .text,
        .content = "after dismiss",
    }));
}

// ============================================================
// A2-T3: message edit + recall semantics
// ============================================================
test "message modify sets is_edit, recall sets is_revoke, sender-only" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const message_mod = @import("modules/message/api.zig");

    const a = try ctx.register("ed_a");
    const b = try ctx.register("ed_b");
    try ctx.makeFriends(a, b);

    const msg = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .session_type = .single,
        .content_type = .text,
        .content = "original",
    });
    try std.testing.expect(!msg.is_edit);

    // Non-sender cannot modify
    try std.testing.expect(!try message_mod.modifyMessage(msg.conversation_id, msg.seq, b, "hijacked"));

    // Sender modifies
    try std.testing.expect(try message_mod.modifyMessage(msg.conversation_id, msg.seq, a, "edited"));
    const after_edit = (try message_mod.getMessages(msg.conversation_id, 0, 1))[0];
    try std.testing.expectEqualStrings("edited", after_edit.content);
    try std.testing.expect(after_edit.is_edit);
    try std.testing.expect(after_edit.edit_time > 0);

    // Recall by sender
    try std.testing.expect(try message_mod.recallMessage(msg.conversation_id, msg.seq, a));
    const after_recall = (try message_mod.getMessages(msg.conversation_id, 0, 1))[0];
    try std.testing.expect(after_recall.is_revoke);
}

// ============================================================
// A2-T4: conversation seq monotonicity + maxSeq
// ============================================================
test "message options: persistent/history/unread semantics" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const message_mod = @import("modules/message/api.zig");
    const conversation_mod = @import("modules/conversation/api.zig");
    const a = try ctx.register("opt_a");
    const b = try ctx.register("opt_b");
    try ctx.makeFriends(a, b);

    // isPersistent=false: no DB row, no conversation seq advance.
    const transient = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .session_type = .single,
        .content_type = .text,
        .content = "ephemeral",
        .options = .{ .is_persistent = false, .is_history = false, .is_unread_count = false },
    });
    try std.testing.expectEqual(@as(i64, 0), transient.seq);
    try std.testing.expectEqual(@as(usize, 0), (try message_mod.getMessages(transient.conversation_id, 0, 10)).len);

    // isHistory=false: stored and seq-addressable, but hidden from history.
    const hidden = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .session_type = .single,
        .content_type = .text,
        .content = "no-history",
        .options = .{ .is_history = false },
    });
    try std.testing.expect((try message_mod.getMessages(hidden.conversation_id, 0, 10)).len == 0);
    const by_seq = try message_mod.getMessagesBySeqList(hidden.conversation_id, &.{hidden.seq});
    try std.testing.expectEqual(@as(usize, 1), by_seq.len);

    // isUnreadCount=false: recipient conversation is already read to that seq.
    const no_unread = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .session_type = .single,
        .content_type = .text,
        .content = "do-not-count",
        .options = .{ .is_unread_count = false },
    });
    const conv = (try conversation_mod.getConversation(b, no_unread.conversation_id)).?;
    try std.testing.expectEqual(no_unread.seq, conv.has_read_seq);
}

test "message content is JSON-escaped in conversation preview" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const message_mod = @import("modules/message/api.zig");
    const conversation_mod = @import("modules/conversation/api.zig");
    const a = try ctx.register("json_a");
    const b = try ctx.register("json_b");
    try ctx.makeFriends(a, b);
    const content = "quote \" backslash \\ newline\n tab\t";
    const msg = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .session_type = .single,
        .content_type = .text,
        .content = content,
    });
    const conv = (try conversation_mod.getConversation(b, msg.conversation_id)).?;
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, conv.latest_msg, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings(content, parsed.value.object.get("content").?.string);
}

test "message destructive operations are scoped to caller and requested IDs" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const message_mod = @import("modules/message/api.zig");
    const a = try ctx.register("safe_a");
    const b = try ctx.register("safe_b");
    const c = try ctx.register("safe_c");
    try ctx.makeFriends(a, b);
    try ctx.makeFriends(b, c);

    const ab = try message_mod.getConversationID(a, b, "", .single, false);
    const bc = try message_mod.getConversationID(b, c, "", .single, false);
    const id_keep = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "keep-{d}", .{ctx.suffix});
    const id_delete = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "delete-{d}", .{ctx.suffix});
    const id_other = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "other-{d}", .{ctx.suffix});

    _ = try message_mod.sendMessage(.{ .send_id = a, .client_msg_id = id_keep, .recv_id = b, .session_type = .single, .content_type = .text, .content = "keep" });
    _ = try message_mod.sendMessage(.{ .send_id = a, .client_msg_id = id_delete, .recv_id = b, .session_type = .single, .content_type = .text, .content = "delete" });
    _ = try message_mod.sendMessage(.{ .send_id = b, .client_msg_id = id_other, .recv_id = a, .session_type = .single, .content_type = .text, .content = "other" });
    _ = try message_mod.sendMessage(.{ .send_id = b, .recv_id = c, .session_type = .single, .content_type = .text, .content = "survivor" });

    const wrong_caller = [_][]const u8{id_delete};
    try std.testing.expectEqual(@as(usize, 0), try message_mod.deleteMsgPhysical(ab, &wrong_caller, b));
    try std.testing.expectEqual(@as(usize, 1), try message_mod.deleteMsgPhysical(ab, &wrong_caller, a));

    const after_delete = try message_mod.getMessages(ab, 0, 10);
    try std.testing.expectEqual(@as(usize, 2), after_delete.len);
    var keep_seq: ?i64 = null;
    for (after_delete) |msg| {
        if (std.mem.eql(u8, msg.client_msg_id, id_keep)) keep_seq = msg.seq;
    }
    const seq = keep_seq.?;
    try std.testing.expect(!try message_mod.recallMessage(ab, seq, b));
    try std.testing.expect(try message_mod.recallMessage(ab, seq, a));

    try message_mod.clearAllMessages(a);
    const after_clear = try message_mod.getMessages(ab, 0, 10);
    const unrelated = try message_mod.getMessages(bc, 0, 10);
    try std.testing.expectEqual(@as(usize, 0), after_clear.len);
    try std.testing.expectEqual(@as(usize, 1), unrelated.len);
}

test "conversation seq increments monotonically and maxSeq tracks head" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const message_mod = @import("modules/message/api.zig");

    const a = try ctx.register("sq_a");
    const b = try ctx.register("sq_b");
    try ctx.makeFriends(a, b);

    var prev_seq: i64 = 0;
    var conv_id: []const u8 = "";
    inline for (1..4) |i| {
        const m = try message_mod.sendMessage(.{
            .send_id = a,
            .recv_id = b,
            .session_type = .single,
            .content_type = .text,
            .content = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "seq msg {d}", .{i}),
        });
        conv_id = m.conversation_id;
        try std.testing.expect(m.seq > prev_seq);
        prev_seq = m.seq;
    }
    try std.testing.expect(prev_seq > 0);

    // maxSeq equals the last sent seq
    try std.testing.expectEqual(prev_seq, message_mod.getMaxSeq(conv_id));

    // Pull returns all 3, newest first
    const msgs = try message_mod.getMessages(conv_id, 0, 10);
    try std.testing.expectEqual(@as(usize, 3), msgs.len);
    try std.testing.expectEqual(prev_seq, msgs[0].seq);
    try std.testing.expectEqual(@as(i64, 1), msgs[2].seq);

    // By-seq-list returns in requested order
    const by_list = try message_mod.getMessagesBySeqList(conv_id, &.{ 1, 2, 3 });
    try std.testing.expectEqual(@as(usize, 3), by_list.len);
    try std.testing.expectEqual(@as(i64, 1), by_list[0].seq);
    try std.testing.expectEqual(@as(i64, 3), by_list[2].seq);
}

test "security: token identity is bound across sensitive HTTP handlers" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const a = try ctx.register("sec_a");
    const b = try ctx.register("sec_b");
    const tok_a = try auth_mod.loginWithPassword(a, "test1234", 1);
    const header_a: zmodu.http.Testkit.HeaderPair = .{ "token", tok_a.token };

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    var no_token = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/auth/get_user_token", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"platformID\":1}}", .{b}),
    });
    defer no_token.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, no_token.body, "\"errCode\":401") != null);

    var cross_token = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/auth/get_user_token", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"platformID\":1}}", .{b}),
        .headers = &.{header_a},
    });
    defer cross_token.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, cross_token.body, "\"errCode\":10005") != null);

    var reset = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/password/reset", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"currentPassword\":\"test1234\",\"newPassword\":\"newpass123\"}}", .{b}),
        .headers = &.{header_a},
    });
    defer reset.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, reset.body, "\"errCode\":10005") != null);

    var send = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/send_msg", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"sendID\":\"{s}\",\"recvID\":\"{s}\",\"sessionType\":1,\"contentType\":101,\"content\":\"forbidden\"}}", .{ b, a }),
        .headers = &.{header_a},
    });
    defer send.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, send.body, "\"errCode\":10005") != null);

    var clear = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/user_clear_all_msg", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\"}}", .{b}),
        .headers = &.{header_a},
    });
    defer clear.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, clear.body, "\"errCode\":10005") != null);

    var friend_list = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/friend/get_friend_list", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\"}}", .{b}),
        .headers = &.{header_a},
    });
    defer friend_list.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, friend_list.body, "\"errCode\":10005") != null);

    var conv_list = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/conversation/get_all_conversations", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"ownerUserID\":\"{s}\"}}", .{b}),
        .headers = &.{header_a},
    });
    defer conv_list.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, conv_list.body, "\"errCode\":10005") != null);

    // Without a delivery gateway or dev exposure, code sending fails and the
    // response never contains the code.
    var code_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/code/send", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"email\":\"code-{d}@example.test\"}}", .{ctx.suffix}),
    });
    defer code_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, code_resp.body, "\"errCode\":0") == null);
    try std.testing.expect(std.mem.indexOf(u8, code_resp.body, "\"code\"") == null);

    // Phone registration requires a valid, one-time verification code.
    const phone = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "1555{d}", .{ctx.suffix});
    const phone_code = try auth_mod.sendVerificationCode(phone, null, "1");
    var phone_reg = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/register", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"platform\":1,\"verifyCode\":\"{s}\",\"user\":{{\"nickname\":\"phone\",\"phoneNumber\":\"{s}\",\"areaCode\":\"1\",\"password\":\"test1234\"}}}}", .{ phone_code, phone }),
    });
    defer phone_reg.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, phone_reg.body, "\"errCode\":0") != null);

    // Bulk user registration is an admin-only API.
    const create_user_body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"users\":[{{\"userID\":\"bulk_{d}\",\"nickname\":\"bulk\"}}]}}", .{ctx.suffix});
    var bulk_no_token = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/user_register", .{
        .body = create_user_body,
    });
    defer bulk_no_token.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, bulk_no_token.body, "\"errCode\":401") != null);

    var bulk_regular = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/user_register", .{
        .body = create_user_body,
        .headers = &.{header_a},
    });
    defer bulk_regular.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, bulk_regular.body, "\"errCode\":10005") != null);
}

test "security: group mutations require owner/admin role" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const group_mod = @import("modules/group/api.zig");
    const owner = try ctx.register("gsec_owner");
    const member = try ctx.register("gsec_member");
    const outsider = try ctx.register("gsec_outsider");
    const invited = try ctx.register("gsec_invited");
    const gid = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "gsec_{d}", .{ctx.suffix});
    _ = try group_mod.createGroup(.{
        .group_id = gid,
        .group_name = "security group",
        .creator_user_id = owner,
        .member_user_ids = &.{member},
    });
    const tok_owner = try auth_mod.loginWithPassword(owner, "test1234", 1);
    const tok_member = try auth_mod.loginWithPassword(member, "test1234", 1);
    const tok_outsider = try auth_mod.loginWithPassword(outsider, "test1234", 1);

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\",\"invitedUserIDs\":[\"{s}\"]}}", .{ gid, invited });
    for ([_]zmodu.http.Testkit.HeaderPair{
        .{ "token", tok_member.token },
        .{ "token", tok_outsider.token },
    }) |header| {
        var resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/invite_user_to_group", .{
            .body = body,
            .headers = &.{header},
        });
        defer resp.deinit(kit_arena.allocator());
        try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"errCode\":10005") != null);
    }
    try std.testing.expect(group_mod.getMember(gid, invited) == null);

    var member_list = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/get_group_member_list", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\"}}", .{gid}),
        .headers = &.{.{ "token", tok_outsider.token }},
    });
    defer member_list.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, member_list.body, "\"errCode\":10005") != null);

    var batch = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/get_incremental_group_members_batch", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"reqList\":[{{\"groupID\":\"{s}\",\"version\":0,\"versionID\":\"\"}}]}}", .{ owner, gid }),
        .headers = &.{.{ "token", tok_owner.token }},
    });
    defer batch.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, batch.body, "\"respList\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, batch.body, "\"versionID\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, batch.body, "\"group\"") != null);

    var dismiss = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/dismiss_group", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\"}}", .{gid}),
        .headers = &.{.{ "token", tok_outsider.token }},
    });
    defer dismiss.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, dismiss.body, "\"errCode\":10005") != null);
    try std.testing.expect(group_mod.getGroup(gid) != null);

    var owner_dismiss = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/dismiss_group", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\"}}", .{gid}),
        .headers = &.{.{ "token", tok_owner.token }},
    });
    defer owner_dismiss.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, owner_dismiss.body, "\"errCode\":0") != null);
}

test "notifications: kick/mute/member-info/remark emits carry tip payloads" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const Capture = struct {
        var alloc: std.mem.Allocator = undefined;
        var enabled: bool = false;
        var left: ?[]u8 = null;
        var muted: ?[]u8 = null;
        var member_info: ?[]u8 = null;
        var remark: ?[]u8 = null;

        fn store(slot: *?[]u8, payload: []const u8) void {
            if (!enabled) return;
            if (slot.*) |old| alloc.free(old);
            slot.* = alloc.dupe(u8, payload) catch null;
        }
        fn onLeft(ev: core.Event) void {
            store(&left, ev.payload);
        }
        fn onMuted(ev: core.Event) void {
            store(&muted, ev.payload);
        }
        fn onMemberInfo(ev: core.Event) void {
            store(&member_info, ev.payload);
        }
        fn onRemark(ev: core.Event) void {
            store(&remark, ev.payload);
        }
        fn reset() void {
            enabled = false;
            if (left) |p| alloc.free(p);
            if (muted) |p| alloc.free(p);
            if (member_info) |p| alloc.free(p);
            if (remark) |p| alloc.free(p);
            left = null;
            muted = null;
            member_info = null;
            remark = null;
        }
    };
    Capture.alloc = allocator;
    const eb = core.getEventBus();
    try eb.subscribe(.group_member_left, Capture.onLeft, "test-notify");
    try eb.subscribe(.group_muted, Capture.onMuted, "test-notify");
    try eb.subscribe(.group_member_info_changed, Capture.onMemberInfo, "test-notify");
    try eb.subscribe(.friend_remark_set, Capture.onRemark, "test-notify");
    Capture.enabled = true;
    defer Capture.reset();

    const group_mod = @import("modules/group/api.zig");
    const friend_mod = @import("modules/friend/api.zig");
    const arena = ctx.arena_ptr.allocator();
    const owner = try ctx.register("ntf_owner");
    const member = try ctx.register("ntf_member");
    const third = try ctx.register("ntf_third");
    const gid = try std.fmt.allocPrint(arena, "ntf_{d}", .{ctx.suffix});
    _ = try group_mod.createGroup(.{
        .group_id = gid,
        .group_name = "notify group",
        .creator_user_id = owner,
        .member_user_ids = &.{ member, third },
    });

    // Kick: distinct event payload (kicked:true) driving the 1508 tip.
    try std.testing.expect(try group_mod.kickMember(gid, third));
    try std.testing.expect(group_mod.getMember(gid, third) == null);
    try std.testing.expect(Capture.left != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.left.?, "\"kicked\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.left.?, third) != null);

    // Whole-group mute on/off events (1514/1515 tips).
    try std.testing.expect(try group_mod.muteGroup(gid));
    try std.testing.expect(Capture.muted != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.muted.?, "\"muted\":true") != null);
    try std.testing.expect(try group_mod.cancelMuteGroup(gid));
    try std.testing.expect(std.mem.indexOf(u8, Capture.muted.?, "\"muted\":false") != null);

    // Member info change (1516 tip).
    try std.testing.expect(try group_mod.setGroupMemberInfo(gid, member, "nick", null, null, null));
    try std.testing.expect(Capture.member_info != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.member_info.?, member) != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.member_info.?, gid) != null);

    // Friend remark (1206 self-tip on the owner).
    _ = try friend_mod.sendFriendRequest(owner, member, "hi");
    try friend_mod.respondFriendRequest(owner, member, true, "");
    try std.testing.expect(try friend_mod.setFriendRemark(owner, member, "buddy"));
    try std.testing.expect(Capture.remark != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.remark.?, owner) != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.remark.?, member) != null);

    _ = group_mod.dismissGroup(gid) catch {};
    _ = friend_mod.deleteFriend(owner, member) catch {};
}

test "incremental sync: version log reports friend insert and delete" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const friend_mod = @import("modules/friend/api.zig");
    const a = try ctx.register("inc_a");
    const b = try ctx.register("inc_b");
    const c = try ctx.register("inc_c");
    try ctx.makeFriends(a, b);
    const tok = try auth_mod.loginWithPassword(a, "test1234", 1);

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const header: zmodu.http.Testkit.HeaderPair = .{ "token", tok.token };

    var first = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/friend/get_incremental_friends", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"version\":0,\"versionID\":\"\"}}", .{a}),
        .headers = &.{header},
    });
    defer first.deinit(kit_arena.allocator());
    const first_parsed = try std.json.parseFromSlice(std.json.Value, ctx.arena_ptr.allocator(), first.body, .{});
    defer first_parsed.deinit();
    const first_data = first_parsed.value.object.get("data").?.object;
    try std.testing.expect(first_data.get("full").?.bool);
    const v1: u64 = @intCast(first_data.get("version").?.integer);
    const vid = first_data.get("versionID").?.string;

    try ctx.makeFriends(a, c);
    const body2 = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"version\":{d},\"versionID\":\"{s}\"}}", .{ a, v1, vid });
    var second = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/friend/get_incremental_friends", .{
        .body = body2,
        .headers = &.{header},
    });
    defer second.deinit(kit_arena.allocator());
    const second_parsed = try std.json.parseFromSlice(std.json.Value, ctx.arena_ptr.allocator(), second.body, .{});
    defer second_parsed.deinit();
    const second_data = second_parsed.value.object.get("data").?.object;
    try std.testing.expect(!second_data.get("full").?.bool);
    try std.testing.expect(std.mem.indexOf(u8, second.body, "\"friendUserID\":\"") != null);
    const v2: u64 = @intCast(second_data.get("version").?.integer);

    _ = try friend_mod.deleteFriend(a, b);
    const body3 = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"version\":{d},\"versionID\":\"{s}\"}}", .{ a, v2, vid });
    var third = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/friend/get_incremental_friends", .{
        .body = body3,
        .headers = &.{header},
    });
    defer third.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, third.body, "\"full\":false") != null);
    try std.testing.expect(std.mem.indexOf(u8, third.body, "\"delete\":[\"") != null);
}

test "incremental sync: group marker and version-log retention" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const group_mod = @import("modules/group/api.zig");
    const sync_delta = @import("modules/gateway/sync_delta.zig");
    const crontask_pers = @import("modules/crontask/persistence.zig");
    const db_mod = @import("modules/db_postgres/service.zig");
    const owner = try ctx.register("gmark_owner");
    const member = try ctx.register("gmark_member");
    const gid = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "gmark_{d}", .{ctx.suffix});
    _ = try group_mod.createGroup(.{
        .group_id = gid,
        .group_name = "marker",
        .creator_user_id = owner,
        .member_user_ids = &.{member},
    });

    const base = try sync_delta.get("group_member", gid, 0, "");
    try std.testing.expect(base.full);
    _ = try group_mod.setGroupInfo(gid, "marker renamed", null, null, null);
    const marked = try sync_delta.get("group_member", gid, base.version, base.version_id);
    try std.testing.expect(!marked.full);
    try std.testing.expect(marked.group_changed);
    try std.testing.expectEqual(@as(usize, 0), marked.changes.len);

    _ = try db_mod.getClient().execParams("UPDATE sync_changes SET changed_at = NOW() - INTERVAL '30 days' WHERE scope = 'group_member' AND owner_key = $1", &.{.{ .string = gid }});
    var cp = crontask_pers.CrontaskPersistence.init(db_mod.getClient());
    const removed = try cp.cleanupSyncChanges(7);
    try std.testing.expect(removed > 0);
    const expired = try sync_delta.get("group_member", gid, base.version, base.version_id);
    try std.testing.expect(expired.full);
}

// ============================================================
// A3: camelCase JSON contract (guards Phase 30/44-46 alignment).
// Real PG + Testkit dispatch with a real token; asserts the exact
// camelCase keys the Flutter/Expo SDK parses.
// ============================================================
test "camelCase contract: user/friend/black/message/conversation JSON" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const friend_mod = @import("modules/friend/api.zig");

    const a = try ctx.register("ct_a");
    const b = try ctx.register("ct_b");
    try ctx.makeFriends(a, b);

    const tok = try auth_mod.loginWithPassword(a, "test1234", 1);
    const token_header: zmodu.http.Testkit.HeaderPair = .{ "token", tok.token };

    // Testkit contexts use `server.allocator` for request-scoped allocations
    // (bindJson deepCopy etc.) with no per-request arena — wrap in an arena so
    // everything is reclaimed when the test ends (production uses per-conn arena).
    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    // /user/get_users_info — UserInfo camelCase keys
    var u = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/get_users_info", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userIDs\":[\"{s}\"]}}", .{a}),
        .headers = &.{token_header},
    });
    defer u.deinit(kit_arena.allocator());
    try std.testing.expectEqual(@as(u16, 200), u.status_code);
    try std.testing.expect(std.mem.indexOf(u8, u.body, "\"userID\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, u.body, "\"nickname\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, u.body, "\"faceURL\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, u.body, "\"appMangerLevel\"") != null);

    // /friend/get_friend_list — FriendInfo nested friendUser + isPinned + total
    var f = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/friend/get_friend_list", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\"}}", .{a}),
        .headers = &.{token_header},
    });
    defer f.deinit(kit_arena.allocator());
    try std.testing.expectEqual(@as(u16, 200), f.status_code);
    try std.testing.expect(std.mem.indexOf(u8, f.body, "\"friendUser\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, f.body, "\"isPinned\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, f.body, "\"total\"") != null);

    // Incremental sync exposes the upstream version/versionID envelope.
    var inc = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/friend/get_incremental_friends", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"version\":0,\"versionID\":\"\"}}", .{a}),
        .headers = &.{token_header},
    });
    defer inc.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, inc.body, "\"versionID\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, inc.body, "\"full\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, inc.body, "\"insert\"") != null);

    // /msg/send_msg — Go SendMsgResp contract (serverMsgID/clientMsgID/sendTime/modify)
    // NOTE: must run while A and B are still friends (before addBlack below).
    var m = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/send_msg", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"sendID\":\"{s}\",\"recvID\":\"{s}\",\"sessionType\":1,\"contentType\":101,\"content\":\"ct\"}}", .{ a, b }),
        .headers = &.{token_header},
    });
    defer m.deinit(kit_arena.allocator());
    try std.testing.expectEqual(@as(u16, 200), m.status_code);
    try std.testing.expect(std.mem.indexOf(u8, m.body, "\"serverMsgID\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, m.body, "\"clientMsgID\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, m.body, "\"sendTime\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, m.body, "\"modify\"") != null);

    // Blocking a friend removes the friendship (OpenIM "block = unfriend")
    _ = try friend_mod.addBlack(a, b);

    // /friend/get_black_list — blacks + blackUserInfo
    var bl = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/friend/get_black_list", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\"}}", .{a}),
        .headers = &.{token_header},
    });
    defer bl.deinit(kit_arena.allocator());
    try std.testing.expectEqual(@as(u16, 200), bl.status_code);
    try std.testing.expect(std.mem.indexOf(u8, bl.body, "\"blacks\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bl.body, "\"blackUserInfo\"") != null);

    // After blocking, the friend list no longer contains b
    var f2 = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/friend/get_friend_list", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\"}}", .{a}),
        .headers = &.{token_header},
    });
    defer f2.deinit(kit_arena.allocator());
    try std.testing.expectEqual(@as(u16, 200), f2.status_code);
    try std.testing.expect(std.mem.indexOf(u8, f2.body, "\"friendsInfo\":[]") != null);

    // /conversation/get_sorted_conversation_list — conversationElems + totals
    var c = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/conversation/get_sorted_conversation_list", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\"}}", .{a}),
        .headers = &.{token_header},
    });
    defer c.deinit(kit_arena.allocator());
    try std.testing.expectEqual(@as(u16, 200), c.status_code);
    try std.testing.expect(std.mem.indexOf(u8, c.body, "\"conversationElems\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, c.body, "\"conversationTotal\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, c.body, "\"unreadTotal\"") != null);
    // latest_msg is a Message DTO — Message camelCase keys (sendID/recvID/senderFaceUrl)
    try std.testing.expect(std.mem.indexOf(u8, c.body, "\"sendID\"") != null);
    // msgInfo mirrors Go MsgInfo — faceURL key (from senderFaceUrl), senderName, LatestMsgRecvTime
    try std.testing.expect(std.mem.indexOf(u8, c.body, "\"faceURL\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, c.body, "\"senderName\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, c.body, "\"LatestMsgRecvTime\"") != null);
}

// ============================================================
// P0-a: push offline-recipient decision logic (no PGMQ needed)
// Scenarios: online → no push; offline → push; offline+DND → no push.
// ============================================================
test "push: offline recipient decision (online/offline/DND)" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const user_mod = @import("modules/user/api.zig");
    const conversation_mod = @import("modules/conversation/api.zig");
    const push_svc = @import("modules/push/service.zig");
    const msg_model = @import("modules/message/model.zig");

    const a = try ctx.register("push_a");
    const b = try ctx.register("push_b");
    try ctx.makeFriends(a, b);

    const conv_id = try msg_model.getConversationID(a, b, "", .single, false);

    const mkPayload = struct {
        fn build(arena: std.mem.Allocator, sender: []const u8, receiver: []const u8, conv: []const u8) ![]const u8 {
            return std.fmt.allocPrint(arena, "{{\"sender_id\":\"{s}\",\"receiver_id\":\"{s}\",\"group_id\":\"\",\"conversation_id\":\"{s}\",\"session_type\":1}}", .{ sender, receiver, conv });
        }
    }.build;

    // B online → not an offline recipient
    user_mod.setOnline(b, true);
    var recips = try push_svc.getOfflineRecipients(try mkPayload(ctx.arena_ptr.allocator(), a, b, conv_id), ctx.arena_ptr.allocator());
    try std.testing.expectEqual(@as(usize, 0), recips.len);
    user_mod.setOnline(b, false);

    // B offline (default) → offline push recipient
    recips = try push_svc.getOfflineRecipients(try mkPayload(ctx.arena_ptr.allocator(), a, b, conv_id), ctx.arena_ptr.allocator());
    try std.testing.expectEqual(@as(usize, 1), recips.len);
    try std.testing.expectEqualStrings(b, recips[0]);

    // B offline + DND (recv_msg_opt != 0) → suppressed
    // (conversation must exist for the DND lookup — create B's side first)
    _ = try conversation_mod.createConversation(.{
        .owner_user_id = b,
        .conversation_id = conv_id,
        .conversation_type = .single,
        .user_id = a,
    });
    _ = try conversation_mod.updateConversation(b, conv_id, .{ .recv_msg_opt = 1 });
    recips = try push_svc.getOfflineRecipients(try mkPayload(ctx.arena_ptr.allocator(), a, b, conv_id), ctx.arena_ptr.allocator());
    try std.testing.expectEqual(@as(usize, 0), recips.len);

    // DND cleared → offline push again
    _ = try conversation_mod.updateConversation(b, conv_id, .{ .recv_msg_opt = 0 });
    recips = try push_svc.getOfflineRecipients(try mkPayload(ctx.arena_ptr.allocator(), a, b, conv_id), ctx.arena_ptr.allocator());
    try std.testing.expectEqual(@as(usize, 1), recips.len);

    // isOfflinePush=false must suppress the offline notification.
    const no_offline = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"sender_id\":\"{s}\",\"receiver_id\":\"{s}\",\"group_id\":\"\",\"conversation_id\":\"{s}\",\"session_type\":1,\"is_offline_push\":false}}", .{ a, b, conv_id });
    recips = try push_svc.getOfflineRecipients(no_offline, ctx.arena_ptr.allocator());
    try std.testing.expectEqual(@as(usize, 0), recips.len);
}

// ============================================================
// push: queueOfflinePush returns the accepted count. The success log in
// onMessageSent is gated on this result, so a failed PGMQ send must surface
// as an error (never as "queued N recipients").
// ============================================================
test "push: queueOfflinePush reports accepted count only on PGMQ success" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const db_mod = @import("modules/db_postgres/service.zig");
    const queue_mod = @import("modules/queue/api.zig");
    const push_service = @import("modules/push/service.zig");

    const probe = db_mod.getClient().queryParams("SELECT count(*) FROM pg_extension WHERE extname = 'pgmq'", &.{}) catch return;
    const pgmq_available = probe.row_count > 0 and std.mem.eql(u8, probe.rows[0][0], "1");

    var svc = push_service.PushService.init(allocator);
    defer svc.deinit();

    const recipients = [_][]const u8{"a2_queue_probe"};
    // Plain-text payload marker: it survives JSON string encoding verbatim, so
    // the drain loop below can identify exactly the item this test inserted.
    const marker = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "queue_probe_{d}", .{ctx.suffix});

    if (!pgmq_available) {
        // Without the extension the queue call fails; callers must take the
        // error branch and must not count the batch as queued.
        try std.testing.expectError(error.QueryFailed, svc.queueOfflinePush(&recipients, "t", "b", marker));
        return;
    }

    try queue_mod.createQueue("offline_push");
    const queued = try svc.queueOfflinePush(&recipients, "t", "b", marker);
    try std.testing.expectEqual(recipients.len, queued);

    // Drain only our own item. vt=0 keeps other queued items visible, and the
    // body allocation belongs to the queue module allocator (the test's global
    // allocator in IntegrationCtx).
    var found = false;
    for (0..50) |_| {
        const qmsg = (queue_mod.readFromQueue("offline_push", 0) catch break) orelse break;
        defer allocator.free(qmsg.body);
        if (std.mem.indexOf(u8, qmsg.body, marker) != null) {
            _ = try queue_mod.deleteFromQueue("offline_push", qmsg.msg_id);
            found = true;
            break;
        }
    }
    try std.testing.expect(found);
}

// ============================================================
// P0-a: queue PGMQ lifecycle — runs only when the pgmq extension
// is available; otherwise asserts the graceful degradation path.
// ============================================================
test "queue: PGMQ lifecycle or graceful degradation" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const db_mod = @import("modules/db_postgres/service.zig");
    const queue_mod = @import("modules/queue/api.zig");

    // Probe pgmq availability through the same pooled client. Result rows are
    // owned by the request arena (serviceAllocator) — no manual frees.
    const probe = db_mod.getClient().queryParams("SELECT count(*) FROM pg_extension WHERE extname = 'pgmq'", &.{}) catch return;
    const pgmq_available = probe.row_count > 0 and std.mem.eql(u8, probe.rows[0][0], "1");

    if (!pgmq_available) {
        // Degradation path: operations error out (not crash); the error is now
        // a JSON log line so the test step stays green.
        try std.testing.expectError(error.QueryFailed, queue_mod.send("zim_test_q", "{}"));
        return;
    }

    // Lifecycle: create → send → read → delete → purge
    try queue_mod.createQueue("zim_test_q");
    const msg_id = try queue_mod.send("zim_test_q", "{\"probe\":1}");
    const qmsg = (try queue_mod.read("zim_test_q", 30)).?;
    defer allocator.free(qmsg.body);
    try std.testing.expectEqual(msg_id, qmsg.msg_id);
    try std.testing.expect(std.mem.indexOf(u8, qmsg.body, "probe") != null);
    try std.testing.expect(try queue_mod.delete("zim_test_q", qmsg.msg_id));
    try std.testing.expectEqual(@as(usize, 0), try queue_mod.size("zim_test_q"));
    try queue_mod.purge("zim_test_q");
}

// ============================================================
// P0-b: crontask cleanup — removes old revoked messages and
// expired auth tokens (data constructed via direct SQL).
// ============================================================
test "crontask: cleanup removes revoked messages and expired tokens" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const db_mod = @import("modules/db_postgres/service.zig");
    const message_mod = @import("modules/message/api.zig");
    const auth_mod = @import("modules/auth/api.zig");

    const a = try ctx.register("ct_a");
    const b = try ctx.register("ct_b");
    try ctx.makeFriends(a, b);

    // Send a message, then age it + mark revoked so cleanup targets it.
    const msg = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .session_type = .single,
        .content_type = .text,
        .content = "to-be-cleaned",
    });
    _ = db_mod.getClient().execParams(
        "UPDATE messages SET is_revoke = TRUE, create_time = NOW() - INTERVAL '30 days' WHERE conversation_id = $1 AND seq = $2",
        &.{ .{ .string = msg.conversation_id }, .{ .bigint = msg.seq } },
    ) catch return;

    // Log in to mint a token, then expire it in the past.
    const tok = try auth_mod.loginWithPassword(b, "test1234", 1);
    _ = db_mod.getClient().execParams(
        "UPDATE auth_tokens SET expire_time = NOW() - INTERVAL '1 day' WHERE token = $1",
        &.{.{ .string = tok.token }},
    ) catch return;

    // Construct the service directly — module init spawns the background loop.
    const CrontaskService = @import("modules/crontask/service.zig").CrontaskService;
    var svc = CrontaskService.init(db_mod.getClient());

    const removed_msgs = try svc.cleanupRevokedMessages();
    try std.testing.expect(removed_msgs >= 1);

    const removed_tokens = try svc.cleanupOldAuthTokens();
    try std.testing.expect(removed_tokens >= 1);

    // The revoked message is gone from the conversation pull.
    const msgs = try message_mod.getMessages(msg.conversation_id, 0, 100);
    for (msgs) |m| {
        try std.testing.expect(!(m.seq == msg.seq and std.mem.eql(u8, m.content, "to-be-cleaned")));
    }
}

// ============================================================
// P1-a: group ownership transfer — atomic + validated
// ============================================================
test "group: ownership transfer is validated and atomic" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const group_mod = @import("modules/group/api.zig");

    const a = try ctx.register("tr_a");
    const b = try ctx.register("tr_b");
    const c = try ctx.register("tr_c");

    const grp = try group_mod.createGroup(.{
        .group_name = "Transfer Group",
        .creator_user_id = a,
        .member_user_ids = &.{ b, c },
    });

    // Non-owner cannot transfer (b is a member, not the owner)
    try std.testing.expectError(error.NotOwner, group_mod.transferOwner(grp.group_id, b, c));

    // New owner must be an existing member (a → "nobody" fails)
    try std.testing.expectError(error.NewOwnerNotMember, group_mod.transferOwner(grp.group_id, a, "nobody"));

    // Legit transfer: a (owner) → b
    try group_mod.transferOwner(grp.group_id, a, b);
    const new_owner = (try group_mod.getGroupMembers(grp.group_id));
    var b_is_owner = false;
    var a_is_member = false;
    for (new_owner) |m| {
        if (std.mem.eql(u8, m.user_id, b)) b_is_owner = m.role_level == @backingInt(group_mod.MemberRole.owner);
        if (std.mem.eql(u8, m.user_id, a)) a_is_member = m.role_level == @backingInt(group_mod.MemberRole.member);
    }
    try std.testing.expect(b_is_owner);
    try std.testing.expect(a_is_member);
}

// ============================================================
// P1-b: join-group verification modes (need_verification)
// 0 = direct join, 1 = pending request, 2 = rejected
// ============================================================
test "group: join verification modes (direct/request/reject)" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const group_mod = @import("modules/group/api.zig");

    const owner = try ctx.register("jv_owner");
    const guest = try ctx.register("jv_guest");

    // Mode 0: direct join, no pending request
    const g0 = try group_mod.createGroup(.{ .group_name = "Open Group", .creator_user_id = owner, .need_verification = 0 });
    try group_mod.joinGroup(guest, g0.group_id, "");
    try std.testing.expect(group_mod.isMember(g0.group_id, guest));

    // Mode 1: pending request, not a member yet
    const g1 = try group_mod.createGroup(.{ .group_name = "Apply Group", .creator_user_id = owner, .need_verification = 1 });
    try group_mod.joinGroup(guest, g1.group_id, "please");
    try std.testing.expect(!group_mod.isMember(g1.group_id, guest));
    const pending = try group_mod.getGroupUsersReqApplicationList(g1.group_id);
    var found_request = false;
    for (pending) |r| {
        if (std.mem.eql(u8, r.user_id, guest)) found_request = true;
    }
    try std.testing.expect(found_request);

    // Mode 2: all join requests rejected
    const g2 = try group_mod.createGroup(.{ .group_name = "Closed Group", .creator_user_id = owner, .need_verification = 2 });
    try std.testing.expectError(error.GroupJoinRejected, group_mod.joinGroup(guest, g2.group_id, ""));
    try std.testing.expect(!group_mod.isMember(g2.group_id, guest));
}

// ============================================================
// P1-c: look_member_info gates the member-list endpoint
// ============================================================
test "group: member list respects look_member_info" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const group_mod = @import("modules/group/api.zig");
    const auth_mod = @import("modules/auth/api.zig");

    const owner = try ctx.register("lm_owner");
    const member = try ctx.register("lm_member");
    const outsider = try ctx.register("lm_outsider");

    // look_member_info = 1: group members only
    const grp = try group_mod.createGroup(.{ .group_name = "Private Roster", .creator_user_id = owner, .member_user_ids = &.{member} });
    _ = try group_mod.updateGroup(grp.group_id, .{ .look_member_info = 1 });

    const member_tok = try auth_mod.loginWithPassword(member, "test1234", 1);
    const outsider_tok = try auth_mod.loginWithPassword(outsider, "test1234", 1);

    // Testkit contexts allocate request-scoped data on `server.allocator` —
    // wrap in an arena so bindJson deepCopy etc. are reclaimed at test end.
    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\"}}", .{grp.group_id});
    const mk = struct {
        fn header(tok: []const u8) zmodu.http.Testkit.HeaderPair {
            return .{ "token", tok };
        }
    }.header;

    // Non-member is rejected before visibility policy is evaluated.
    var denied = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/get_group_member_list", .{
        .body = body,
        .headers = &.{mk(outsider_tok.token)},
    });
    defer denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, denied.body, "\"errCode\":10005") != null);

    // Member → 200 with the roster
    var allowed = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/get_group_member_list", .{
        .body = body,
        .headers = &.{mk(member_tok.token)},
    });
    defer allowed.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, allowed.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, allowed.body, "\"members\"") != null);
}

// ============================================================
// P1-e: @所有人 (AtAllTag) marks the sender's group conversation
// ============================================================
test "message: @all marks sender conversation group_at_type" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const group_mod = @import("modules/group/api.zig");
    const message_mod = @import("modules/message/api.zig");
    const conversation_mod = @import("modules/conversation/api.zig");
    const msg_model = @import("modules/message/model.zig");

    const a = try ctx.register("at_a");
    const b = try ctx.register("at_b");
    const grp = try group_mod.createGroup(.{ .group_name = "AtAll Group", .creator_user_id = a, .member_user_ids = &.{b} });

    // Normal group message → no @all mark
    _ = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .group_id = grp.group_id,
        .session_type = .group,
        .content_type = .text,
        .content = "plain",
    });
    const conv_id = try msg_model.getConversationID("", "", grp.group_id, .group, false);
    const conv_plain = (try conversation_mod.getConversation(a, conv_id)).?;
    try std.testing.expectEqual(@as(i16, 0), conv_plain.group_at_type);

    // Message with AtAllTag → sender conversation marked group_at_type = 2
    _ = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .group_id = grp.group_id,
        .session_type = .group,
        .content_type = .text,
        .content = "everyone!",
        .at_user_id_list = "[\"AtAllTag\"]",
    });
    const conv_at = (try conversation_mod.getConversation(a, conv_id)).?;
    try std.testing.expectEqual(@as(i16, 2), conv_at.group_at_type);

    // @specific user → that member's conversation marked 3 (AtAllAtMe)
    const at_b_str = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "[\"AtAllTag\",\"{s}\"]", .{b});
    _ = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .group_id = grp.group_id,
        .session_type = .group,
        .content_type = .text,
        .content = "hey b!",
        .at_user_id_list = at_b_str,
    });
    const conv_b_at = (try conversation_mod.getConversation(b, conv_id)).?;
    try std.testing.expectEqual(@as(i16, 3), conv_b_at.group_at_type);

    // Plain group message still syncs every member's conversation (latest_msg)
    _ = try message_mod.sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .group_id = grp.group_id,
        .session_type = .group,
        .content_type = .text,
        .content = "sync check",
    });
    const conv_b_plain = (try conversation_mod.getConversation(b, conv_id)).?;
    try std.testing.expect(std.mem.indexOf(u8, conv_b_plain.latest_msg, "sync check") != null);
}

// ============================================================
// Non-arena path: service results are allocated on the global
// allocator (no request arena) and must be manually free-able.
// Verifies the UAF + freeResult fixes outside the test arena.
// ============================================================
test "non-arena service query results are free-able" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const user_mod = @import("modules/user/api.zig");
    const uid = try ctx.register("na_a");

    // Simulate a non-request context (crontask/worker): results land on the
    // global allocator (std.testing.allocator) and must be freed manually.
    core.setRequestAllocator(null);
    defer core.setRequestAllocator(ctx.arena_ptr.allocator());

    const user = (try user_mod.getUser(uid)).?;
    defer {
        allocator.free(user.user_id);
        allocator.free(user.nickname);
        allocator.free(user.face_url);
        allocator.free(user.area_code);
        allocator.free(user.telephone);
        allocator.free(user.ex);
        allocator.free(user.password_hash);
    }
    try std.testing.expectEqualStrings(uid, user.user_id);
    try std.testing.expectEqualStrings("A2 na_a", user.nickname);
}

// ============================================================
// JSON log file output + size-based rotation
// ============================================================
extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn read(fd: c_int, buf: [*]u8, count: usize) isize;
test "log: JSON file output and rotation" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();

    const path = "zim_test_log.jsonl";
    const fs = std.Io.Dir.cwd();
    fs.deleteFile(std.testing.io, path) catch {};
    defer fs.deleteFile(std.testing.io, path) catch {};

    // Tiny rotation threshold so a couple of lines trigger rotation.
    try core.initLogFile(path, 32);
    core.logJson(.{ .event = "t1", .n = 1 });
    core.logJson(.{ .event = "t2", .n = 2 });
    core.logJson(.{ .event = "t3", .n = 3 });

    // std.testing.io cannot open real files — read via libc.
    var buf: [4096]u8 = undefined;
    const fd = open(path, @as(c_int, 0), @as(c_uint, 0)); // O_RDONLY
    if (fd < 0) return error.OpenFailed;
    defer _ = close(fd);
    const n = read(fd, &buf, buf.len);
    const content = buf[0..@intCast(n)];
    try std.testing.expect(std.mem.indexOf(u8, content, "t3") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, "t1") == null);
}

// ============================================================
// Config hot-reload: reload() re-reads config.yaml safely
// (string allocations swapped without leaks/crashes)
// ============================================================
test "config: reload is safe" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const config_mod = @import("modules/config/api.zig");
    const auth_mod = @import("modules/auth/api.zig");
    const third_mod = @import("modules/third/api.zig");
    const db_mod = @import("modules/db_postgres/service.zig");
    const auth = auth_mod.getAuth();
    const secret_before = auth.secret;
    const cfg_before = config_mod.getConfig();
    const third_cfg = third_mod.ObjectStorageConfig{
        .endpoint = cfg_before.object_storage.endpoint,
        .access_key = cfg_before.object_storage.access_key,
        .secret_key = cfg_before.object_storage.secret_key,
        .bucket = cfg_before.object_storage.bucket,
        .region = cfg_before.object_storage.region,
        .use_ssl = cfg_before.object_storage.use_ssl,
        .force_path_style = cfg_before.object_storage.force_path_style,
        .public_endpoint = cfg_before.object_storage.public_endpoint,
    };
    try third_mod.initStorage(third_cfg, db_mod.getClient(), allocator);
    const endpoint_before = third_mod.getConfig().endpoint;
    // Reload reads the same file — must not crash or leak.
    config_mod.reload();
    const cfg = config_mod.getConfig();
    try std.testing.expect(cfg.database.name.len > 0);
    try std.testing.expect(cfg.webhook.allowed_types.len == 0);
    // AuthService and ThirdService own their strings; reload must not leave
    // either service pointing at freed config allocations.
    try std.testing.expectEqualStrings(cfg.jwt.secret, secret_before);
    try std.testing.expect(auth.secret.ptr != cfg.jwt.secret.ptr);
    try std.testing.expectEqualStrings(cfg.object_storage.endpoint, endpoint_before);
    try std.testing.expect(endpoint_before.ptr != cfg.object_storage.endpoint.ptr);
}

// ============================================================
// Object storage presign: path-style RustFS, virtual-host S3,
// and public_endpoint override (URL and signed Host must agree)
// ============================================================
const presign_mod = @import("modules/third/storage/presign.zig");
const storage_model = @import("modules/third/model.zig");

fn expectUrlAuthority(url: []const u8, scheme: []const u8, expected_host: []const u8) !void {
    try std.testing.expect(std.mem.startsWith(u8, url, scheme));
    const after_scheme = url[scheme.len..];
    const slash = std.mem.indexOf(u8, after_scheme, "/") orelse return error.NoPath;
    try std.testing.expectEqualStrings(expected_host, after_scheme[0..slash]);
}

test "object storage: path-style presign for RustFS (http, custom port)" {
    const allocator = std.testing.allocator;
    const cfg = storage_model.ObjectStorageConfig{
        .endpoint = "rustfs.internal:9000",
        .access_key = "rustfs-ak",
        .secret_key = "rustfs-sk",
        .bucket = "zim-files",
        .region = "us-east-1",
        .use_ssl = false,
        .force_path_style = true,
        .public_endpoint = "",
    };
    var signed = try presign_mod.presignAt(allocator, cfg, "PUT", "uploads/chat/photo.jpg", 3600, 1767225600);
    defer signed.deinit(allocator);

    try std.testing.expectEqualStrings("rustfs.internal:9000", signed.host);
    try std.testing.expectEqualStrings("/zim-files/uploads/chat/photo.jpg", signed.canonical_uri);
    try std.testing.expect(std.mem.startsWith(u8, signed.url, "http://rustfs.internal:9000/zim-files/uploads/chat/photo.jpg?"));
    try expectUrlAuthority(signed.url, "http://", signed.host);

    // The canonical request (what SigV4 actually hashes) must use the same
    // path and Host header as the emitted URL.
    try std.testing.expect(std.mem.startsWith(u8, signed.canonical_request, "PUT\n/zim-files/uploads/chat/photo.jpg\n"));
    try std.testing.expect(std.mem.indexOf(u8, signed.canonical_request, "host:rustfs.internal:9000\n\nhost\nUNSIGNED-PAYLOAD") != null);

    try std.testing.expect(std.mem.indexOf(u8, signed.url, "X-Amz-Credential=rustfs-ak%2F20260101%2Fus-east-1%2Fs3%2Faws4_request") != null);
    try std.testing.expect(std.mem.indexOf(u8, signed.url, "X-Amz-Date=20260101T000000Z") != null);
    try std.testing.expect(std.mem.indexOf(u8, signed.url, "X-Amz-Expires=3600") != null);
    try std.testing.expect(std.mem.indexOf(u8, signed.url, "X-Amz-SignedHeaders=host") != null);

    const marker = "X-Amz-Signature=";
    const sig = signed.url[std.mem.indexOf(u8, signed.url, marker).? + marker.len ..];
    try std.testing.expectEqual(@as(usize, 64), sig.len);
    for (sig) |ch| try std.testing.expect(std.ascii.isHex(ch));

    // RustFS/custom endpoints default to path-style with no public override.
    const defaults = @import("modules/config/service.zig").ConfigService.defaultConfig();
    try std.testing.expect(defaults.object_storage.force_path_style);
    try std.testing.expectEqualStrings("", defaults.object_storage.public_endpoint);
}

test "object storage: virtual-host presign for AWS S3 (https, region)" {
    const allocator = std.testing.allocator;
    const cfg = storage_model.ObjectStorageConfig{
        .endpoint = "s3.us-west-2.amazonaws.com",
        .access_key = "AKIAEXAMPLE",
        .secret_key = "secret",
        .bucket = "my-bucket",
        .region = "us-west-2",
        .use_ssl = true,
        .force_path_style = false,
        .public_endpoint = "",
    };
    var signed = try presign_mod.presignAt(allocator, cfg, "PUT", "uploads/chat/photo.jpg", 900, 1767225600);
    defer signed.deinit(allocator);

    try std.testing.expectEqualStrings("my-bucket.s3.us-west-2.amazonaws.com", signed.host);
    try std.testing.expectEqualStrings("/uploads/chat/photo.jpg", signed.canonical_uri);
    try std.testing.expect(std.mem.startsWith(u8, signed.url, "https://my-bucket.s3.us-west-2.amazonaws.com/uploads/chat/photo.jpg?"));
    try expectUrlAuthority(signed.url, "https://", signed.host);

    // Bucket lives in the Host header, never in the path.
    try std.testing.expect(std.mem.indexOf(u8, signed.url, "/my-bucket/") == null);
    try std.testing.expect(std.mem.startsWith(u8, signed.canonical_request, "PUT\n/uploads/chat/photo.jpg\n"));
    try std.testing.expect(std.mem.indexOf(u8, signed.canonical_request, "host:my-bucket.s3.us-west-2.amazonaws.com\n\nhost\nUNSIGNED-PAYLOAD") != null);
    try std.testing.expect(std.mem.indexOf(u8, signed.url, "%2Fus-west-2%2Fs3%2Faws4_request") != null);
    try std.testing.expect(std.mem.indexOf(u8, signed.url, "X-Amz-Expires=900") != null);
}

test "object storage: public_endpoint overrides host for URL and signature" {
    const allocator = std.testing.allocator;
    const cfg = storage_model.ObjectStorageConfig{
        .endpoint = "rustfs.internal:9000",
        .access_key = "rustfs-ak",
        .secret_key = "rustfs-sk",
        .bucket = "zim-files",
        .region = "us-east-1",
        .use_ssl = true,
        .force_path_style = true,
        .public_endpoint = "files.example.com:8443",
    };
    var signed = try presign_mod.presignAt(allocator, cfg, "PUT", "uploads/chat/photo.jpg", 3600, 1767225600);
    defer signed.deinit(allocator);

    try std.testing.expectEqualStrings("files.example.com:8443", signed.host);
    try std.testing.expectEqualStrings("/zim-files/uploads/chat/photo.jpg", signed.canonical_uri);
    try std.testing.expect(std.mem.startsWith(u8, signed.url, "https://files.example.com:8443/zim-files/uploads/chat/photo.jpg?"));
    try expectUrlAuthority(signed.url, "https://", signed.host);
    try std.testing.expect(std.mem.indexOf(u8, signed.canonical_request, "host:files.example.com:8443\n\nhost\nUNSIGNED-PAYLOAD") != null);
    // The internal endpoint must not leak into the client-visible URL/signature.
    try std.testing.expect(std.mem.indexOf(u8, signed.url, "rustfs.internal") == null);
    try std.testing.expect(std.mem.indexOf(u8, signed.canonical_request, "rustfs.internal") == null);

    // Virtual-host addressing also applies the public host as the bucket suffix.
    var virtual_cfg = cfg;
    virtual_cfg.force_path_style = false;
    var virtual = try presign_mod.presignAt(allocator, virtual_cfg, "PUT", "uploads/chat/photo.jpg", 3600, 1767225600);
    defer virtual.deinit(allocator);
    try std.testing.expectEqualStrings("zim-files.files.example.com:8443", virtual.host);
    try std.testing.expect(std.mem.startsWith(u8, virtual.url, "https://zim-files.files.example.com:8443/uploads/chat/photo.jpg?"));
    try std.testing.expect(std.mem.indexOf(u8, virtual.canonical_request, "host:zim-files.files.example.com:8443\n\nhost\nUNSIGNED-PAYLOAD") != null);
}

test "object storage: multipart part presign carries sorted uploadId/partNumber" {
    const allocator = std.testing.allocator;
    const cfg = storage_model.ObjectStorageConfig{
        .endpoint = "rustfs.internal:9000",
        .access_key = "rustfs-ak",
        .secret_key = "rustfs-sk",
        .bucket = "zim-files",
        .region = "us-east-1",
        .use_ssl = false,
        .force_path_style = true,
        .public_endpoint = "",
    };
    var signed = try presign_mod.presignPartAt(allocator, cfg, "uploads/chat/video.mp4", "upload-abc-123", 3, 3600, 1767225600);
    defer signed.deinit(allocator);

    // Canonical query must be SigV4-sorted: X-Amz-* first, then
    // partNumber, then uploadId — in both the hashed request and the URL.
    const signed_headers_at = std.mem.indexOf(u8, signed.canonical_request, "X-Amz-SignedHeaders=host").?;
    const part_at = std.mem.indexOf(u8, signed.canonical_request, "partNumber=3").?;
    const upload_at = std.mem.indexOf(u8, signed.canonical_request, "uploadId=upload-abc-123").?;
    try std.testing.expect(signed_headers_at < part_at and part_at < upload_at);
    try std.testing.expect(std.mem.indexOf(u8, signed.url, "&partNumber=3&uploadId=upload-abc-123&X-Amz-Signature=") != null);
    try std.testing.expect(std.mem.startsWith(u8, signed.canonical_request, "PUT\n/zim-files/uploads/chat/video.mp4\n"));
}

test "object storage: server request signing is deterministic (initiate shape)" {
    const allocator = std.testing.allocator;
    const cfg = storage_model.ObjectStorageConfig{
        .endpoint = "rustfs.internal:9000",
        .access_key = "rustfs-ak",
        .secret_key = "rustfs-sk",
        .bucket = "zim-files",
        .region = "us-east-1",
        .use_ssl = false,
        .force_path_style = true,
        .public_endpoint = "files.example.com:8443",
    };
    // Server-side calls always target the INTERNAL endpoint, never the
    // public override.
    var signed = try presign_mod.signServerRequestAt(allocator, cfg, "POST", "uploads/chat/video.mp4", &.{.{ .name = "uploads", .value = "" }}, "", 1767225600);
    defer signed.deinit(allocator);

    try std.testing.expectEqualStrings("http://rustfs.internal:9000/zim-files/uploads/chat/video.mp4?uploads=", signed.url);
    try std.testing.expectEqualStrings("20260101T000000Z", signed.amz_date);
    // SHA-256 of the empty payload is a well-known constant.
    try std.testing.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", signed.content_sha256);
    try std.testing.expect(std.mem.startsWith(u8, signed.authorization, "AWS4-HMAC-SHA256 Credential=rustfs-ak/20260101/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature="));
    const sig = signed.authorization[std.mem.lastIndexOfScalar(u8, signed.authorization, '=').? + 1 ..];
    try std.testing.expectEqual(@as(usize, 64), sig.len);

    // Query params are canonicalized sorted regardless of input order.
    var complete = try presign_mod.signServerRequestAt(allocator, cfg, "POST", "uploads/chat/video.mp4", &.{
        .{ .name = "uploadId", .value = "u-1" },
        .{ .name = "partNumber", .value = "2" },
    }, "<CompleteMultipartUpload/>", 1767225600);
    defer complete.deinit(allocator);
    try std.testing.expect(std.mem.indexOf(u8, complete.url, "?partNumber=2&uploadId=u-1") != null);
}

test "object storage: calcPartSize floors at 5MiB and caps at 10000 parts" {
    const third_mod = @import("modules/third/api.zig");
    const mib: i64 = 1024 * 1024;
    try std.testing.expectEqual(@as(i64, 5 * mib), third_mod.calcPartSize(0));
    try std.testing.expectEqual(@as(i64, 5 * mib), third_mod.calcPartSize(3 * mib));
    try std.testing.expectEqual(@as(i64, 5 * mib), third_mod.calcPartSize(5 * mib));
    // 60 GiB at the floor would need 12288 parts > cap -> grow the part.
    try std.testing.expectEqual(@as(i64, 6442451), third_mod.calcPartSize(60 * 1024 * 1024 * 1024));
}

// ============================================================
// Cross-domain handler contract: statistics/office/rtc/
// organization/third endpoints respond with the OpenIM envelope
// ============================================================
test "handler contract: statistics/office/rtc/organization/third" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const a = try ctx.register("xc_a");
    const tok = try auth_mod.loginWithPassword(a, "test1234", 1);

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const mk = struct {
        fn hdr(t: []const u8) zmodu.http.Testkit.HeaderPair {
            return .{ "token", t };
        }
    }.hdr;

    // /statistics/user/register — register counts
    var st = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/statistics/user/register", .{
        .body = "{}",
        .headers = &.{mk(tok.token)},
    });
    defer st.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, st.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, st.body, "\"total\"") != null);

    // /office/work_moment/add — publish a work moment
    const wm_body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"content\":\"hello moment\"}}", .{a});
    var wm = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/office/work_moment/add", .{
        .body = wm_body,
        .headers = &.{mk(tok.token)},
    });
    defer wm.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, wm.body, "\"errCode\":0") != null);

    // /rtc-meeting/create — persisted meeting room (Phase 84)
    const rtc_body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"hostUserID\":\"{s}\",\"meetingName\":\"x chat\"}}", .{a});
    var rtc = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/create", .{
        .body = rtc_body,
        .headers = &.{mk(tok.token)},
    });
    defer rtc.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, rtc.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, rtc.body, "\"roomID\"") != null);
    // extract roomID for the info/list contract checks (Phase 85 camelCase)
    {
        const parsed = std.json.parseFromSlice(std.json.Value, kit_arena.allocator(), rtc.body, .{}) catch unreachable;
        const room = parsed.value.object.get("data").?.object.get("roomID").?.string;
        var info = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/info", .{
            .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"roomID\":\"{s}\"}}", .{room}),
            .headers = &.{mk(tok.token)},
        });
        defer info.deinit(kit_arena.allocator());
        // Go rtc.proto MeetingInfo camelCase contract: roomID/meetingName/
        // hostUserID/createTime (+ recordID for the zim recording extension)
        try std.testing.expect(std.mem.indexOf(u8, info.body, "\"roomID\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, info.body, "\"meetingName\":\"x chat\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, info.body, "\"hostUserID\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, info.body, "\"createTime\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, info.body, "\"recordID\"") != null);
        // snake_case leakage must be gone
        try std.testing.expect(std.mem.indexOf(u8, info.body, "host_user_id") == null);
        try std.testing.expect(std.mem.indexOf(u8, info.body, "meeting_name") == null);

        var list = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/list", .{
            .body = "{}",
            .headers = &.{mk(tok.token)},
        });
        defer list.deinit(kit_arena.allocator());
        try std.testing.expect(std.mem.indexOf(u8, list.body, "\"meetings\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, list.body, "\"roomID\":\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, list.body, "room_id") == null);

        var close_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/close", .{
            .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room, a }),
            .headers = &.{mk(tok.token)},
        });
        defer close_resp.deinit(kit_arena.allocator());
        try std.testing.expect(std.mem.indexOf(u8, close_resp.body, "\"errCode\":0") != null);
    }

    // /organization/info — org tree
    var org = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/info", .{
        .body = "{}",
        .headers = &.{mk(tok.token)},
    });
    defer org.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, org.body, "\"errCode\":0") != null);

    // /third/fcm_update_token — FCM token persistence (needs storage+db init)
    const cfg = @import("modules/config/api.zig").getConfig();
    const db_client = @import("modules/db_postgres/service.zig").getClient();
    const third_cfg = @import("modules/third/model.zig").ObjectStorageConfig{
        .endpoint = cfg.object_storage.endpoint,
        .access_key = cfg.object_storage.access_key,
        .secret_key = cfg.object_storage.secret_key,
        .bucket = cfg.object_storage.bucket,
        .region = cfg.object_storage.region,
        .use_ssl = cfg.object_storage.use_ssl,
        .force_path_style = cfg.object_storage.force_path_style,
        .public_endpoint = cfg.object_storage.public_endpoint,
    };
    try @import("modules/third/api.zig").initStorage(third_cfg, db_client, allocator);
    const fcm_body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"fcmToken\":\"fcm-xc-1\",\"platformID\":2}}", .{a});
    var fcm = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/third/fcm_update_token", .{
        .body = fcm_body,
        .headers = &.{mk(tok.token)},
    });
    defer fcm.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, fcm.body, "\"errCode\":0") != null);
}

// ============================================================
// WS handshake rate limit: per-IP window of 30/second
// ============================================================
test "ws: handshake rate limit per IP" {
    const ws_root = @import("modules/websocket/root.zig");
    defer ws_root.deinit(); // release rate-limit window state
    var allowed: u32 = 0;
    var i: u32 = 0;
    while (i < 30) : (i += 1) {
        if (ws_root.allowHandshake("1.2.3.4")) allowed += 1;
    }
    try std.testing.expectEqual(@as(u32, 30), allowed);
    // 31st in the same second is rejected
    try std.testing.expect(!ws_root.allowHandshake("1.2.3.4"));
    // Different IP unaffected
    try std.testing.expect(ws_root.allowHandshake("5.6.7.8"));
}

// ============================================================
// Handler contract: user/group/conversation domain endpoints
// ============================================================
test "handler contract: user/group/conversation" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const group_mod = @import("modules/group/api.zig");
    const a = try ctx.register("uc_a");
    const b = try ctx.register("uc_b");
    const tok = try auth_mod.loginWithPassword(a, "test1234", 1);
    const mk = struct {
        fn hdr(t: []const u8) zmodu.http.Testkit.HeaderPair {
            return .{ "token", t };
        }
    }.hdr;

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    // /user/update_user_info — profile update
    var up = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/update_user_info", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"nickname\":\"UC Renamed\"}}", .{a}),
        .headers = &.{mk(tok.token)},
    });
    defer up.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, up.body, "\"errCode\":0") != null);

    // /group/get_groups — group list with total
    const gid = try group_mod.createGroup(.{ .group_name = "UC Group", .creator_user_id = a, .member_user_ids = &.{b} });
    // Group result strings may land on the global allocator (service results
    // outside a request arena) — free via getAllocator (no-op under arena).
    defer {
        core.getAllocator().free(gid.group_id);
        core.getAllocator().free(gid.group_name);
        core.getAllocator().free(gid.creator_user_id);
    }
    var gg = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/get_groups", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"groupIDs\":[\"{s}\"]}}", .{ a, gid.group_id }),
        .headers = &.{mk(tok.token)},
    });
    defer gg.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, gg.body, "\"errCode\":0") != null);

    // Group conversation is created on first group message — send one first.
    _ = try @import("modules/message/api.zig").sendMessage(.{
        .send_id = a,
        .recv_id = b,
        .group_id = gid.group_id,
        .session_type = .group,
        .content_type = .text,
        .content = "create conv",
    });

    // /conversation/get_conversation — single conversation lookup
    var gc = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/conversation/get_conversation", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"ownerUserID\":\"{s}\",\"conversationID\":\"sg_{s}\"}}", .{ a, gid.group_id }),
        .headers = &.{mk(tok.token)},
    });
    defer gc.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, gc.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, gc.body, "\"conversationID\"") != null);
}

// ============================================================
// Group message receipt detail: read members page + counters
// (`/msg/get_group_message_read_members`), membership enforcement,
// and the small 2155 push payload contract.
// ============================================================
test "group read: members page, counts, pagination, membership" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const group_mod = @import("modules/group/api.zig");
    const message_mod = @import("modules/message/api.zig");

    const a = try ctx.register("gr_a");
    const b = try ctx.register("gr_b");
    const c = try ctx.register("gr_c");
    const outsider = try ctx.register("gr_o");
    const tok_a = try auth_mod.loginWithPassword(a, "test1234", 1);
    const tok_b = try auth_mod.loginWithPassword(b, "test1234", 1);
    const tok_c = try auth_mod.loginWithPassword(c, "test1234", 1);
    const tok_o = try auth_mod.loginWithPassword(outsider, "test1234", 1);

    const gid = try group_mod.createGroup(.{
        .group_name = "GR Group",
        .creator_user_id = a,
        .member_user_ids = &.{ b, c },
    });
    defer {
        core.getAllocator().free(gid.group_id);
        core.getAllocator().free(gid.group_name);
        core.getAllocator().free(gid.creator_user_id);
    }

    // Deterministic client ID so the receipt rows can be looked up by message.
    const cid = try ctx.uid("grmsg");
    const sent = try message_mod.sendMessage(.{
        .send_id = a,
        .group_id = gid.group_id,
        .client_msg_id = cid,
        .session_type = .group,
        .content_type = .text,
        .content = "read receipt target",
    });
    const conv = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "sg_{s}", .{gid.group_id});

    const mk = struct {
        fn hdr(t: []const u8) zmodu.http.Testkit.HeaderPair {
            return .{ "token", t };
        }
    }.hdr;

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    // 1) Mark read with the zim SDK shape ({groupID, msgIDs}).
    var mark_b = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/mark_group_message_read", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\",\"msgIDs\":[\"{s}\"]}}", .{ gid.group_id, cid }),
        .headers = &.{mk(tok_b.token)},
    });
    defer mark_b.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, mark_b.body, "\"errCode\":0") != null);

    // 1b) `/msg/pull_msg_by_seq` also accepts the OpenIM begin/end/num/order
    // shape used by the client recall fetch-on-miss path — and an empty result
    // must serialize [] instead of indexing messages[0].
    var pull_one = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/pull_msg_by_seq", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"userID\":\"{s}\",\"conversationID\":\"{s}\",\"begin\":{d},\"end\":{d},\"num\":1,\"order\":1}}", .{ a, conv, sent.seq, sent.seq }),
        .headers = &.{mk(tok_a.token)},
    });
    defer pull_one.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, pull_one.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, pull_one.body, cid) != null);

    var pull_none = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/pull_msg_by_seq", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"conversationID\":\"{s}\",\"begin\":999999999,\"end\":999999999,\"num\":1,\"order\":1}}", .{conv}),
        .headers = &.{mk(tok_a.token)},
    });
    defer pull_none.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, pull_none.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, pull_none.body, "\"messages\":[]") != null);

    // Outsiders cannot mark read or inspect the reader list.
    var mark_o = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/mark_group_message_read", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\",\"msgIDs\":[\"{s}\"]}}", .{ gid.group_id, cid }),
        .headers = &.{mk(tok_o.token)},
    });
    defer mark_o.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, mark_o.body, "\"errCode\":10005") != null);

    // 2) First page: one reader, two members still unread.
    var page1 = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/get_group_message_read_members", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\",\"clientMsgID\":\"{s}\"}}", .{ gid.group_id, cid }),
        .headers = &.{mk(tok_a.token)},
    });
    defer page1.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, page1.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, page1.body, "\"total\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, page1.body, "\"hasReadCount\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, page1.body, "\"unreadCount\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, page1.body, b) != null);
    try std.testing.expect(std.mem.indexOf(u8, page1.body, "\"nickname\":\"A2 gr_b\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, page1.body, "\"faceURL\":\"\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, page1.body, "\"readTime\":") != null);
    // Push payloads stay small: the detail page is the only place readers
    // (and their profiles) are exposed.
    try std.testing.expect(std.mem.indexOf(u8, page1.body, "readMembers") != null);

    var mark_c = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/mark_group_message_read", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"conversationID\":\"{s}\",\"clientMsgID\":\"{s}\"}}", .{ conv, cid }),
        .headers = &.{mk(tok_c.token)},
    });
    defer mark_c.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, mark_c.body, "\"errCode\":0") != null);

    // 3) Pagination: total reflects every reader, one row per page.
    var p1s1 = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/get_group_message_read_members", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\",\"clientMsgID\":\"{s}\",\"page\":1,\"size\":1}}", .{ gid.group_id, cid }),
        .headers = &.{mk(tok_a.token)},
    });
    defer p1s1.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, p1s1.body, "\"total\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, p1s1.body, "\"hasReadCount\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, p1s1.body, "\"unreadCount\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, p1s1.body, b) != null);
    try std.testing.expect(std.mem.indexOf(u8, p1s1.body, c) == null);

    var p2s1 = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/get_group_message_read_members", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\",\"clientMsgID\":\"{s}\",\"page\":2,\"size\":1}}", .{ gid.group_id, cid }),
        .headers = &.{mk(tok_a.token)},
    });
    defer p2s1.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, p2s1.body, "\"total\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, p2s1.body, c) != null);
    try std.testing.expect(std.mem.indexOf(u8, p2s1.body, b) == null);

    // 4) Counters endpoint stays consistent with the page.
    var counts = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/get_group_message_read_num", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"conversationID\":\"{s}\",\"clientMsgID\":\"{s}\"}}", .{ conv, cid }),
        .headers = &.{mk(tok_a.token)},
    });
    defer counts.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, counts.body, "\"readNum\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, counts.body, "\"unreadNum\":1") != null);

    // 5) Membership rejection for the detail page.
    var page_o = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/get_group_message_read_members", .{
        .body = try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "{{\"groupID\":\"{s}\",\"clientMsgID\":\"{s}\"}}", .{ gid.group_id, cid }),
        .headers = &.{mk(tok_o.token)},
    });
    defer page_o.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, page_o.body, "\"errCode\":10005") != null);

    // 6) The 2155 receipt notification stays tiny: groupID + msgIDList only.
    const notifications = try message_mod.getMessages(
        try std.fmt.allocPrint(ctx.arena_ptr.allocator(), "n_{s}", .{gid.group_id}),
        0,
        10,
    );
    try std.testing.expect(notifications.len > 0);
    var receipt_tips: usize = 0;
    for (notifications) |n| {
        if (n.content_type != .group_has_read_receipt) continue;
        receipt_tips += 1;
        try std.testing.expect(std.mem.indexOf(u8, n.content, "\"groupID\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, n.content, cid) != null);
        try std.testing.expect(std.mem.indexOf(u8, n.content, "readMembers") == null);
        try std.testing.expect(std.mem.indexOf(u8, n.content, "nickname") == null);
    }
    try std.testing.expectEqual(@as(usize, 2), receipt_tips);
}

test "notifications tail: seq-marked group read emits 2155; updateFriend emits friend_info_updated" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const group_mod = @import("modules/group/api.zig");
    const friend_mod = @import("modules/friend/api.zig");
    const message_mod = @import("modules/message/api.zig");
    const arena = ctx.arena_ptr.allocator();

    const Capture = struct {
        var alloc: std.mem.Allocator = undefined;
        var enabled: bool = false;
        var last: ?[]u8 = null;
        fn onFriendInfo(ev: core.Event) void {
            if (!enabled) return;
            if (last) |old| alloc.free(old);
            last = alloc.dupe(u8, ev.payload) catch null;
        }
        fn reset() void {
            enabled = false;
            if (last) |p| alloc.free(p);
            last = null;
        }
    };
    Capture.alloc = allocator;
    try core.getEventBus().subscribe(.friend_info_updated, Capture.onFriendInfo, "test-notify-tail");
    Capture.enabled = true;
    defer Capture.reset();

    const a = try ctx.register("tail_a");
    const b = try ctx.register("tail_b");
    const tok_b = try auth_mod.loginWithPassword(b, "test1234", 1);
    const mk = struct {
        fn hdr(t: []const u8) zmodu.http.Testkit.HeaderPair {
            return .{ "token", t };
        }
    }.hdr;

    const gid = try group_mod.createGroup(.{
        .group_name = "Tail Group",
        .creator_user_id = a,
        .member_user_ids = &.{b},
    });
    defer {
        core.getAllocator().free(gid.group_id);
        core.getAllocator().free(gid.group_name);
        core.getAllocator().free(gid.creator_user_id);
    }
    const cid = try ctx.uid("tailmsg");
    const sent = try message_mod.sendMessage(.{
        .send_id = a,
        .group_id = gid.group_id,
        .client_msg_id = cid,
        .session_type = .group,
        .content_type = .text,
        .content = "tail receipt target",
    });
    const conv = try std.fmt.allocPrint(arena, "sg_{s}", .{gid.group_id});
    const nconv = try std.fmt.allocPrint(arena, "n_{s}", .{gid.group_id});

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const countTips = struct {
        fn count(msgs: []message_mod.Message) usize {
            var n: usize = 0;
            for (msgs) |m| {
                if (m.content_type == .group_has_read_receipt) n += 1;
            }
            return n;
        }
    }.count;

    // Seq-based marking (the generic SDK entry point) must feed 2155.
    var mark1 = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/mark_msgs_as_read", .{
        .body = try std.fmt.allocPrint(arena, "{{\"conversationID\":\"{s}\",\"seqs\":[{d}]}}", .{ conv, sent.seq }),
        .headers = &.{mk(tok_b.token)},
    });
    defer mark1.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, mark1.body, "\"errCode\":0") != null);

    const tips1 = try message_mod.getMessages(nconv, 0, 10);
    try std.testing.expectEqual(@as(usize, 1), countTips(tips1));
    for (tips1) |m| {
        if (m.content_type != .group_has_read_receipt) continue;
        try std.testing.expect(std.mem.indexOf(u8, m.content, "\"msgIDList\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, m.content, cid) != null);
    }

    // Repeat marking must not spawn duplicate 2155 tips.
    var mark2 = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/msg/mark_msgs_as_read", .{
        .body = try std.fmt.allocPrint(arena, "{{\"conversationID\":\"{s}\",\"seqs\":[{d}]}}", .{ conv, sent.seq }),
        .headers = &.{mk(tok_b.token)},
    });
    defer mark2.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, mark2.body, "\"errCode\":0") != null);
    const tips2 = try message_mod.getMessages(nconv, 0, 10);
    try std.testing.expectEqual(@as(usize, 1), countTips(tips2));

    // update_friends path emits friend_info_updated (1209 driver).
    _ = try friend_mod.sendFriendRequest(a, b, "hi");
    try friend_mod.respondFriendRequest(a, b, true, "");
    if (Capture.last) |old| {
        Capture.alloc.free(old);
        Capture.last = null;
    }
    try std.testing.expect(try friend_mod.updateFriend(a, b, "new remark", true, null));
    try std.testing.expect(Capture.last != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.last.?, a) != null);
    try std.testing.expect(std.mem.indexOf(u8, Capture.last.?, b) != null);

    _ = group_mod.dismissGroup(gid.group_id) catch {};
    _ = friend_mod.deleteFriend(a, b) catch {};
}

// ============================================================
// zent migration slice 4 (core-domain pilot): conversations —
// typed SaveOrUpdateOnWith upsert with GREATEST monotonic
// expressions, sql_scan DTO reads (ConvRow i16 bridge for the
// no-zero-tag enum), raw-by-design dynamic SET update
// ============================================================
test "zent: conversation upsert monotonic + read/update/delete" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[zent] layer not initialized — skipping", .{});
        return;
    }

    const db_mod = @import("modules/db_postgres/service.zig");
    const conv_pers_mod = @import("modules/conversation/persistence.zig");
    const conversation_mod = @import("modules/conversation/api.zig");
    const core_mod = core;
    const arena = ctx.arena_ptr.allocator();
    const owner = try ctx.register("cnv_a");
    const other = try ctx.register("cnv_b");
    const conv_id = try std.fmt.allocPrint(arena, "si_{s}_zx{s}", .{ owner, other });

    // Direct persistence handle: the plain-client arg routes upsertWithLatest
    // to the zent SaveOrUpdateOnWith branch (production send paths pass a Tx
    // and stay on the legacy branch until the TxClient migration).
    var pers = conv_pers_mod.ConversationPersistence.init(arena, db_mod.getClient());

    // 1) upsert inserts with the given seq + latest message
    const t1 = core_mod.unixNowSeconds();
    try pers.upsertWithLatest(db_mod.getClient(), owner, conv_id, 1, other, "", "msg v1", t1, other, 1, 5, 0, 0);
    var got = (try conversation_mod.getConversation(owner, conv_id)).?;
    try std.testing.expectEqual(@as(i64, 5), got.max_seq);
    try std.testing.expectEqualStrings("msg v1", got.latest_msg);
    try std.testing.expectEqual(conversation_mod.ConversationType.single, got.conversation_type);
    try std.testing.expect(!got.is_pinned);

    // 2) monotonic upsert: lower seq must not regress max_seq, but the
    //    latest-message fields advance (GREATEST upsert expressions)
    try pers.upsertWithLatest(db_mod.getClient(), owner, conv_id, 1, other, "", "msg v2", t1 + 5, other, 1, 3, 0, 0);
    got = (try conversation_mod.getConversation(owner, conv_id)).?;
    try std.testing.expectEqual(@as(i64, 5), got.max_seq);
    try std.testing.expectEqualStrings("msg v2", got.latest_msg);
    try std.testing.expect(got.update_time >= got.create_time);

    // 3) group_at_type monotonicity: 3 then 2 → stays 3
    try pers.upsertWithLatest(db_mod.getClient(), owner, conv_id, 1, other, "", "msg v3", t1 + 6, other, 1, 6, 3, 0);
    got = (try conversation_mod.getConversation(owner, conv_id)).?;
    try std.testing.expectEqual(@as(i64, 6), got.max_seq);
    try std.testing.expectEqual(@as(i16, 3), got.group_at_type);
    try pers.upsertWithLatest(db_mod.getClient(), owner, conv_id, 1, other, "", "msg v4", t1 + 7, other, 1, 7, 2, 0);
    got = (try conversation_mod.getConversation(owner, conv_id)).?;
    try std.testing.expectEqual(@as(i16, 3), got.group_at_type);

    // 4) partial update (zent dynamic-SET path): pin + mute, seq untouched
    _ = try conversation_mod.updateConversation(owner, conv_id, .{ .is_pinned = true, .recv_msg_opt = 2 });
    got = (try conversation_mod.getConversation(owner, conv_id)).?;
    try std.testing.expect(got.is_pinned);
    try std.testing.expectEqual(@as(i16, 2), got.recv_msg_opt);
    try std.testing.expectEqual(@as(i64, 7), got.max_seq);

    // 5) updateSeq absolute set
    try conversation_mod.updateSeq(owner, conv_id, 42);
    got = (try conversation_mod.getConversation(owner, conv_id)).?;
    try std.testing.expectEqual(@as(i64, 42), got.max_seq);

    // 6) list reads (DTO scan with the i16 enum bridge)
    const all = try conversation_mod.getConversationsByOwner(owner);
    var found = false;
    for (all) |c| {
        if (std.mem.eql(u8, c.conversation_id, conv_id)) found = true;
    }
    try std.testing.expect(found);
    const since = try conversation_mod.getConversationsByOwnerSince(owner, core_mod.unixNowSeconds() - 60);
    try std.testing.expect(since.len >= 1);

    // 7) typed count + delete (crud_helpers)
    try std.testing.expect(conversation_mod.conversationCount() >= 1);
    try std.testing.expect(try conversation_mod.deleteConversation(owner, conv_id));
    try std.testing.expect((try conversation_mod.getConversation(owner, conv_id)) == null);
}

// ============================================================
// Phase 84: RTC meeting persistence — rooms/participants live in
// PostgreSQL (survive restarts), create/close are TxClient
// transactions, stale rooms are archived at gateway start
// ============================================================
test "rtc: meeting lifecycle persists and restores" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    const zent = @import("zent");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const arena = ctx.arena_ptr.allocator();
    const host = try ctx.register("rtc_host");
    const guest = try ctx.register("rtc_guest");
    const room_id = try gw_root.generateRoomID(arena);

    // create → get round-trips every field through PostgreSQL
    try rtc_pers.createMeeting(room_id, host, "prod meeting");
    var m = (try rtc_pers.getMeeting(room_id)).?;
    try std.testing.expectEqualStrings("prod meeting", m.meeting_name);
    try std.testing.expectEqualStrings(host, m.host_user_id);
    try std.testing.expectEqual(@as(i32, 1), m.status);
    try std.testing.expect(m.create_time > 0);

    // duplicate room id is rejected (pk)
    try std.testing.expectError(error.RoomExists, rtc_pers.createMeeting(room_id, host, "dup"));

    // join (idempotent) + participant listing for signal fan-out
    try std.testing.expect(try rtc_pers.addParticipant(room_id, guest));
    try std.testing.expect(try rtc_pers.addParticipant(room_id, guest));
    const ids = try rtc_pers.getParticipantIds(room_id);
    try std.testing.expectEqual(@as(usize, 2), ids.len);

    // participant flags persist (mute / video off)
    try rtc_pers.setParticipantFlag(room_id, guest, "is_muted", true);
    try rtc_pers.setParticipantFlag(room_id, guest, "is_video_on", false);
    const MutedRow = struct { is_muted: bool, is_video_on: bool };
    const flag_row = (try zent.sql_scan.queryOne(
        MutedRow,
        allocator,
        zent_db.getDriver().?,
        "SELECT is_muted, is_video_on FROM rtc_participants WHERE room_id = $1 AND user_id = $2",
        &.{ .{ .string = room_id }, .{ .string = guest } },
    )).?;
    try std.testing.expect(flag_row.is_muted);
    try std.testing.expect(!flag_row.is_video_on);

    // layout + record state persist on the meeting row
    try rtc_pers.setLayout(room_id, 2);
    try rtc_pers.setRecordId(room_id, "rec_x1");
    m = (try rtc_pers.getMeeting(room_id)).?;
    try std.testing.expectEqual(@as(i32, 2), m.layout);
    try std.testing.expectEqualStrings("rec_x1", m.record_id.?);

    // transfer host: ownership checked in SQL
    try std.testing.expect(try rtc_pers.transferHost(room_id, host, guest));
    try std.testing.expect(!try rtc_pers.transferHost(room_id, host, guest)); // no longer host
    m = (try rtc_pers.getMeeting(room_id)).?;
    try std.testing.expectEqualStrings(guest, m.host_user_id);

    // list only returns active rooms
    const list = try rtc_pers.listActiveMeetings();
    var found = false;
    for (list) |it| {
        if (std.mem.eql(u8, it.room_id, room_id)) found = true;
    }
    try std.testing.expect(found);

    // close by non-host is a no-op; by host removes meeting + participants
    try std.testing.expect(!try rtc_pers.closeMeeting(room_id, host)); // guest owns it now
    try std.testing.expect(try rtc_pers.closeMeeting(room_id, guest));
    try std.testing.expect((try rtc_pers.getMeeting(room_id)) == null);
    const ids_after = try rtc_pers.getParticipantIds(room_id);
    try std.testing.expectEqual(@as(usize, 0), ids_after.len);
}

test "rtc: restart archives stale active rooms" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    const zent = @import("zent");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const arena = ctx.arena_ptr.allocator();
    const host = try ctx.register("rtc_stale");
    const room_id = try gw_root.generateRoomID(arena);

    try rtc_pers.createMeeting(room_id, host, "will be archived");
    try std.testing.expect((try rtc_pers.getMeeting(room_id)) != null);
    try rtc_pers.recordInvites(room_id, host, &.{"rtc_stale_invitee"});
    try std.testing.expectEqual(@as(usize, 1), (try rtc_pers.listInviteeIds(room_id)).len);

    // Simulates the next process start: every still-active room is ended
    // (status=2, ended_at set) and no longer answers queries.
    rtc_pers.archiveStaleMeetings();
    try std.testing.expect((try rtc_pers.getMeeting(room_id)) == null);
    try std.testing.expectEqual(@as(usize, 0), (try rtc_pers.listInviteeIds(room_id)).len);
    const ActiveRow = struct { status: i64, ended_at: ?i64 };
    const row = (try zent.sql_scan.queryOne(
        ActiveRow,
        allocator,
        zent_db.getDriver().?,
        "SELECT status, ended_at FROM rtc_meetings WHERE room_id = $1",
        &.{.{ .string = room_id }},
    )).?;
    try std.testing.expectEqual(@as(i64, 2), row.status);
    try std.testing.expect(row.ended_at != null);
}

test "rtc: participant roster exposes host + members with join metadata" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const arena = ctx.arena_ptr.allocator();
    const host = try ctx.register("rtc_roster_host");
    const member = try ctx.register("rtc_roster_member");
    const room_id = try gw_root.generateRoomID(arena);

    try rtc_pers.createMeeting(room_id, host, "roster room");
    try std.testing.expect(try rtc_pers.addParticipant(room_id, member));
    try rtc_pers.setParticipantFlag(room_id, member, "is_muted", true);

    // Creation inserts the host row first; the BIGSERIAL id tiebreak keeps the
    // order stable when both rows land in the same second.
    const roster = try rtc_pers.listParticipants(room_id);
    try std.testing.expectEqual(@as(usize, 2), roster.len);
    try std.testing.expectEqualStrings(host, roster[0].user_id);
    try std.testing.expectEqualStrings(member, roster[1].user_id);
    // Nickname comes from the users table (participant rows store it empty).
    try std.testing.expect(roster[0].nickname.len > 0);
    try std.testing.expect(roster[1].nickname.len > 0);
    try std.testing.expect(roster[0].joined_at > 0);
    try std.testing.expect(roster[1].joined_at >= roster[0].joined_at);
    try std.testing.expect(!roster[0].is_muted);
    try std.testing.expect(roster[1].is_muted);
    try std.testing.expect(roster[1].is_video_on);

    // Unknown room is an empty list; the handler maps "no meeting" to 404
    // before it reaches this query.
    const empty = try rtc_pers.listParticipants("room_does_not_exist");
    try std.testing.expectEqual(@as(usize, 0), empty.len);

    try std.testing.expect(try rtc_pers.closeMeeting(room_id, host));
}

test "handler contract: rtc roster permission + moderation SFU fallback" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");

    const host = try ctx.register("rtc_http_host");
    const member = try ctx.register("rtc_http_member");
    const outsider = try ctx.register("rtc_http_outsider");
    const host_tok = try auth_mod.loginWithPassword(host, "test1234", 1);
    const member_tok = try auth_mod.loginWithPassword(member, "test1234", 1);
    const outsider_tok = try auth_mod.loginWithPassword(outsider, "test1234", 1);

    const arena = ctx.arena_ptr.allocator();
    const room_id = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_id, host, "http roster");
    try std.testing.expect(try rtc_pers.addParticipant(room_id, member));

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\"}}", .{room_id});

    // Host reads the roster: camelCase fields, derived roles, join time.
    var host_roster = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/participants", .{
        .body = body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer host_roster.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, host_roster.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, host_roster.body, "\"participants\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, host_roster.body, "\"total\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, host_roster.body, host) != null);
    try std.testing.expect(std.mem.indexOf(u8, host_roster.body, member) != null);
    try std.testing.expect(std.mem.indexOf(u8, host_roster.body, "\"role\":\"host\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, host_roster.body, "\"role\":\"participant\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, host_roster.body, "\"joinedAt\"") != null);

    // A current participant may read it too.
    var member_roster = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/participants", .{
        .body = body,
        .headers = &.{.{ "token", member_tok.token }},
    });
    defer member_roster.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, member_roster.body, "\"errCode\":0") != null);

    // Anyone else is forbidden (10005), and no token is a 401.
    var outsider_roster = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/participants", .{
        .body = body,
        .headers = &.{.{ "token", outsider_tok.token }},
    });
    defer outsider_roster.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, outsider_roster.body, "\"errCode\":10005") != null);

    var no_token = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/participants", .{
        .body = body,
    });
    defer no_token.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, no_token.body, "\"errCode\":401") != null);

    // Unknown room → 404 for a valid token.
    var unknown = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/participants", .{
        .body = "{\"roomID\":\"room_missing\"}",
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer unknown.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, unknown.body, "\"errCode\":404") != null);

    // SFU disabled (signalling-only test config): DB state is applied and the
    // response says the media plane was not touched.
    const mute_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_id, member });
    var muted = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/mute", .{
        .body = mute_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer muted.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, muted.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, muted.body, "\"sfuApplied\":false") != null);
    try std.testing.expect(std.mem.indexOf(u8, muted.body, "\"sfuReason\":\"not_configured\"") != null);

    const roster_after_mute = try rtc_pers.listParticipants(room_id);
    var muted_seen = false;
    for (roster_after_mute) |p| {
        if (std.mem.eql(u8, p.user_id, member)) muted_seen = p.is_muted;
    }
    try std.testing.expect(muted_seen);

    var kicked = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/kick", .{
        .body = mute_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer kicked.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, kicked.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, kicked.body, "\"sfuApplied\":false") != null);
    const roster_after_kick = try rtc_pers.listParticipants(room_id);
    try std.testing.expectEqual(@as(usize, 1), roster_after_kick.len);

    try std.testing.expect(try rtc_pers.closeMeeting(room_id, host));
}

// ============================================================
// Security (audit H-1): RTC handlers derive the actor from the token.
// Body `userID`/`oldHostUserID` hints are only accepted when they match the
// token identity; host rights gate close/transfer/set_layout/record and
// participant rights gate signal/join/leave.
// ============================================================
test "handler contract: rtc body identity is never trusted" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const rtc_h = @import("modules/gateway/handlers/rtc.zig");
    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    g_rtc_capture.reset();
    rtc_h.setSignalObserver(captureRtcSignal);
    defer rtc_h.setSignalObserver(null);

    const host = try ctx.register("rtc_sec_host");
    const member = try ctx.register("rtc_sec_member");
    const outsider = try ctx.register("rtc_sec_outsider");
    const joiner = try ctx.register("rtc_sec_joiner");
    const host_tok = try auth_mod.loginWithPassword(host, "test1234", 1);
    const member_tok = try auth_mod.loginWithPassword(member, "test1234", 1);
    const outsider_tok = try auth_mod.loginWithPassword(outsider, "test1234", 1);
    const joiner_tok = try auth_mod.loginWithPassword(joiner, "test1234", 1);

    const arena = ctx.arena_ptr.allocator();
    const room_id = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_id, host, "secure room");
    try std.testing.expect(try rtc_pers.addParticipant(room_id, member));

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const post = struct {
        fn call(h: *zmodu.http.Server, path: []const u8, body: []const u8, token: ?[]const u8) !zmodu.http.Testkit.TestResponse {
            if (token) |t| {
                return zmodu.http.Testkit.dispatchOpts(h, .POST, path, .{
                    .body = body,
                    .headers = &.{.{ "token", t }},
                });
            }
            return zmodu.http.Testkit.dispatchOpts(h, .POST, path, .{ .body = body });
        }
    }.call;

    // close: body names the real host, token is an outsider → 10005.
    const close_as_host = try std.json.Stringify.valueAlloc(arena, .{ .roomID = room_id, .userID = host }, .{});
    var close_resp = try post(&holder.server, "/rtc-meeting/close", close_as_host, outsider_tok.token);
    defer close_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, close_resp.body, "\"errCode\":10005") != null);
    try std.testing.expect((try rtc_pers.getMeeting(room_id)) != null);

    // host token + body naming the member is impersonation → 10005.
    const close_as_member = try std.json.Stringify.valueAlloc(arena, .{ .roomID = room_id, .userID = member }, .{});
    var close_spoof = try post(&holder.server, "/rtc-meeting/close", close_as_member, host_tok.token);
    defer close_spoof.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, close_spoof.body, "\"errCode\":10005") != null);
    try std.testing.expect((try rtc_pers.getMeeting(room_id)) != null);

    // set_layout: non-host → 10005, host → applied.
    const layout_body = try std.json.Stringify.valueAlloc(arena, .{ .roomID = room_id, .layout = 3 }, .{});
    var layout_denied = try post(&holder.server, "/rtc-meeting/set_layout", layout_body, outsider_tok.token);
    defer layout_denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, layout_denied.body, "\"errCode\":10005") != null);
    var layout_ok = try post(&holder.server, "/rtc-meeting/set_layout", layout_body, host_tok.token);
    defer layout_ok.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, layout_ok.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(i32, 3), (try rtc_pers.getMeeting(room_id)).?.layout);

    // recording: non-host start/stop → 10005; host start writes the local
    // marker and host stop clears it (SFU unconfigured in this test config).
    const record_body = try std.json.Stringify.valueAlloc(arena, .{ .roomID = room_id }, .{});
    var record_denied = try post(&holder.server, "/rtc-meeting/record/start", record_body, outsider_tok.token);
    defer record_denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, record_denied.body, "\"errCode\":10005") != null);
    var record_ok = try post(&holder.server, "/rtc-meeting/record/start", record_body, host_tok.token);
    defer record_ok.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, record_ok.body, "\"errCode\":0") != null);
    try std.testing.expect((try rtc_pers.getMeeting(room_id)).?.record_id != null);
    var stop_denied = try post(&holder.server, "/rtc-meeting/record/stop", record_body, outsider_tok.token);
    defer stop_denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, stop_denied.body, "\"errCode\":10005") != null);
    var stop_ok = try post(&holder.server, "/rtc-meeting/record/stop", record_body, host_tok.token);
    defer stop_ok.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, stop_ok.body, "\"errCode\":0") != null);
    try std.testing.expect((try rtc_pers.getMeeting(room_id)).?.record_id == null);

    // signal: outsiders (even with a matching body id) cannot inject frames.
    const signal_body = try std.json.Stringify.valueAlloc(arena, .{
        .roomID = room_id,
        .userID = outsider,
        .signal = "{\"sdp\":\"offer\"}",
    }, .{});
    g_rtc_capture.reset();
    var signal_denied = try post(&holder.server, "/rtc-meeting/signal", signal_body, outsider_tok.token);
    defer signal_denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, signal_denied.body, "\"errCode\":10005") != null);
    try std.testing.expectEqual(@as(usize, 0), g_rtc_capture.calls);

    // member body claiming to be the host → 10005.
    const signal_spoof = try std.json.Stringify.valueAlloc(arena, .{
        .roomID = room_id,
        .userID = host,
        .signal = "{\"sdp\":\"offer\"}",
    }, .{});
    var spoof_resp = try post(&holder.server, "/rtc-meeting/signal", signal_spoof, member_tok.token);
    defer spoof_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, spoof_resp.body, "\"errCode\":10005") != null);
    try std.testing.expectEqual(@as(usize, 0), g_rtc_capture.calls);

    // participant (no body id) → accepted. (The legacy relay pushes the bare
    // `rtc_signal` JSON frame rather than a 1004 SignalResp, so the capture
    // seam does not see it; the endpoint response is the observable contract.)
    const signal_ok_body = try std.json.Stringify.valueAlloc(arena, .{
        .roomID = room_id,
        .signal = "{\"sdp\":\"offer\"}",
    }, .{});
    var signal_ok = try post(&holder.server, "/rtc-meeting/signal", signal_ok_body, member_tok.token);
    defer signal_ok.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, signal_ok.body, "\"errCode\":0") != null);

    // join: body naming another user is rejected; token identity joins.
    const join_spoof = try std.json.Stringify.valueAlloc(arena, .{ .roomID = room_id, .userID = outsider }, .{});
    var join_denied = try post(&holder.server, "/rtc-meeting/join", join_spoof, joiner_tok.token);
    defer join_denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, join_denied.body, "\"errCode\":10005") != null);
    try std.testing.expect(!rtc_pers.participantExists(room_id, joiner));
    const join_self = try std.json.Stringify.valueAlloc(arena, .{ .roomID = room_id }, .{});
    var join_ok = try post(&holder.server, "/rtc-meeting/join", join_self, joiner_tok.token);
    defer join_ok.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, join_ok.body, "\"errCode\":0") != null);
    try std.testing.expect(rtc_pers.participantExists(room_id, joiner));

    // leave: cannot leave as another user; token identity leaves.
    const leave_spoof = try std.json.Stringify.valueAlloc(arena, .{ .roomID = room_id, .userID = host }, .{});
    var leave_denied = try post(&holder.server, "/rtc-meeting/leave", leave_spoof, joiner_tok.token);
    defer leave_denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, leave_denied.body, "\"errCode\":10005") != null);
    try std.testing.expect(rtc_pers.participantExists(room_id, joiner));
    var leave_ok = try post(&holder.server, "/rtc-meeting/leave", join_self, joiner_tok.token);
    defer leave_ok.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, leave_ok.body, "\"errCode\":0") != null);
    try std.testing.expect(!rtc_pers.participantExists(room_id, joiner));

    // transfer: non-host (body old=host) → 10005; host body mismatch → 10005;
    // host with token identity → succeeds.
    const transfer_spoof = try std.json.Stringify.valueAlloc(arena, .{
        .roomID = room_id,
        .oldHostUserID = host,
        .newHostUserID = outsider,
    }, .{});
    var transfer_denied = try post(&holder.server, "/rtc-meeting/transfer_host", transfer_spoof, outsider_tok.token);
    defer transfer_denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, transfer_denied.body, "\"errCode\":10005") != null);
    try std.testing.expectEqualStrings(host, (try rtc_pers.getMeeting(room_id)).?.host_user_id);

    const transfer_mismatch = try std.json.Stringify.valueAlloc(arena, .{
        .roomID = room_id,
        .oldHostUserID = member,
        .newHostUserID = member,
    }, .{});
    var mismatch_resp = try post(&holder.server, "/rtc-meeting/transfer_host", transfer_mismatch, host_tok.token);
    defer mismatch_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, mismatch_resp.body, "\"errCode\":10005") != null);

    const transfer_ok_body = try std.json.Stringify.valueAlloc(arena, .{
        .roomID = room_id,
        .newHostUserID = member,
    }, .{});
    var transfer_ok = try post(&holder.server, "/rtc-meeting/transfer_host", transfer_ok_body, host_tok.token);
    defer transfer_ok.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, transfer_ok.body, "\"errCode\":0") != null);
    try std.testing.expectEqualStrings(member, (try rtc_pers.getMeeting(room_id)).?.host_user_id);

    // After transfer the old host loses host rights; the new host has them.
    var old_host_layout = try post(&holder.server, "/rtc-meeting/set_layout", layout_body, host_tok.token);
    defer old_host_layout.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, old_host_layout.body, "\"errCode\":10005") != null);
    var new_host_layout = try post(&holder.server, "/rtc-meeting/set_layout", layout_body, member_tok.token);
    defer new_host_layout.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, new_host_layout.body, "\"errCode\":0") != null);

    // close by the new host (no body id) succeeds; a missing token is 401.
    var close_no_token = try post(&holder.server, "/rtc-meeting/close", join_self, null);
    defer close_no_token.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, close_no_token.body, "\"errCode\":401") != null);
    var close_final = try post(&holder.server, "/rtc-meeting/close", join_self, member_tok.token);
    defer close_final.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, close_final.body, "\"errCode\":0") != null);
    try std.testing.expect((try rtc_pers.getMeeting(room_id)) == null);
}

/// Capture sink for server-originated 1004 frames (no WS transport needed).
const RtcSignalCapture = struct {
    calls: usize = 0,
    targets: [8][96]u8 = undefined,
    target_lens: [8]usize = [_]usize{ 0, 0, 0, 0, 0, 0, 0, 0 },
    target_count: usize = 0,
    room: [96]u8 = undefined,
    room_len: usize = 0,
    signal_type: i32 = 0,
    from: [96]u8 = undefined,
    from_len: usize = 0,
    data: [512]u8 = undefined,
    data_len: usize = 0,

    fn reset(self: *RtcSignalCapture) void {
        self.* = .{};
    }

    fn record(
        self: *RtcSignalCapture,
        user_ids: []const []const u8,
        room_id: []const u8,
        signal_type: i32,
        from_user_id: []const u8,
        data: []const u8,
    ) void {
        self.calls += 1;
        self.signal_type = signal_type;
        self.room_len = @min(room_id.len, self.room.len);
        @memcpy(self.room[0..self.room_len], room_id[0..self.room_len]);
        self.from_len = @min(from_user_id.len, self.from.len);
        @memcpy(self.from[0..self.from_len], from_user_id[0..self.from_len]);
        self.data_len = @min(data.len, self.data.len);
        @memcpy(self.data[0..self.data_len], data[0..self.data_len]);
        self.target_count = 0;
        for (user_ids) |uid| {
            if (self.target_count >= self.targets.len) break;
            const n = @min(uid.len, self.targets[0].len);
            @memcpy(self.targets[self.target_count][0..n], uid[0..n]);
            self.target_lens[self.target_count] = n;
            self.target_count += 1;
        }
    }

    fn roomID(self: *const RtcSignalCapture) []const u8 {
        return self.room[0..self.room_len];
    }

    fn fromUser(self: *const RtcSignalCapture) []const u8 {
        return self.from[0..self.from_len];
    }

    fn payload(self: *const RtcSignalCapture) []const u8 {
        return self.data[0..self.data_len];
    }

    fn hasTarget(self: *const RtcSignalCapture, uid: []const u8) bool {
        for (0..self.target_count) |i| {
            if (std.mem.eql(u8, self.targets[i][0..self.target_lens[i]], uid)) return true;
        }
        return false;
    }
};

var g_rtc_capture = RtcSignalCapture{};

fn captureRtcSignal(
    user_ids: []const []const u8,
    room_id: []const u8,
    signal_type: i32,
    from_user_id: []const u8,
    data: []const u8,
) void {
    g_rtc_capture.record(user_ids, room_id, signal_type, from_user_id, data);
}

test "handler contract: rtc invite pushes 1004 to unjoined callee with video payload" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const rtc_h = @import("modules/gateway/handlers/rtc.zig");
    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    g_rtc_capture.reset();
    rtc_h.setSignalObserver(captureRtcSignal);
    defer rtc_h.setSignalObserver(null);

    const host = try ctx.register("rtc_push_host");
    const callee = try ctx.register("rtc_push_callee");
    const host_tok = try auth_mod.loginWithPassword(host, "test1234", 1);
    const arena = ctx.arena_ptr.allocator();
    const room_id = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_id, host, "RTC push room");

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userIDs\":[\"{s}\"],\"video\":true}}", .{ room_id, callee });
    var resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/invite", .{
        .body = body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"errCode\":0") != null);

    // One 1004 push, callback identity = caller, target = unjoined callee.
    try std.testing.expectEqual(@as(usize, 1), g_rtc_capture.calls);
    try std.testing.expectEqual(@as(i32, 1), g_rtc_capture.signal_type);
    try std.testing.expectEqualStrings(room_id, g_rtc_capture.roomID());
    try std.testing.expectEqualStrings(host, g_rtc_capture.fromUser());
    try std.testing.expectEqual(@as(usize, 1), g_rtc_capture.target_count);
    try std.testing.expect(g_rtc_capture.hasTarget(callee));
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"video\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"meetingName\":\"RTC push room\"") != null);

    // The callee was never added to the roster; invites are tracked separately
    // so cancel can still reach them.
    try std.testing.expect(!rtc_pers.participantExists(room_id, callee));
    const invitee_ids = try rtc_pers.listInviteeIds(room_id);
    var tracked = false;
    for (invitee_ids) |uid| {
        if (std.mem.eql(u8, uid, callee)) tracked = true;
    }
    try std.testing.expect(tracked);

    // Voice invite carries video:false.
    g_rtc_capture.reset();
    const voice_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userIDs\":[\"{s}\"]}}", .{ room_id, callee });
    var voice = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/invite", .{
        .body = voice_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer voice.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, voice.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"video\":false") != null);

    try std.testing.expect(try rtc_pers.closeMeeting(room_id, host));
    try std.testing.expectEqual(@as(usize, 0), (try rtc_pers.listInviteeIds(room_id)).len);
}

test "handler contract: rtc cancel signals all invitees + closes room, host only" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const rtc_h = @import("modules/gateway/handlers/rtc.zig");
    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    g_rtc_capture.reset();
    rtc_h.setSignalObserver(captureRtcSignal);
    defer rtc_h.setSignalObserver(null);

    const host = try ctx.register("rtc_cancel_host");
    const callee = try ctx.register("rtc_cancel_callee");
    const host_tok = try auth_mod.loginWithPassword(host, "test1234", 1);
    const callee_tok = try auth_mod.loginWithPassword(callee, "test1234", 1);
    const arena = ctx.arena_ptr.allocator();
    const room_id = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_id, host, "cancel room");

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    // Ring the callee (records the invite) so cancel must reach a non-member.
    const invite_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userIDs\":[\"{s}\"]}}", .{ room_id, callee });
    var invited = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/invite", .{
        .body = invite_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer invited.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, invited.body, "\"errCode\":0") != null);
    try std.testing.expect(!rtc_pers.participantExists(room_id, callee));
    g_rtc_capture.reset();

    const cancel_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_id, host });

    // Non-host cancel → 10005, no signal, room still active.
    var denied = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/cancel", .{
        .body = cancel_body,
        .headers = &.{.{ "token", callee_tok.token }},
    });
    defer denied.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, denied.body, "\"errCode\":10005") != null);
    try std.testing.expectEqual(@as(usize, 0), g_rtc_capture.calls);
    try std.testing.expect((try rtc_pers.getMeeting(room_id)) != null);

    // Body says callee but token is host → impersonation rejected.
    const mismatch_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_id, callee });
    var mismatch = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/cancel", .{
        .body = mismatch_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer mismatch.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, mismatch.body, "\"errCode\":10005") != null);
    try std.testing.expectEqual(@as(usize, 0), g_rtc_capture.calls);

    // Host cancel → 1004 signalType=5 to the unjoined invitee (+ host row).
    var cancelled = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/cancel", .{
        .body = cancel_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer cancelled.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, cancelled.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(usize, 1), g_rtc_capture.calls);
    try std.testing.expectEqual(@as(i32, 5), g_rtc_capture.signal_type);
    try std.testing.expectEqualStrings(host, g_rtc_capture.fromUser());
    try std.testing.expectEqualStrings(room_id, g_rtc_capture.roomID());
    try std.testing.expect(g_rtc_capture.hasTarget(callee));
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"meetingName\":\"cancel room\"") != null);

    // Cancel is a hard stop: room + participants + invites are gone.
    try std.testing.expect((try rtc_pers.getMeeting(room_id)) == null);
    try std.testing.expectEqual(@as(usize, 0), (try rtc_pers.getParticipantIds(room_id)).len);
    try std.testing.expectEqual(@as(usize, 0), (try rtc_pers.listInviteeIds(room_id)).len);

    g_rtc_capture.reset();
    var missing = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/cancel", .{
        .body = cancel_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer missing.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, missing.body, "\"errCode\":404") != null);
    try std.testing.expectEqual(@as(usize, 0), g_rtc_capture.calls);
}

test "handler contract: rtc reject pushes 1004 signalType=3 to host" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const rtc_h = @import("modules/gateway/handlers/rtc.zig");
    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    g_rtc_capture.reset();
    rtc_h.setSignalObserver(captureRtcSignal);
    defer rtc_h.setSignalObserver(null);

    const host = try ctx.register("rtc_reject_host");
    const callee = try ctx.register("rtc_reject_callee");
    const callee_tok = try auth_mod.loginWithPassword(callee, "test1234", 1);
    const arena = ctx.arena_ptr.allocator();
    const room_id = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_id, host, "reject room");

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const reject_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_id, callee });

    // Impersonating another user is rejected before any signal is emitted.
    const spoof_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_id, host });
    var spoof = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/reject", .{
        .body = spoof_body,
        .headers = &.{.{ "token", callee_tok.token }},
    });
    defer spoof.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, spoof.body, "\"errCode\":10005") != null);
    try std.testing.expectEqual(@as(usize, 0), g_rtc_capture.calls);

    var rejected = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/reject", .{
        .body = reject_body,
        .headers = &.{.{ "token", callee_tok.token }},
    });
    defer rejected.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, rejected.body, "\"errCode\":0") != null);

    try std.testing.expectEqual(@as(usize, 1), g_rtc_capture.calls);
    try std.testing.expectEqual(@as(i32, 3), g_rtc_capture.signal_type);
    try std.testing.expectEqualStrings(callee, g_rtc_capture.fromUser());
    try std.testing.expectEqualStrings(room_id, g_rtc_capture.roomID());
    try std.testing.expectEqual(@as(usize, 1), g_rtc_capture.target_count);
    try std.testing.expect(g_rtc_capture.hasTarget(host));
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"meetingName\":\"reject room\"") != null);

    try std.testing.expect(try rtc_pers.closeMeeting(room_id, host));
}

test "handler contract: rtc accept pushes 1004 signalType=2 to the host" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const rtc_h = @import("modules/gateway/handlers/rtc.zig");
    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    g_rtc_capture.reset();
    rtc_h.setSignalObserver(captureRtcSignal);
    defer rtc_h.setSignalObserver(null);

    const host = try ctx.register("rtc_accept_host");
    const callee = try ctx.register("rtc_accept_callee");
    const host_tok = try auth_mod.loginWithPassword(host, "test1234", 1);
    const callee_tok = try auth_mod.loginWithPassword(callee, "test1234", 1);
    const arena = ctx.arena_ptr.allocator();
    const room_id = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_id, host, "accept room");

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    // Impersonation is rejected before any signal/roster change.
    const spoof_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\",\"video\":false}}", .{ room_id, callee });
    var spoof = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/accept", .{
        .body = spoof_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer spoof.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, spoof.body, "\"errCode\":10005") != null);
    try std.testing.expectEqual(@as(usize, 0), g_rtc_capture.calls);
    try std.testing.expect(!rtc_pers.participantExists(room_id, callee));

    // Voice accept: callee joins the roster + host gets one 1004 type=2.
    var accepted = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/accept", .{
        .body = spoof_body,
        .headers = &.{.{ "token", callee_tok.token }},
    });
    defer accepted.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, accepted.body, "\"errCode\":0") != null);
    try std.testing.expect(rtc_pers.participantExists(room_id, callee));

    try std.testing.expectEqual(@as(usize, 1), g_rtc_capture.calls);
    try std.testing.expectEqual(@as(i32, 2), g_rtc_capture.signal_type);
    try std.testing.expectEqualStrings(callee, g_rtc_capture.fromUser());
    try std.testing.expectEqualStrings(room_id, g_rtc_capture.roomID());
    try std.testing.expectEqual(@as(usize, 1), g_rtc_capture.target_count);
    try std.testing.expect(g_rtc_capture.hasTarget(host));
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"video\":false") != null);
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"meetingName\"") == null);

    // `video` omitted defaults to true (meeting default); re-accept is
    // idempotent for the roster but re-announces the answer.
    g_rtc_capture.reset();
    const default_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_id, callee });
    var defaulted = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/accept", .{
        .body = default_body,
        .headers = &.{.{ "token", callee_tok.token }},
    });
    defer defaulted.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, defaulted.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(usize, 1), g_rtc_capture.calls);
    try std.testing.expectEqual(@as(i32, 2), g_rtc_capture.signal_type);
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"video\":true") != null);

    // Unknown/ended room: legacy 200 no-op, no signal, no roster row.
    g_rtc_capture.reset();
    const missing_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"room_missing\",\"userID\":\"{s}\"}}", .{callee});
    var missing = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/accept", .{
        .body = missing_body,
        .headers = &.{.{ "token", callee_tok.token }},
    });
    defer missing.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, missing.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(usize, 0), g_rtc_capture.calls);
    try std.testing.expect(!rtc_pers.participantExists("room_missing", callee));

    try std.testing.expect(try rtc_pers.closeMeeting(room_id, host));
}

test "handler contract: rtc group reject persists a 2001 rtc_rejected tip" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const rtc_h = @import("modules/gateway/handlers/rtc.zig");
    const zent = @import("zent");
    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    const host = try ctx.register("rtc_gtip_host");
    const member = try ctx.register("rtc_gtip_member");
    const joiner = try ctx.register("rtc_gtip_joiner");
    const decliner = try ctx.register("rtc_gtip_decliner");
    const decliner_tok = try auth_mod.loginWithPassword(decliner, "test1234", 1);
    const arena = ctx.arena_ptr.allocator();

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    g_rtc_capture.reset();
    rtc_h.setSignalObserver(captureRtcSignal);
    defer rtc_h.setSignalObserver(null);

    const CountRow = struct { n: i64 };
    const TipRow = struct { receiver_id: []const u8, content: []const u8 };
    const count_tips = struct {
        fn call(
            drv: zent.sql_driver.Driver,
            room: []const u8,
        ) !i64 {
            const pattern = try std.fmt.allocPrint(core.getAllocator(), "%{s}%", .{room});
            defer core.getAllocator().free(pattern);
            const row = (try zent.sql_scan.queryOne(
                CountRow,
                core.getAllocator(),
                drv,
                "SELECT COUNT(*) AS n FROM messages WHERE content_type = 2001 AND content LIKE $1",
                &.{.{ .string = pattern }},
            )) orelse return 0;
            return row.n;
        }
    }.call;

    // Case 1: group inferred from the roster (>2 participants), no groupID.
    const room_a = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_a, host, "group reject room");
    try std.testing.expect(try rtc_pers.addParticipant(room_a, member));
    try std.testing.expect(try rtc_pers.addParticipant(room_a, joiner));

    const reject_a = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_a, decliner });
    var rejected = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/reject", .{
        .body = reject_a,
        .headers = &.{.{ "token", decliner_tok.token }},
    });
    defer rejected.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, rejected.body, "\"errCode\":0") != null);

    // 1004 type=3 still targets the host; the tip is a persisted 2001 row.
    try std.testing.expectEqual(@as(i32, 3), g_rtc_capture.signal_type);
    try std.testing.expect(g_rtc_capture.hasTarget(host));

    try std.testing.expectEqual(@as(i64, 1), try count_tips(zent_db.getDriver().?, room_a));
    const pattern_a = try std.fmt.allocPrint(arena, "%{s}%", .{room_a});
    const tip = (try zent.sql_scan.queryOne(
        TipRow,
        allocator,
        zent_db.getDriver().?,
        "SELECT receiver_id, content FROM messages WHERE content_type = 2001 AND content LIKE $1 ORDER BY create_time DESC LIMIT 1",
        &.{.{ .string = pattern_a }},
    )).?;
    defer allocator.free(tip.receiver_id);
    defer allocator.free(tip.content);
    try std.testing.expectEqualStrings(host, tip.receiver_id);
    try std.testing.expect(std.mem.indexOf(u8, tip.content, "\"event\":\"rtc_rejected\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, tip.content, room_a) != null);
    try std.testing.expect(std.mem.indexOf(u8, tip.content, decliner) != null);
    try std.testing.expect(std.mem.indexOf(u8, tip.content, "\"meetingName\":\"group reject room\"") != null);

    try std.testing.expect(try rtc_pers.closeMeeting(room_a, host));

    // Case 2: groupID on the request marks a group meeting even with a
    // 2-participant roster (host + one joined callee).
    g_rtc_capture.reset();
    const room_b = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_b, host, "group id room");
    try std.testing.expect(try rtc_pers.addParticipant(room_b, member));

    const reject_b = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\",\"groupID\":\"g_rtc_1\"}}", .{ room_b, decliner });
    var rejected_b = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/reject", .{
        .body = reject_b,
        .headers = &.{.{ "token", decliner_tok.token }},
    });
    defer rejected_b.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, rejected_b.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(i64, 1), try count_tips(zent_db.getDriver().?, room_b));

    // The 1004 reject payload echoes groupID so clients can keep context.
    try std.testing.expect(std.mem.indexOf(u8, g_rtc_capture.payload(), "\"groupID\":\"g_rtc_1\"") != null);

    try std.testing.expect(try rtc_pers.closeMeeting(room_b, host));

    // Case 3: a plain 1:1 reject (2 participants, no groupID) creates no tip.
    g_rtc_capture.reset();
    const room_c = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_c, host, "one to one room");
    const reject_c = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_c, decliner });
    var rejected_c = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/reject", .{
        .body = reject_c,
        .headers = &.{.{ "token", decliner_tok.token }},
    });
    defer rejected_c.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, rejected_c.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(i64, 0), try count_tips(zent_db.getDriver().?, room_c));
    try std.testing.expectEqual(@as(i32, 3), g_rtc_capture.signal_type);

    try std.testing.expect(try rtc_pers.closeMeeting(room_c, host));
}

test "handler contract: rtc moderation endpoints are host-only" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const rtc_pers = @import("modules/gateway/rtc/store.zig");
    const gw_root = @import("modules/gateway/root.zig");
    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[rtc] layer not initialized — skipping", .{});
        return;
    }

    const host = try ctx.register("rtc_mod_host");
    const member = try ctx.register("rtc_mod_member");
    const host_tok = try auth_mod.loginWithPassword(host, "test1234", 1);
    const member_tok = try auth_mod.loginWithPassword(member, "test1234", 1);
    const arena = ctx.arena_ptr.allocator();
    const room_id = try gw_root.generateRoomID(arena);
    try rtc_pers.createMeeting(room_id, host, "moderation room");
    try std.testing.expect(try rtc_pers.addParticipant(room_id, member));

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }

    const target_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_id, member });
    const endpoints = [_][]const u8{
        "/rtc-meeting/kick",
        "/rtc-meeting/mute",
        "/rtc-meeting/unmute",
        "/rtc-meeting/video_on",
        "/rtc-meeting/video_off",
    };

    // Non-host member: every moderation endpoint is 10005 and nothing changes.
    for (endpoints) |path| {
        var resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, path, .{
            .body = target_body,
            .headers = &.{.{ "token", member_tok.token }},
        });
        defer resp.deinit(kit_arena.allocator());
        try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"errCode\":10005") != null);
    }
    try std.testing.expect(rtc_pers.participantExists(room_id, member));
    // Flags untouched by the rejected calls.
    const roster = try rtc_pers.listParticipants(room_id);
    for (roster) |p| {
        if (std.mem.eql(u8, p.user_id, member)) {
            try std.testing.expect(!p.is_muted);
            try std.testing.expect(p.is_video_on);
        }
    }

    // Host: the whole matrix succeeds (DB + signalling-only SFU fallback).
    for (endpoints[1..]) |path| {
        var resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, path, .{
            .body = target_body,
            .headers = &.{.{ "token", host_tok.token }},
        });
        defer resp.deinit(kit_arena.allocator());
        try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"errCode\":0") != null);
        try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"sfuApplied\":false") != null);
    }
    // The host cannot kick itself (would orphan the room).
    const host_body = try std.fmt.allocPrint(arena, "{{\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ room_id, host });
    var self_kick = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/kick", .{
        .body = host_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer self_kick.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, self_kick.body, "\"errCode\":10005") != null);

    var kicked = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/kick", .{
        .body = target_body,
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer kicked.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, kicked.body, "\"errCode\":0") != null);
    try std.testing.expect(!rtc_pers.participantExists(room_id, member));

    // No token → 401; unknown room → 404 for the host.
    var anonymous = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/mute", .{
        .body = target_body,
    });
    defer anonymous.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, anonymous.body, "\"errCode\":401") != null);

    var unknown = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/rtc-meeting/mute", .{
        .body = "{\"roomID\":\"room_missing\",\"userID\":\"nobody\"}",
        .headers = &.{.{ "token", host_tok.token }},
    });
    defer unknown.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, unknown.body, "\"errCode\":404") != null);

    try std.testing.expect(try rtc_pers.closeMeeting(room_id, host));
}

// ============================================================
// Phase 88: third.searchLogs on zent — dynamic WHERE over the
// four optional filters, count+page in one aliased scan
// ============================================================
test "zent: third searchLogs dynamic WHERE + pagination" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) {
        std.log.warn("[zent] layer not initialized — skipping", .{});
        return;
    }

    const third_mod = @import("modules/third/api.zig");
    const arena = ctx.arena_ptr.allocator();
    const log_a = try ctx.uid("log_u1");
    const log_b = try ctx.uid("log_u2");

    // seed: log_a platform 1, log_b platform 2
    try third_mod.saveLog(log_a, 1, "https://f/u1a.log");
    try third_mod.saveLog(log_a, 1, "https://f/u1b.log");
    try third_mod.saveLog(log_b, 2, "https://f/u2a.log");

    // no filter: sees both users
    const all = try third_mod.searchLogs(arena, null, null, null, null, 1, 50);
    var u1_count: usize = 0;
    var u2_count: usize = 0;
    for (all.logs) |l| {
        if (std.mem.eql(u8, l.user_id, log_a)) u1_count += 1;
        if (std.mem.eql(u8, l.user_id, log_b)) u2_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), u1_count);
    try std.testing.expectEqual(@as(usize, 1), u2_count);
    try std.testing.expect(all.total >= 3);

    // user filter (single condition)
    const by_user = try third_mod.searchLogs(arena, log_b, null, null, null, 1, 50);
    try std.testing.expectEqual(@as(usize, 1), by_user.logs.len);
    try std.testing.expectEqualStrings(log_b, by_user.logs[0].user_id);

    // combined conditions: user_id + platform (both match)
    const combined = try third_mod.searchLogs(arena, log_a, 1, null, null, 1, 50);
    try std.testing.expectEqual(@as(usize, 2), combined.logs.len);
    // combined: user_id matches but platform does not → empty
    const mismatch = try third_mod.searchLogs(arena, log_a, 2, null, null, 1, 50);
    try std.testing.expectEqual(@as(usize, 0), mismatch.logs.len);

    // time window (last ~1h) catches the fresh rows; future window catches none
    const now = core.unixNowSeconds();
    const recent = try third_mod.searchLogs(arena, null, null, now - 3600, null, 1, 50);
    try std.testing.expect(recent.total >= 3);
    const future = try third_mod.searchLogs(arena, null, null, null, now - 7200, 1, 50);
    try std.testing.expectEqual(@as(usize, 0), future.logs.len);

    // pagination: DESC order, page 2 with size 1 differs from page 1
    // (DB rows accumulate across test runs — assert relative order, not URLs)
    const page1 = try third_mod.searchLogs(arena, log_a, null, null, null, 1, 1);
    try std.testing.expectEqual(@as(usize, 1), page1.logs.len);
    const page2 = try third_mod.searchLogs(arena, log_a, null, null, null, 2, 1);
    try std.testing.expectEqual(@as(usize, 1), page2.logs.len);
    try std.testing.expect(!std.mem.eql(u8, page1.logs[0].file_url, page2.logs[0].file_url));
    // DESC ordering within one page-set: page 1 row is the newest
    try std.testing.expect(page1.logs[0].created_at >= page2.logs[0].created_at);

    // cleanup: test rows must not accumulate (0-residue principle)
    _ = try zent_db.getDriver().?.exec("DELETE FROM app_logs WHERE file_url LIKE 'https://f/%'", &.{});
}

// ============================================================
// Phase 89: admin surface — secret-gated admin login, registration
// toggle, user blocks (ban rejects login, search lists, unblock
// restores) — Go open-im-chat aligned contracts
// ============================================================
test "admin: allow_register toggle + user blocks + secret gate" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const admin_pers = @import("modules/admin/persistence.zig");
    const admin_mod = @import("modules/admin/service.zig");
    const config_mod = @import("modules/config/api.zig");
    const arena = ctx.arena_ptr.allocator();
    // Effective admin credential: [admin] secret when set, else [jwt] secret.
    const secret = config_mod.effectiveAdminSecret(config_mod.getConfig());

    // --- allow_register toggle ---
    try admin_pers.setAllowRegister(false);
    try std.testing.expect(!admin_mod.getAllowRegister());
    try admin_pers.setAllowRegister(true);
    try std.testing.expect(admin_mod.getAllowRegister());

    // --- user blocks: add → login rejected → search lists → del → login ok ---
    const banned = try ctx.register("blk_admin");
    try admin_pers.blockUser(banned, "policy violation", "admin");

    try std.testing.expect(admin_mod.isBlocked(banned));
    try std.testing.expect(!admin_mod.isBlocked("never-blocked-user"));

    const auth_mod = @import("modules/auth/api.zig");
    try std.testing.expectError(error.BannedUser, auth_mod.loginWithPassword(banned, "test1234", 1));

    const rows = try admin_pers.searchBlocks(arena, 0, 50);
    try std.testing.expectEqual(@as(i64, 1), admin_pers.countBlocks());
    var found = false;
    for (rows) |r| {
        if (std.mem.eql(u8, r.user_id, banned)) {
            found = true;
            try std.testing.expectEqualStrings("policy violation", r.reason);
            try std.testing.expectEqualStrings("admin", r.operator_user_id);
        }
    }
    try std.testing.expect(found);

    try admin_pers.unblockUser(banned);
    try std.testing.expect(!admin_mod.isBlocked(banned));
    // login works again (validates the block check is the only gate)
    _ = try auth_mod.loginWithPassword(banned, "test1234", 1);

    // Weak secret must never mint an admin token. With a strong secret, a
    // regular user still cannot receive an admin token.
    if (config_mod.isWeakJwtSecret(secret)) {
        try std.testing.expectError(error.InvalidSecret, auth_mod.getAuth().getAdminToken(secret, banned));
    } else {
        try std.testing.expectError(error.AdminUserRequired, auth_mod.getAuth().getAdminToken(secret, banned));
    }
}

// ============================================================
// Phase 94: remaining open-im-chat admin endpoints used by
// ui/admin (app versions, default friends/groups, notification
// accounts, log deletion, account aliases)
// ============================================================
test "admin: app versions + defaults + notifications + logs HTTP contract" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const admin_mod = @import("modules/admin/service.zig");
    const admin_pers = @import("modules/admin/persistence.zig");
    const config_mod = @import("modules/config/api.zig");
    const auth_mod = @import("modules/auth/api.zig");
    const group_mod = @import("modules/group/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const third_mod = @import("modules/third/api.zig");
    const zent_db = @import("zent_db.zig");
    const arena = ctx.arena_ptr.allocator();
    const secret = config_mod.effectiveAdminSecret(config_mod.getConfig());
    if (config_mod.isWeakJwtSecret(secret)) return;

    // Built-in admin account (password = effective admin secret).
    try admin_mod.ensureAdminSeed();
    const admin_tok = try auth_mod.loginWithPassword("admin", secret, 1);

    const target = try ctx.register("adm_target");
    const gid = try std.fmt.allocPrint(arena, "adm_g_{d}", .{ctx.suffix});
    _ = try group_mod.createGroup(.{ .group_id = gid, .group_name = "Admin default group", .creator_user_id = target });
    const platform = try std.fmt.allocPrint(arena, "en_US_test_{d}", .{ctx.suffix});
    const log_url = try std.fmt.allocPrint(arena, "https://logs.test/adm_{d}.log", .{ctx.suffix});
    try third_mod.saveLog(target, 1, log_url);
    defer {
        if (zent_db.getDriver()) |drv| {
            _ = drv.exec("DELETE FROM app_versions WHERE platform = $1", &.{.{ .string = platform }}) catch {};
            _ = drv.exec("DELETE FROM default_users WHERE user_id = $1", &.{.{ .string = target }}) catch {};
            _ = drv.exec("DELETE FROM default_groups WHERE group_id = $1", &.{.{ .string = gid }}) catch {};
            _ = drv.exec("DELETE FROM notification_accounts WHERE user_id = $1", &.{.{ .string = target }}) catch {};
            _ = drv.exec("DELETE FROM app_logs WHERE file_url = $1", &.{.{ .string = log_url }}) catch {};
        }
    }

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const admin_headers = [_]zmodu.http.Testkit.HeaderPair{
        .{ "token", admin_tok.token },
        .{ "X-Admin-Secret", secret },
    };
    const token_headers = [_]zmodu.http.Testkit.HeaderPair{.{ "token", admin_tok.token }};
    const wrong_secret_headers = [_]zmodu.http.Testkit.HeaderPair{
        .{ "token", admin_tok.token },
        .{ "X-Admin-Secret", "definitely-not-the-admin-secret" },
    };
    const kit = kit_arena.allocator();

    // Phase 121 unified admin auth: the admin token alone is the credential
    // (no X-Admin-Secret header required). The deprecated header is ignored
    // (a stale value neither helps nor hurts); ordinary user tokens are
    // rejected by the admin role gate.
    var no_secret = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/allow_register/get", .{
        .body = "{}",
        .headers = &token_headers,
    });
    defer no_secret.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, no_secret.body, "\"errCode\":0") != null);

    var wrong_secret = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/allow_register/get", .{
        .body = "{}",
        .headers = &wrong_secret_headers,
    });
    defer wrong_secret.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, wrong_secret.body, "\"errCode\":0") != null);

    const plain_tok = try auth_mod.loginWithPassword(target, "test1234", 1);
    var plain_admin_call = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/allow_register/get", .{
        .body = "{}",
        .headers = &.{ .{ "token", plain_tok.token }, .{ "X-Admin-Secret", secret } },
    });
    defer plain_admin_call.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, plain_admin_call.body, "\"errCode\":0") == null);
    try std.testing.expect(std.mem.indexOf(u8, plain_admin_call.body, "admin required") != null);

    // --- allow_register POST aliases ---
    var get_reg = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/allow_register/get", .{
        .body = "{}",
        .headers = &admin_headers,
    });
    defer get_reg.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, get_reg.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, get_reg.body, "\"allowRegister\":") != null);

    var set_reg = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/allow_register/set", .{
        .body = "{\"allowRegister\":true}",
        .headers = &admin_headers,
    });
    defer set_reg.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, set_reg.body, "\"errCode\":0") != null);

    // --- app versions: add → page → update → delete ---
    const add_body = try std.fmt.allocPrint(arena, "{{\"platform\":\"{s}\",\"version\":\"1.0.0\",\"url\":\"https://dl/1.apk\",\"text\":\"first\",\"force\":true,\"latest\":true,\"hot\":false}}", .{platform});
    var add_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/application/add_version", .{
        .body = add_body,
        .headers = &admin_headers,
    });
    defer add_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_resp.body, "\"errCode\":0") != null);
    const parsed_add = try std.json.parseFromSlice(std.json.Value, kit, add_resp.body, .{});
    const version_id = parsed_add.value.object.get("data").?.object.get("id").?.string;

    const page_body = try std.fmt.allocPrint(arena, "{{\"platform\":[\"{s}\"],\"pagination\":{{\"pageNumber\":1,\"showNumber\":10}}}}", .{platform});
    var page_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/application/page_versions", .{
        .body = page_body,
        .headers = &admin_headers,
    });
    defer page_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "\"versions\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "\"force\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "\"latest\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "\"text\":\"first\"") != null);

    const update_body = try std.fmt.allocPrint(arena, "{{\"id\":\"{s}\",\"platform\":\"{s}\",\"version\":\"1.0.1\",\"url\":\"https://dl/1.apk\",\"text\":\"second\",\"force\":false,\"latest\":true,\"hot\":true}}", .{ version_id, platform });
    var update_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/application/update_version", .{
        .body = update_body,
        .headers = &admin_headers,
    });
    defer update_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, update_resp.body, "\"errCode\":0") != null);
    // persistence check
    const stored = try admin_pers.listAppVersions(arena, &.{platform}, 0, 10);
    try std.testing.expectEqual(@as(usize, 1), stored.len);
    try std.testing.expectEqualStrings("1.0.1", stored[0].version_str);
    try std.testing.expectEqualStrings("second", stored[0].description);

    const del_body = try std.fmt.allocPrint(arena, "{{\"id\":[\"{s}\"]}}", .{version_id});
    var del_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/application/delete_version", .{
        .body = del_body,
        .headers = &admin_headers,
    });
    defer del_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, del_resp.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(i64, 0), admin_pers.countAppVersions(&.{platform}));

    // --- default friends ---
    const d_user_add = try std.fmt.allocPrint(arena, "{{\"userIDs\":[\"{s}\"]}}", .{target});
    var du_add = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/default/user/add", .{
        .body = d_user_add,
        .headers = &admin_headers,
    });
    defer du_add.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, du_add.body, "\"errCode\":0") != null);
    const d_user_search = try std.fmt.allocPrint(arena, "{{\"keyword\":\"{s}\",\"pagination\":{{\"pageNumber\":1,\"showNumber\":10}}}}", .{target});
    var du_search = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/default/user/search", .{
        .body = d_user_search,
        .headers = &admin_headers,
    });
    defer du_search.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, du_search.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, du_search.body, "\"users\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, du_search.body, target) != null);
    try std.testing.expect(std.mem.indexOf(u8, du_search.body, "\"user\":{") != null);
    var du_del = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/default/user/del", .{
        .body = d_user_add,
        .headers = &admin_headers,
    });
    defer du_del.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, du_del.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(i64, 0), admin_pers.countDefaultUsers(target));

    // --- default groups ---
    const d_group_add = try std.fmt.allocPrint(arena, "{{\"groupIDs\":[\"{s}\"]}}", .{gid});
    var dg_add = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/default/group/add", .{
        .body = d_group_add,
        .headers = &admin_headers,
    });
    defer dg_add.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, dg_add.body, "\"errCode\":0") != null);
    var dg_search = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/default/group/search", .{
        .body = "{\"pagination\":{\"pageNumber\":1,\"showNumber\":10}}",
        .headers = &admin_headers,
    });
    defer dg_search.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, dg_search.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, dg_search.body, gid) != null);
    try std.testing.expect(std.mem.indexOf(u8, dg_search.body, "\"groupID\":") != null);
    var dg_del = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/default/group/del", .{
        .body = d_group_add,
        .headers = &admin_headers,
    });
    defer dg_del.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, dg_del.body, "\"errCode\":0") != null);
    try std.testing.expectEqual(@as(i64, 0), admin_pers.countDefaultGroups(gid));

    // --- notification accounts ---
    const n_add = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"nickName\":\"SysBot\",\"faceURL\":\"face://bot\"}}", .{target});
    var n_add_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/add_notification_account", .{
        .body = n_add,
        .headers = &admin_headers,
    });
    defer n_add_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, n_add_resp.body, "\"errCode\":0") != null);
    var n_search = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/search_notification_account", .{
        .body = "{\"keyword\":\"SysBot\",\"pagination\":{\"pageNumber\":1,\"showNumber\":10}}",
        .headers = &admin_headers,
    });
    defer n_search.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, n_search.body, "\"notificationAccounts\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, n_search.body, "\"nickName\":\"SysBot\"") != null);
    const n_update = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"nickName\":\"SysBot2\"}}", .{target});
    var n_update_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/update_notification_account", .{
        .body = n_update,
        .headers = &admin_headers,
    });
    defer n_update_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, n_update_resp.body, "\"errCode\":0") != null);
    var n_search2 = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/search_notification_account", .{
        .body = "{\"keyword\":\"SysBot2\",\"pagination\":{\"pageNumber\":1,\"showNumber\":10}}",
        .headers = &admin_headers,
    });
    defer n_search2.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, n_search2.body, "\"nickName\":\"SysBot2\"") != null);

    // --- logs: search exposes logID, delete round-trips it ---
    const log_query = try std.fmt.allocPrint(arena, "{{\"keyword\":\"{s}\",\"startTime\":{d},\"endTime\":{d},\"pagination\":{{\"pageNumber\":1,\"showNumber\":10}}}}", .{ target, core.unixNowMillis() - 60_000, core.unixNowMillis() + 60_000 });
    var logs_search = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/third/logs/search", .{
        .body = log_query,
        .headers = &token_headers,
    });
    defer logs_search.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, logs_search.body, "\"logsInfos\":[") != null);
    const parsed_logs = try std.json.parseFromSlice(std.json.Value, kit, logs_search.body, .{});
    const log_id = parsed_logs.value.object.get("data").?.object.get("logsInfos").?.array.items[0].object.get("logID").?.string;
    const log_del = try std.fmt.allocPrint(arena, "{{\"logIDs\":[\"{s}\"]}}", .{log_id});
    var log_del_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/third/logs/delete", .{
        .body = log_del,
        .headers = &admin_headers,
    });
    defer log_del_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, log_del_resp.body, "\"errCode\":0") != null);
    const after = try third_mod.searchLogs(arena, target, null, null, null, 1, 10);
    try std.testing.expectEqual(@as(usize, 0), after.logs.len);

    // --- /user/update + /user/password/reset admin aliases ---
    const admin_update = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"nickname\":\"Admin Renamed\"}}", .{target});
    var au_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/update", .{
        .body = admin_update,
        .headers = &admin_headers,
    });
    defer au_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, au_resp.body, "\"errCode\":0") != null);
    try std.testing.expectEqualStrings("Admin Renamed", (try user_mod.getUser(target)).?.nickname);

    const reset_body = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"newPassword\":\"reset123\"}}", .{target});
    var reset_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/password/reset", .{
        .body = reset_body,
        .headers = &admin_headers,
    });
    defer reset_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, reset_resp.body, "\"errCode\":0") != null);
    _ = try auth_mod.loginWithPassword(target, "reset123", 1);

    // --- self-service account aliases ---
    const self = try ctx.register("adm_self");
    const self_tok = try auth_mod.loginWithPassword(self, "test1234", 1);
    const self_headers = [_]zmodu.http.Testkit.HeaderPair{.{ "token", self_tok.token }};
    const self_update = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"nickname\":\"Self Renamed\"}}", .{self});
    var su_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/update", .{
        .body = self_update,
        .headers = &self_headers,
    });
    defer su_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, su_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, su_resp.body, "\"nickname\":\"Self Renamed\"") != null);
    // --- /block/add: the audit operator comes from the token, not the body ---
    const spoof_block = try std.json.Stringify.valueAlloc(arena, .{
        .userID = target,
        .reason = "operator spoof test",
        .operatorUserID = self,
    }, .{});
    var block_spoof = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/block/add", .{
        .body = spoof_block,
        .headers = &admin_headers,
    });
    defer block_spoof.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, block_spoof.body, "\"errCode\":10005") != null);
    try std.testing.expect(!admin_mod.isBlocked(target));

    const block_ok_body = try std.json.Stringify.valueAlloc(arena, .{
        .userID = target,
        .reason = "policy",
        .operatorUserID = "admin",
    }, .{});
    var block_ok = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/block/add", .{
        .body = block_ok_body,
        .headers = &admin_headers,
    });
    defer block_ok.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, block_ok.body, "\"errCode\":0") != null);
    var block_search = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/block/search", .{
        .body = "{}",
        .headers = &admin_headers,
    });
    defer block_search.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, block_search.body, "\"operatorUserID\":\"admin\"") != null);
    const unblock_body = try std.json.Stringify.valueAlloc(arena, .{ .userID = target }, .{});
    var unblock = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/block/del", .{
        .body = unblock_body,
        .headers = &admin_headers,
    });
    defer unblock.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, unblock.body, "\"errCode\":0") != null);
    try std.testing.expect(!admin_mod.isBlocked(target));

    const self_pwd = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"currentPassword\":\"test1234\",\"newPassword\":\"self5678\"}}", .{self});
    var sp_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/password/change", .{
        .body = self_pwd,
        .headers = &self_headers,
    });
    defer sp_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, sp_resp.body, "\"errCode\":0") != null);
    _ = try auth_mod.loginWithPassword(self, "self5678", 1);
}

test "admin parity: invitation codes + IP limits + applets/latest/client-config/statistics" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const admin_mod = @import("modules/admin/service.zig");
    const config_mod = @import("modules/config/api.zig");
    const auth_mod = @import("modules/auth/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const zent_db = @import("zent_db.zig");
    const arena = ctx.arena_ptr.allocator();
    const secret = config_mod.effectiveAdminSecret(config_mod.getConfig());
    if (config_mod.isWeakJwtSecret(secret)) return;

    try admin_mod.ensureAdminSeed();
    const admin_tok = try auth_mod.loginWithPassword("admin", secret, 1);
    const victim = try ctx.register("parity_victim");
    const suffix = try std.fmt.allocPrint(arena, "{d}", .{ctx.suffix});
    const bad_ip = try std.fmt.allocPrint(arena, "203.0.{d}.7", .{@mod(ctx.suffix, 200)});
    const ok_ip = try std.fmt.allocPrint(arena, "198.51.{d}.9", .{@mod(ctx.suffix, 200)});
    const other_ip = try std.fmt.allocPrint(arena, "198.51.{d}.10", .{@mod(ctx.suffix, 200)});
    const inv_account = try std.fmt.allocPrint(arena, "inv_{s}", .{suffix});
    const platform = try std.fmt.allocPrint(arena, "parity_{s}", .{suffix});
    defer {
        if (zent_db.getDriver()) |drv| {
            _ = drv.exec("DELETE FROM ip_forbidden WHERE ip = $1", &.{.{ .string = bad_ip }}) catch {};
            _ = drv.exec("DELETE FROM user_ip_limit_login WHERE ip IN ($1, $2)", &.{ .{ .string = ok_ip }, .{ .string = other_ip } }) catch {};
            _ = drv.exec("DELETE FROM invitation_codes WHERE code = 'TESTCODE1'", &.{}) catch {};
            _ = drv.exec("DELETE FROM applets WHERE app_id = 'wx-parity-1'", &.{}) catch {};
            _ = drv.exec("DELETE FROM app_versions WHERE platform = $1", &.{.{ .string = platform }}) catch {};
            _ = drv.exec("DELETE FROM client_configs WHERE key = 'needInvitationCodeRegister'", &.{}) catch {};
            _ = drv.exec("DELETE FROM client_configs WHERE key = 'parity_probe_key'", &.{}) catch {};
        }
        _ = user_mod.deleteUser(inv_account);
    }

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const kit = kit_arena.allocator();
    const admin_headers = [_]zmodu.http.Testkit.HeaderPair{
        .{ "token", admin_tok.token },
        .{ "X-Admin-Secret", secret },
    };
    const ip_headers = struct {
        fn mk(ip: []const u8) [1]zmodu.http.Testkit.HeaderPair {
            return .{.{ "x-real-ip", ip }};
        }
    }.mk;

    // --- IP forbidden CRUD ---
    const add_ip_body = try std.fmt.allocPrint(arena, "{{\"forbiddens\":[{{\"ip\":\"{s}\",\"limitRegister\":true,\"limitLogin\":true}}]}}", .{bad_ip});
    var add_ip_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/forbidden/ip/add", .{
        .body = add_ip_body,
        .headers = &admin_headers,
    });
    defer add_ip_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_ip_resp.body, "\"errCode\":0") != null);

    const search_ip_body = try std.fmt.allocPrint(arena, "{{\"keyword\":\"{s}\"}}", .{bad_ip});
    var search_ip_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/forbidden/ip/search", .{
        .body = search_ip_body,
        .headers = &admin_headers,
    });
    defer search_ip_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, search_ip_resp.body, bad_ip) != null);
    try std.testing.expect(std.mem.indexOf(u8, search_ip_resp.body, "\"limitLogin\":true") != null);

    // Register from the forbidden IP is rejected.
    const reg_body = try std.fmt.allocPrint(arena, "{{\"platform\":1,\"user\":{{\"nickname\":\"Ip Ban\",\"account\":\"ipban_{s}\",\"password\":\"test1234\"}}}}", .{suffix});
    var reg_banned = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/register", .{
        .body = reg_body,
        .headers = &ip_headers(bad_ip),
    });
    defer reg_banned.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, reg_banned.body, "ip forbidden") != null);

    // Login from the forbidden IP is rejected too.
    const login_body = try std.fmt.allocPrint(arena, "{{\"account\":\"{s}\",\"password\":\"test1234\",\"platform\":1}}", .{victim});
    var login_banned = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/login", .{
        .body = login_body,
        .headers = &ip_headers(bad_ip),
    });
    defer login_banned.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, login_banned.body, "ip forbidden") != null);

    // --- Per-user login IP allowlist ---
    const add_limit_body = try std.fmt.allocPrint(arena, "{{\"limits\":[{{\"userID\":\"{s}\",\"ip\":\"{s}\"}}]}}", .{ victim, ok_ip });
    var add_limit_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/forbidden/user/add", .{
        .body = add_limit_body,
        .headers = &admin_headers,
    });
    defer add_limit_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_limit_resp.body, "\"errCode\":0") != null);

    var login_wrong_ip = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/login", .{
        .body = login_body,
        .headers = &ip_headers(other_ip),
    });
    defer login_wrong_ip.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, login_wrong_ip.body, "user ip forbidden") != null);

    var login_ok_ip = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/login", .{
        .body = login_body,
        .headers = &ip_headers(ok_ip),
    });
    defer login_ok_ip.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, login_ok_ip.body, "\"errCode\":0") != null);

    // --- Invitation codes: gen/add/search + register enforcement ---
    var gen_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/invitation_code/gen", .{
        .body = "{\"len\":8,\"num\":2,\"chars\":\"\"}",
        .headers = &admin_headers,
    });
    defer gen_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, gen_resp.body, "\"errCode\":0") != null);

    var search_inv_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/invitation_code/search", .{
        .body = "{\"status\":2}",
        .headers = &admin_headers,
    });
    defer search_inv_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, search_inv_resp.body, "\"total\":") != null);

    var add_inv_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/invitation_code/add", .{
        .body = "{\"codes\":[\"TESTCODE1\"]}",
        .headers = &admin_headers,
    });
    defer add_inv_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_inv_resp.body, "\"errCode\":0") != null);

    var add_inv_dup = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/invitation_code/add", .{
        .body = "{\"codes\":[\"TESTCODE1\"]}",
        .headers = &admin_headers,
    });
    defer add_inv_dup.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_inv_dup.body, "code existed") != null);

    // Turn the gate on via client-config set, then register flows.
    var set_cfg_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/client_config/set", .{
        .body = "{\"config\":{\"needInvitationCodeRegister\":\"1\"}}",
        .headers = &admin_headers,
    });
    defer set_cfg_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, set_cfg_resp.body, "\"errCode\":0") != null);

    const reg_no_code = try std.fmt.allocPrint(arena, "{{\"platform\":1,\"user\":{{\"nickname\":\"Inv User\",\"account\":\"{s}\",\"password\":\"test1234\"}}}}", .{inv_account});
    var reg_nc_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/register", .{
        .body = reg_no_code,
        .headers = &.{},
    });
    defer reg_nc_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, reg_nc_resp.body, "invitation code required") != null);

    const reg_with_code = try std.fmt.allocPrint(arena, "{{\"platform\":1,\"invitationCode\":\"TESTCODE1\",\"user\":{{\"nickname\":\"Inv User\",\"account\":\"{s}\",\"password\":\"test1234\"}}}}", .{inv_account});
    var reg_ok_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/register", .{
        .body = reg_with_code,
        .headers = &.{},
    });
    defer reg_ok_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, reg_ok_resp.body, "\"errCode\":0") != null);

    const reg_reuse = try std.fmt.allocPrint(arena, "{{\"platform\":1,\"invitationCode\":\"TESTCODE1\",\"user\":{{\"nickname\":\"Inv Two\",\"account\":\"inv2_{s}\",\"password\":\"test1234\"}}}}", .{suffix});
    var reg_reuse_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/register", .{
        .body = reg_reuse,
        .headers = &.{},
    });
    defer reg_reuse_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, reg_reuse_resp.body, "invitation code invalid or used") != null);
    _ = user_mod.deleteUser(try std.fmt.allocPrint(arena, "inv2_{s}", .{suffix}));

    // Code now shows as used by the registered account; gate back off.
    var search_used_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/invitation_code/search", .{
        .body = "{\"status\":1,\"keyword\":\"TESTCODE1\"}",
        .headers = &admin_headers,
    });
    defer search_used_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, search_used_resp.body, "TESTCODE1") != null);
    try std.testing.expect(std.mem.indexOf(u8, search_used_resp.body, inv_account) != null);

    var set_off_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/client_config/set", .{
        .body = "{\"config\":{\"needInvitationCodeRegister\":\"0\"}}",
        .headers = &admin_headers,
    });
    defer set_off_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, set_off_resp.body, "\"errCode\":0") != null);

    // client_config get now carries the KV map (and keeps the legacy field).
    var get_cfg_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/client_config/get", .{
        .body = "{}",
        .headers = &admin_headers,
    });
    defer get_cfg_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, get_cfg_resp.body, "\"version\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, get_cfg_resp.body, "needInvitationCodeRegister") != null);
    try std.testing.expect(std.mem.indexOf(u8, get_cfg_resp.body, "allow_register") == null);

    // --- Applet CRUD (partial update preserves untouched fields) ---
    const app_name = try std.fmt.allocPrint(arena, "Applet {s}", .{suffix});
    const add_app_body = try std.fmt.allocPrint(arena, "{{\"name\":\"{s}\",\"appID\":\"wx-parity-1\",\"url\":\"https://app.test\",\"md5\":\"abc123\",\"size\":12345,\"version\":\"1.2.3\",\"priority\":2,\"status\":1}}", .{app_name});
    var add_app_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/applet/add", .{
        .body = add_app_body,
        .headers = &admin_headers,
    });
    defer add_app_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_app_resp.body, "\"errCode\":0") != null);

    const search_app_body = try std.fmt.allocPrint(arena, "{{\"keyword\":\"wx-parity-1\"}}", .{});
    var search_app_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/applet/search", .{
        .body = search_app_body,
        .headers = &admin_headers,
    });
    defer search_app_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, search_app_resp.body, "wx-parity-1") != null);
    const parsed_app = try std.json.parseFromSlice(std.json.Value, kit, search_app_resp.body, .{});
    const applet_id = parsed_app.value.object.get("data").?.object.get("applets").?.array.items[0].object.get("id").?.string;

    const upd_app_body = try std.fmt.allocPrint(arena, "{{\"id\":\"{s}\",\"name\":\"Renamed\"}}", .{applet_id});
    var upd_app_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/applet/update", .{
        .body = upd_app_body,
        .headers = &admin_headers,
    });
    defer upd_app_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, upd_app_resp.body, "\"errCode\":0") != null);

    var search_app2_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/applet/search", .{
        .body = search_app_body,
        .headers = &admin_headers,
    });
    defer search_app2_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, search_app2_resp.body, "Renamed") != null);
    try std.testing.expect(std.mem.indexOf(u8, search_app2_resp.body, "wx-parity-1") != null);

    const del_app_body = try std.fmt.allocPrint(arena, "{{\"appletIds\":[\"{s}\"]}}", .{applet_id});
    var del_app_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/applet/del", .{
        .body = del_app_body,
        .headers = &admin_headers,
    });
    defer del_app_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, del_app_resp.body, "\"errCode\":0") != null);

    // --- Latest application version (latest flag wins, then newest id) ---
    const v1_body = try std.fmt.allocPrint(arena, "{{\"platform\":\"{s}\",\"version\":\"1.0.0\",\"url\":\"https://x/1\",\"latest\":true}}", .{platform});
    var v1_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/application/add_version", .{
        .body = v1_body,
        .headers = &admin_headers,
    });
    defer v1_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, v1_resp.body, "\"errCode\":0") != null);
    const v2_body = try std.fmt.allocPrint(arena, "{{\"platform\":\"{s}\",\"version\":\"2.0.0\",\"url\":\"https://x/2\",\"latest\":false}}", .{platform});
    var v2_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/application/add_version", .{
        .body = v2_body,
        .headers = &admin_headers,
    });
    defer v2_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, v2_resp.body, "\"errCode\":0") != null);

    const latest_body = try std.fmt.allocPrint(arena, "{{\"platform\":\"{s}\",\"version\":\"1.0.0\"}}", .{platform});
    var latest_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/application/latest_version", .{
        .body = latest_body,
        .headers = &admin_headers,
    });
    defer latest_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, latest_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, latest_resp.body, "1.0.0") != null);

    // --- Statistics (chat admin shapes) ---
    var new_count_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/statistic/new_user_count", .{
        .body = "{\"start\":0,\"end\":0}",
        .headers = &admin_headers,
    });
    defer new_count_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, new_count_resp.body, "\"total\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, new_count_resp.body, "\"date_count\":{") != null);

    var login_count_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/statistic/login_user_count", .{
        .body = "{\"start\":0,\"end\":0}",
        .headers = &admin_headers,
    });
    defer login_count_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, login_count_resp.body, "\"loginCount\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, login_count_resp.body, "\"unloginCount\":") != null);
}

test "admin accounts: super-admin CRUD + secondary admin login + add_user" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const admin_mod = @import("modules/admin/service.zig");
    const config_mod = @import("modules/config/api.zig");
    const auth_mod = @import("modules/auth/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const zent_db = @import("zent_db.zig");
    const arena = ctx.arena_ptr.allocator();
    const secret = config_mod.effectiveAdminSecret(config_mod.getConfig());
    if (config_mod.isWeakJwtSecret(secret)) return;

    try admin_mod.ensureAdminSeed();
    const admin_tok = try auth_mod.loginWithPassword("admin", secret, 1);

    const sec_account = try std.fmt.allocPrint(arena, "secadmin_{d}", .{ctx.suffix});
    const added_account = try std.fmt.allocPrint(arena, "added_{d}", .{ctx.suffix});
    var sec_user_id: ?[]const u8 = null;
    defer {
        if (zent_db.getDriver()) |drv| {
            _ = drv.exec("DELETE FROM admin_accounts WHERE account = $1", &.{.{ .string = sec_account }}) catch {};
        }
        if (sec_user_id) |uid| _ = user_mod.deleteUser(uid);
        _ = user_mod.deleteUser(added_account);
    }

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const kit = kit_arena.allocator();
    const admin_headers = [_]zmodu.http.Testkit.HeaderPair{
        .{ "token", admin_tok.token },
        .{ "X-Admin-Secret", secret },
    };

    // Non-super admin cannot add admins.
    const plain = try ctx.register("plain_user");
    const plain_tok = try auth_mod.loginWithPassword(plain, "test1234", 1);
    const add_body0 = try std.fmt.allocPrint(arena, "{{\"account\":\"{s}\",\"password\":\"sec-pass-1\",\"nickname\":\"Second\"}}", .{sec_account});
    var add_nope = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/add_admin", .{
        .body = add_body0,
        .headers = &.{ .{ "token", plain_tok.token }, .{ "X-Admin-Secret", secret } },
    });
    defer add_nope.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_nope.body, "\"errCode\":0") == null);

    // Super admin adds a secondary admin (level 80), duplicate rejected.
    var add_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/add_admin", .{
        .body = add_body0,
        .headers = &admin_headers,
    });
    defer add_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_resp.body, "\"errCode\":0") != null);

    var add_dup = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/add_admin", .{
        .body = add_body0,
        .headers = &admin_headers,
    });
    defer add_dup.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_dup.body, "registered") != null);

    // Search shows the secondary admin at level 80 without credential material.
    var search_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/search", .{
        .body = "{}",
        .headers = &admin_headers,
    });
    defer search_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, search_resp.body, sec_account) != null);
    try std.testing.expect(std.mem.indexOf(u8, search_resp.body, "\"level\":80") != null);
    try std.testing.expect(std.mem.indexOf(u8, search_resp.body, "sec-pass-1") == null);
    const parsed_search = try std.json.parseFromSlice(std.json.Value, kit, search_resp.body, .{});
    const accounts = parsed_search.value.object.get("data").?.object.get("adminAccounts").?.array;
    for (accounts.items) |item| {
        if (std.mem.eql(u8, item.object.get("account").?.string, sec_account)) {
            // Dupe into the ctx arena: the parsed JSON lives in kit_arena,
            // which is torn down before this test's cleanup defer runs.
            sec_user_id = try arena.dupe(u8, item.object.get("userID").?.string);
        }
    }
    try std.testing.expect(sec_user_id != null);

    // Secondary admin logs in via /admin/login (public, own password).
    const sec_uid = sec_user_id.?;
    const login_body = try std.fmt.allocPrint(arena, "{{\"account\":\"{s}\",\"password\":\"sec-pass-1\"}}", .{sec_account});
    var sec_login = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/admin/login", .{
        .body = login_body,
        .headers = &.{},
    });
    defer sec_login.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, sec_login.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, sec_login.body, "\"level\":80") != null);
    const parsed_login = try std.json.parseFromSlice(std.json.Value, kit, sec_login.body, .{});
    const sec_tok_str = parsed_login.value.object.get("data").?.object.get("adminToken").?.string;
    const sec_headers = [_]zmodu.http.Testkit.HeaderPair{
        .{ "token", sec_tok_str },
        .{ "X-Admin-Secret", secret },
    };

    // Secondary admin passes the normal admin gate but is not super.
    var allow_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/allow_register/get", .{
        .body = "{}",
        .headers = &sec_headers,
    });
    defer allow_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, allow_resp.body, "\"errCode\":0") != null);

    var add_by_sec = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/add_admin", .{
        .body = "{\"account\":\"third_admin\",\"password\":\"third-pass-1\"}",
        .headers = &sec_headers,
    });
    defer add_by_sec.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_by_sec.body, "\"errCode\":0") == null);

    // Self info + nickname update; self-promotion to level 100 is refused.
    var info_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/info", .{
        .body = "{}",
        .headers = &sec_headers,
    });
    defer info_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, info_resp.body, sec_account) != null);
    try std.testing.expect(std.mem.indexOf(u8, info_resp.body, "\"level\":80") != null);

    var upd_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/update", .{
        .body = "{\"nickname\":\"Second v2\"}",
        .headers = &sec_headers,
    });
    defer upd_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, upd_resp.body, "Second v2") != null);

    var promote_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/update", .{
        .body = "{\"level\":100}",
        .headers = &sec_headers,
    });
    defer promote_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, promote_resp.body, "\"errCode\":0") == null);

    // Password change requires the current password.
    const bad_cp_body = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"currentPassword\":\"wrong\",\"newPassword\":\"sec-pass-2\"}}", .{sec_uid});
    var bad_cp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/change_password", .{
        .body = bad_cp_body,
        .headers = &sec_headers,
    });
    defer bad_cp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, bad_cp.body, "password error") != null);

    const ok_cp_body = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"currentPassword\":\"sec-pass-1\",\"newPassword\":\"sec-pass-2\"}}", .{sec_uid});
    var ok_cp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/change_password", .{
        .body = ok_cp_body,
        .headers = &sec_headers,
    });
    defer ok_cp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, ok_cp.body, "\"errCode\":0") != null);

    var old_login = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/admin/login", .{
        .body = login_body,
        .headers = &.{},
    });
    defer old_login.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, old_login.body, "\"errCode\":0") == null);

    // add_user provisions a normal IM account from the panel.
    const add_user_body = try std.fmt.allocPrint(arena, "{{\"user\":{{\"nickname\":\"Panel User\",\"account\":\"{s}\",\"password\":\"test1234\"}}}}", .{added_account});
    var add_user_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/add_user", .{
        .body = add_user_body,
        .headers = &admin_headers,
    });
    defer add_user_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, add_user_resp.body, "\"errCode\":0") != null);
    try std.testing.expect((try user_mod.getUser(added_account)) != null);
    _ = auth_mod.loginWithPassword(added_account, "test1234", 1) catch return error.TestUnexpectedResult;

    // Deleting the super admin itself is refused; deleting the secondary
    // admin demotes (IM account survives with app_manager_level 0).
    var del_super = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/del_admin", .{
        .body = "{\"userIDs\":[\"admin\"]}",
        .headers = &admin_headers,
    });
    defer del_super.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, del_super.body, "superAdminID") != null);

    const del_body = try std.fmt.allocPrint(arena, "{{\"userIDs\":[\"{s}\"]}}", .{sec_uid});
    var del_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/del_admin", .{
        .body = del_body,
        .headers = &admin_headers,
    });
    defer del_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, del_resp.body, "\"errCode\":0") != null);

    var search2_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/search", .{
        .body = "{}",
        .headers = &admin_headers,
    });
    defer search2_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, search2_resp.body, sec_account) == null);
    const demoted = (try user_mod.getUser(sec_uid)).?;
    try std.testing.expectEqual(@as(i16, 0), demoted.app_manager_level);
}

test "admin import + config center: json/xlsx/template + /config/*" {
    const allocator = std.testing.allocator;
    var ictx = IntegrationCtx.init(allocator) orelse return;
    defer ictx.deinit();

    const admin_mod = @import("modules/admin/service.zig");
    const config_mod = @import("modules/config/api.zig");
    const auth_mod = @import("modules/auth/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const zent_db = @import("zent_db.zig");
    const xlsx = @import("modules/gateway/handlers/xlsx.zig");
    const arena = ictx.arena_ptr.allocator();
    const secret = config_mod.effectiveAdminSecret(config_mod.getConfig());
    if (config_mod.isWeakJwtSecret(secret)) return;

    try admin_mod.ensureAdminSeed();
    const admin_tok = try auth_mod.loginWithPassword("admin", secret, 1);
    const suffix = try std.fmt.allocPrint(arena, "{d}", .{ictx.suffix});
    const json_uid = try std.fmt.allocPrint(arena, "impjson_{s}", .{suffix});
    const xlsx_uid = try std.fmt.allocPrint(arena, "impxlsx_{s}", .{suffix});
    const bad_uid = try std.fmt.allocPrint(arena, "impbad_{s}", .{suffix});
    defer {
        _ = user_mod.deleteUser(json_uid);
        _ = user_mod.deleteUser(xlsx_uid);
        _ = user_mod.deleteUser(bad_uid);
        if (zent_db.getDriver()) |drv| {
            _ = drv.exec("DELETE FROM config_documents WHERE name IN ('gateway', 'log')", &.{}) catch {};
            _ = drv.exec("DELETE FROM client_configs WHERE key = 'config_manager_enabled'", &.{}) catch {};
        }
    }

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const kit = kit_arena.allocator();
    const admin_headers = [_]zmodu.http.Testkit.HeaderPair{
        .{ "token", admin_tok.token },
        .{ "X-Admin-Secret", secret },
    };

    // --- JSON import: creates loginable accounts; empty list rejected ---
    const json_body = try std.fmt.allocPrint(arena, "{{\"users\":[{{\"userID\":\"{s}\",\"nickname\":\"Json Import\",\"areaCode\":\"+86\",\"phoneNumber\":\"13800000000\",\"account\":\"{s}\",\"password\":\"test1234\"}}]}}", .{ json_uid, json_uid });
    var json_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/import/json", .{
        .body = json_body,
        .headers = &admin_headers,
    });
    defer json_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, json_resp.body, "\"errCode\":0") != null);
    try std.testing.expect((try user_mod.getUser(json_uid)) != null);
    _ = try auth_mod.loginWithPassword(json_uid, "test1234", 1);

    var empty_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/import/json", .{
        .body = "{\"users\":[]}",
        .headers = &admin_headers,
    });
    defer empty_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, empty_resp.body, "users is empty") != null);

    // --- XLSX import via multipart "data" file part ---
    const headers = [_][]const u8{ "nickname", "face_url", "birth", "gender", "area_code", "phone_number", "email", "account", "password", "user_id" };
    const xrow = [_][]const u8{ "Xlsx Import", "", "2006-01-05", "1", "+86", "13800000001", "", xlsx_uid, "xlsxpass1", xlsx_uid };
    const xbytes = try xlsx.buildWorkbook(arena, &.{ &headers, &xrow });
    var xbody: std.Io.Writer.Allocating = try .initCapacity(arena, xbytes.len + 256);
    try xbody.writer.writeAll("--zim-boundary\r\nContent-Disposition: form-data; name=\"data\"; filename=\"users.xlsx\"\r\nContent-Type: application/octet-stream\r\n\r\n");
    try xbody.writer.writeAll(xbytes);
    try xbody.writer.writeAll("\r\n--zim-boundary--\r\n");
    const xlsx_headers = [_]zmodu.http.Testkit.HeaderPair{
        .{ "token", admin_tok.token },
        .{ "X-Admin-Secret", secret },
        .{ "content-type", "multipart/form-data; boundary=zim-boundary" },
    };
    var xlsx_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/import/xlsx", .{
        .body = xbody.written(),
        .headers = &xlsx_headers,
    });
    defer xlsx_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, xlsx_resp.body, "\"errCode\":0") != null);
    const xuser = (try user_mod.getUser(xlsx_uid)).?;
    try std.testing.expectEqualStrings("Xlsx Import", xuser.nickname);
    // xlsx2user stores MD5(password) verbatim — login with plaintext works
    // because zim verify treats 32-hex stored hashes as panel MD5 digests…
    // (createUser path stores PBKDF2 of the MD5 digest instead: verify the
    // stored hash is a 32-hex digest and the account exists.)
    try std.testing.expectEqual(@as(usize, 32), xuser.password_hash.len);

    // Validation: missing area_code -> Go's exact error message.
    const brow = [_][]const u8{ "Bad Row", "", "", "1", "", "13800000002", "", bad_uid, "badpass1", bad_uid };
    const bbytes = try xlsx.buildWorkbook(arena, &.{ &headers, &brow });
    var bbody: std.Io.Writer.Allocating = try .initCapacity(arena, bbytes.len + 256);
    try bbody.writer.writeAll("--zim-boundary\r\nContent-Disposition: form-data; name=\"data\"; filename=\"bad.xlsx\"\r\nContent-Type: application/octet-stream\r\n\r\n");
    try bbody.writer.writeAll(bbytes);
    try bbody.writer.writeAll("\r\n--zim-boundary--\r\n");
    var bad_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/user/import/xlsx", .{
        .body = bbody.written(),
        .headers = &xlsx_headers,
    });
    defer bad_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, bad_resp.body, "areaCode or phoneNumber is empty") != null);
    try std.testing.expect((try user_mod.getUser(bad_uid)) == null);

    // --- Template download (public GET) parses back to the example row ---
    var tpl_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .GET, "/user/import/xlsx", .{
        .body = "",
        .headers = &.{},
    });
    defer tpl_resp.deinit(kit);
    try std.testing.expect(tpl_resp.body.len > 4 and tpl_resp.body[0] == 'P' and tpl_resp.body[1] == 'K');
    const tpl_rows = try xlsx.parseUserSheet(arena, tpl_resp.body);
    defer xlsx.freeUserRows(arena, tpl_rows);
    try std.testing.expectEqual(@as(usize, 1), tpl_rows.len);
    try std.testing.expectEqualStrings("testuser01", tpl_rows[0].account);

    // --- Config center ---
    var list_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/get_config_list", .{
        .body = "{}",
        .headers = &admin_headers,
    });
    defer list_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, list_resp.body, "\"database\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, list_resp.body, "\"configNames\"") != null);

    // Disabled by default: set_config rejected (Go etcd-off parity).
    var set_disabled = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/set_config", .{
        .body = "{\"configName\":\"gateway\",\"data\":\"{\\\"http_port\\\":10099}\"}",
        .headers = &admin_headers,
    });
    defer set_disabled.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, set_disabled.body, "\"errCode\":0") == null);

    var get_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/get_config", .{
        .body = "{\"configName\":\"database\"}",
        .headers = &admin_headers,
    });
    defer get_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, get_resp.body, "host") != null);

    var unknown_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/get_config", .{
        .body = "{\"configName\":\"nope.yml\"}",
        .headers = &admin_headers,
    });
    defer unknown_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, unknown_resp.body, "config name not found") != null);

    var enable_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/set_enable_config_manager", .{
        .body = "{\"enable\":true}",
        .headers = &admin_headers,
    });
    defer enable_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, enable_resp.body, "\"errCode\":0") != null);

    var set_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/set_config", .{
        .body = "{\"configName\":\"gateway\",\"data\":\"{\\\"http_port\\\":10099}\"}",
        .headers = &admin_headers,
    });
    defer set_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, set_resp.body, "\"errCode\":0") != null);

    var get2_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/get_config", .{
        .body = "{\"configName\":\"gateway\"}",
        .headers = &admin_headers,
    });
    defer get2_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, get2_resp.body, "10099") != null);

    // Batch set validates all-or-nothing.
    var batch_bad = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/set_configs", .{
        .body = "{\"configs\":[{\"configName\":\"log\",\"data\":\"{\\\"file\\\":\\\"/tmp/x.log\\\"}\"},{\"configName\":\"nope\",\"data\":\"{}\"}]}",
        .headers = &admin_headers,
    });
    defer batch_bad.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, batch_bad.body, "\"errCode\":0") == null);
    try std.testing.expect(zent_db.getDriver() != null and admin_mod.getConfigDocument("log") == null);

    // Reset one section -> back to live config.yaml serialization.
    var reset_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/reset_config", .{
        .body = "{\"configName\":\"gateway\"}",
        .headers = &admin_headers,
    });
    defer reset_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, reset_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(admin_mod.getConfigDocument("gateway") == null);

    var en_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/config/get_enable_config_manager", .{
        .body = "{}",
        .headers = &admin_headers,
    });
    defer en_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, en_resp.body, "\"enable\":true") != null);

    // Panel restart button: reload-only in zim (no etcd signal), admin-gated.
    var restart_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/restart", .{
        .body = "{}",
        .headers = &admin_headers,
    });
    defer restart_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, restart_resp.body, "\"errCode\":0") != null);

    // Phase 121: the admin token alone passes the gate; no token is rejected.
    var restart_nope = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/restart", .{
        .body = "{}",
        .headers = &.{},
    });
    defer restart_nope.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, restart_nope.body, "\"errCode\":0") == null);
}

test "admin: app versions latest exclusivity + default lists persistence" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const admin_pers = @import("modules/admin/persistence.zig");
    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) return;
    const arena = ctx.arena_ptr.allocator();
    const platform = try std.fmt.allocPrint(arena, "persist_{d}", .{ctx.suffix});
    defer {
        if (zent_db.getDriver()) |drv| {
            _ = drv.exec("DELETE FROM app_versions WHERE platform = $1", &.{.{ .string = platform }}) catch {};
            _ = drv.exec("DELETE FROM default_users WHERE user_id LIKE 'persist_u_%'", &.{}) catch {};
            _ = drv.exec("DELETE FROM default_groups WHERE group_id LIKE 'persist_g_%'", &.{}) catch {};
            _ = drv.exec("DELETE FROM notification_accounts WHERE user_id LIKE 'persist_n_%'", &.{}) catch {};
        }
    }

    const first = try admin_pers.addAppVersion(platform, "1.0.0", "u1", "d1", true, true, false);
    const second = try admin_pers.addAppVersion(platform, "1.1.0", "u2", "d2", false, true, true);
    const rows = try admin_pers.listAppVersions(arena, &.{platform}, 0, 10);
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    for (rows) |r| {
        if (std.mem.eql(u8, r.id, first)) try std.testing.expect(!r.is_latest);
        if (std.mem.eql(u8, r.id, second)) try std.testing.expect(r.is_latest);
    }
    try std.testing.expect(try admin_pers.updateAppVersion(second, platform, "1.2.0", "u3", "d3", false, true, false));
    const updated = try admin_pers.listAppVersions(arena, &.{platform}, 0, 10);
    for (updated) |r| {
        if (std.mem.eql(u8, r.id, second)) try std.testing.expectEqualStrings("1.2.0", r.version_str);
    }
    try admin_pers.deleteAppVersions(&.{ first, second });
    try std.testing.expectEqual(@as(i64, 0), admin_pers.countAppVersions(&.{platform}));

    try admin_pers.addDefaultUsers(&.{ "persist_u_a", "persist_u_b" });
    try std.testing.expectEqual(@as(i64, 2), admin_pers.countDefaultUsers("persist_u_"));
    try admin_pers.removeDefaultUsers(&.{"persist_u_a"});
    try std.testing.expectEqual(@as(i64, 1), admin_pers.countDefaultUsers("persist_u_"));
    try admin_pers.removeDefaultUsers(&.{"persist_u_b"});

    try admin_pers.addDefaultGroups(&.{"persist_g_a"});
    try std.testing.expectEqual(@as(i64, 1), admin_pers.countDefaultGroups("persist_g_a"));
    try admin_pers.removeDefaultGroups(&.{"persist_g_a"});
    try std.testing.expectEqual(@as(i64, 0), admin_pers.countDefaultGroups("persist_g_a"));

    try admin_pers.addNotificationAccount("persist_n_a", "Bot", "face");
    try std.testing.expectEqual(@as(i64, 1), admin_pers.countNotificationAccounts("persist_n_a"));
    try std.testing.expect(try admin_pers.updateNotificationAccount("persist_n_a", "Bot2", null));
    const accounts = try admin_pers.listNotificationAccounts(arena, "persist_n_a", 0, 10);
    try std.testing.expectEqual(@as(usize, 1), accounts.len);
    try std.testing.expectEqualStrings("Bot2", accounts[0].nickname);
    if (zent_db.getDriver()) |drv| {
        _ = try drv.exec("DELETE FROM notification_accounts WHERE user_id = $1", &.{.{ .string = "persist_n_a" }});
    }
}

// ============================================================
// Phase 90: BeforeSendMsg webhook callback — response contract
// parser (allow / reject / modify) + send-path integration
// ============================================================
test "webhook: generic After callback matrix names" {
    const wh = @import("modules/third/webhook/webhook.zig");
    const single = wh.afterEventName(.{ .type = .message_sent, .source_module = "test", .target_module = null, .payload = "{\"session_type\":1}", .timestamp = 0 });
    const group = wh.afterEventName(.{ .type = .message_sent, .source_module = "test", .target_module = null, .payload = "{\"session_type\":2}", .timestamp = 0 });
    try std.testing.expectEqualStrings("after_send_single_msg", single);
    try std.testing.expectEqualStrings("after_send_group_msg", group);
    try std.testing.expectEqualStrings("after_add_friend", wh.afterEventName(.{ .type = .friend_accepted, .source_module = "test", .target_module = null, .payload = "{}", .timestamp = 0 }));
    try std.testing.expectEqualStrings("after_dismiss_group", wh.afterEventName(.{ .type = .group_deleted, .source_module = "test", .target_module = null, .payload = "{}", .timestamp = 0 }));
}

test "webhook: parseWebhookResponse contract" {
    const allocator = std.testing.allocator;
    const service_mod = @import("modules/message/service.zig");

    // allow
    const a = try service_mod.parseWebhookResponse(allocator, "{\"errCode\":0}");
    try std.testing.expect(a == .allow);
    const empty = try service_mod.parseWebhookResponse(allocator, "{}");
    try std.testing.expect(empty == .allow);

    // reject (errCode non-zero, both int and float forms)
    const r = try service_mod.parseWebhookResponse(allocator, "{\"errCode\":403,\"errMsg\":\"banned word\"}");
    try std.testing.expect(r == .reject);
    const rf = try service_mod.parseWebhookResponse(allocator, "{\"errCode\":403.0}");
    try std.testing.expect(rf == .reject);

    // modify (content string replaces the message body)
    const m = try service_mod.parseWebhookResponse(allocator, "{\"errCode\":0,\"content\":\"cleaned\"}");
    try std.testing.expect(m == .modify);
    defer allocator.free(m.modify);
    try std.testing.expectEqualStrings("cleaned", m.modify);

    // malformed body → InvalidJson (caller treats as allow)
    try std.testing.expectError(error.InvalidJson, service_mod.parseWebhookResponse(allocator, "not json"));
}

test "config: ${ENV} expansion is strict for required variables" {
    const allocator = std.testing.allocator;
    const config_service = @import("modules/config/service.zig");

    var env = std.process.Environ.Map.init(allocator);
    defer env.deinit();
    try env.put("ZIM_TEST_DB_PASS", "s3cret");

    const expanded = try config_service.expandEnv(
        allocator,
        "password: ${ZIM_TEST_DB_PASS}\noptional: ${?ZIM_TEST_MISSING}\n",
        &env,
    );
    defer allocator.free(expanded);
    try std.testing.expectEqualStrings("password: s3cret\noptional: \n", expanded);

    // A required variable that is unset must fail startup instead of silently
    // shipping a default secret.
    try std.testing.expectError(
        error.MissingEnvironmentVariable,
        config_service.expandEnv(allocator, "password: ${ZIM_TEST_MISSING}\n", &env),
    );
}

test "crontask: instance lease is exclusive and recoverable" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const db_mod = @import("modules/db_postgres/service.zig");
    const crontask_pers = @import("modules/crontask/persistence.zig");
    var pers = crontask_pers.CrontaskPersistence.init(db_mod.getClient());
    const name = "test-instance-lease";

    try std.testing.expect(pers.acquireLease(name, "owner-a"));
    // A live lease cannot be stolen.
    try std.testing.expect(!pers.acquireLease(name, "owner-b"));

    // A crashed owner stops renewing; after expiry another instance takes over.
    _ = try db_mod.getClient().execParams(
        "UPDATE zim_leases SET expires_at = NOW() - INTERVAL '1 minute' WHERE name = $1",
        &.{.{ .string = name }},
    );
    try std.testing.expect(pers.acquireLease(name, "owner-b"));

    _ = try db_mod.getClient().execParams("DELETE FROM zim_leases WHERE name = $1", &.{.{ .string = name }});
}

// ============================================================
// Organization: department tree + membership CRUD (Phase 94)
// create tree → add member → move member → sort → delete → verify
// ============================================================
test "organization: department tree + member CRUD lifecycle" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const org_mod = @import("modules/organization/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const arena = ctx.arena_ptr.allocator();

    const a = try ctx.register("org_a");
    const b = try ctx.register("org_b");

    // Organization settings round-trip
    const org_name = try std.fmt.allocPrint(arena, "Org {d}", .{ctx.suffix});
    try org_mod.setOrganization(.{
        .logo_url = "https://example.com/logo.png",
        .name = org_name,
        .homepage = "https://example.com",
        .introduction = "integration test org",
    });
    const org = (try org_mod.getOrganization()).?;
    try std.testing.expectEqualStrings(org_name, org.name);
    try std.testing.expectEqualStrings("https://example.com/logo.png", org.logo_url);

    // Department tree: parent → (child_a, child_b)
    const parent_name = try std.fmt.allocPrint(arena, "Engineering {d}", .{ctx.suffix});
    const parent_id = try org_mod.createDepartment(.{ .name = parent_name });
    const child_a_id = try org_mod.createDepartment(.{ .name = "Platform", .parent_department_id = parent_id });
    const child_b_id = try org_mod.createDepartment(.{ .name = "Mobile", .parent_department_id = parent_id });

    const parent = (try org_mod.getDepartment(arena, parent_id)).?;
    try std.testing.expectEqualStrings("", parent.parent_department_id);
    try std.testing.expectEqual(@as(i32, 2), parent.sub_department_num);

    var found_a = false;
    var found_b = false;
    const all = try org_mod.getAllDepartments(arena);
    for (all) |d| {
        if (std.mem.eql(u8, d.department_id, child_a_id)) found_a = true;
        if (std.mem.eql(u8, d.department_id, child_b_id)) found_b = true;
    }
    try std.testing.expect(found_a and found_b);

    // Members: a in parent, b in child_a
    try org_mod.addDepartmentMember(.{ .user_id = a, .department_id = parent_id, .position = "Manager" });
    try org_mod.addDepartmentMember(.{ .user_id = b, .department_id = child_a_id, .position = "Engineer" });
    const parent_members = try org_mod.getDepartmentMembers(arena, parent_id);
    try std.testing.expectEqual(@as(usize, 1), parent_members.len);
    try std.testing.expectEqualStrings(a, parent_members[0].user_id);
    try std.testing.expectEqualStrings("Manager", parent_members[0].position);

    // Membership-aware list groups multiple departments under one user
    const org_users = try org_mod.getOrganizationUsers(arena, null, &.{ a, b });
    var a_memberships: usize = 0;
    var b_memberships: usize = 0;
    for (org_users) |row| {
        if (std.mem.eql(u8, row.user_id, a) and row.department_id.len > 0) a_memberships += 1;
        if (std.mem.eql(u8, row.user_id, b) and row.department_id.len > 0) b_memberships += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), a_memberships);
    try std.testing.expectEqual(@as(usize, 1), b_memberships);

    // Move a from parent → child_b (atomic delete + upsert)
    try org_mod.moveDepartmentMember(.{
        .user_id = a,
        .current_department_id = parent_id,
        .department_id = child_b_id,
        .position = "Lead",
    });
    const parent_after_move = try org_mod.getDepartmentMembers(arena, parent_id);
    try std.testing.expectEqual(@as(usize, 0), parent_after_move.len);
    const child_b_members = try org_mod.getDepartmentMembers(arena, child_b_id);
    try std.testing.expectEqual(@as(usize, 1), child_b_members.len);
    try std.testing.expectEqualStrings("Lead", child_b_members[0].position);

    // In-place membership update keeps the row and updates metadata
    try org_mod.updateDepartmentMember(.{
        .user_id = a,
        .department_id = child_b_id,
        .position = "Staff Engineer",
        .station = "Remote",
    });
    const updated_members = try org_mod.getDepartmentMembers(arena, child_b_id);
    try std.testing.expectEqualStrings("Staff Engineer", updated_members[0].position);
    try std.testing.expectEqualStrings("Remote", updated_members[0].station);

    // Sort siblings: move child_b before child_a
    try org_mod.sortDepartment(child_b_id, child_a_id);
    const children = try org_mod.getSubDepartments(arena, parent_id);
    try std.testing.expectEqual(@as(usize, 2), children.len);
    try std.testing.expectEqualStrings(child_b_id, children[0].department_id);
    try std.testing.expectEqual(@as(i32, 0), children[0].order);
    try std.testing.expectEqual(@as(i32, 1), children[1].order);

    // Rename a department
    try std.testing.expect(try org_mod.updateDepartment(.{
        .department_id = child_a_id,
        .name = "Client",
    }));
    const renamed = (try org_mod.getDepartment(arena, child_a_id)).?;
    try std.testing.expectEqualStrings("Client", renamed.name);

    // Delete the parent subtree (parent + 2 children)
    const deleted = try org_mod.deleteDepartments(&.{parent_id});
    try std.testing.expectEqual(@as(usize, 3), deleted);
    try std.testing.expect((try org_mod.getDepartment(arena, parent_id)) == null);
    try std.testing.expect((try org_mod.getDepartment(arena, child_a_id)) == null);
    try std.testing.expect((try org_mod.getDepartment(arena, child_b_id)) == null);
    const orphan_members = try org_mod.getDepartmentMembers(arena, child_b_id);
    try std.testing.expectEqual(@as(usize, 0), orphan_members.len);

    // Deleting a department never deletes the user accounts
    try std.testing.expect((try user_mod.getUser(a)) != null);
    try std.testing.expect((try user_mod.getUser(b)) != null);
}

// ============================================================
// Organization: admin HTTP surface (routes + camelCase shapes)
// ============================================================
test "organization: admin CRUD HTTP contract" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const auth_mod = @import("modules/auth/api.zig");
    const org_mod = @import("modules/organization/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const a = try ctx.register("och_a");
    const tok = try auth_mod.loginWithPassword(a, "test1234", 1);
    const arena = ctx.arena_ptr.allocator();
    const suffix = try std.fmt.allocPrint(arena, "{d}", .{ctx.suffix});

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const mk = struct {
        fn hdr(t: []const u8) zmodu.http.Testkit.HeaderPair {
            return .{ "token", t };
        }
    }.hdr;

    // /organization/set + /organization/get
    const set_body = try std.fmt.allocPrint(arena, "{{\"name\":\"HTTP Org {s}\",\"logoURL\":\"logo\",\"homepage\":\"home\",\"introduction\":\"intro\"}}", .{suffix});
    var set_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/set", .{
        .body = set_body,
        .headers = &.{mk(tok.token)},
    });
    defer set_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, set_resp.body, "\"errCode\":0") != null);

    var get_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/get", .{
        .body = "{}",
        .headers = &.{mk(tok.token)},
    });
    defer get_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, get_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, get_resp.body, "\"logoURL\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, get_resp.body, "logo_url") == null);

    // /organization/department/add
    const dept_name = try std.fmt.allocPrint(arena, "HTTP Dept {s}", .{suffix});
    const add_body = try std.fmt.allocPrint(arena, "{{\"name\":\"{s}\",\"parentDepartmentID\":\"\"}}", .{dept_name});
    var add_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/add", .{
        .body = add_body,
        .headers = &.{mk(tok.token)},
    });
    defer add_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, add_resp.body, "\"errCode\":0") != null);
    const parsed_add = try std.json.parseFromSlice(std.json.Value, kit_arena.allocator(), add_resp.body, .{});
    const dept_id = parsed_add.value.object.get("data").?.object.get("departmentID").?.string;

    // /organization/department/update + /organization/department/sort
    const rename_body = try std.fmt.allocPrint(arena, "{{\"departmentID\":\"{s}\",\"name\":\"HTTP Dept renamed\"}}", .{dept_id});
    var rename_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/update", .{
        .body = rename_body,
        .headers = &.{mk(tok.token)},
    });
    defer rename_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, rename_resp.body, "\"errCode\":0") != null);

    const sort_body = try std.fmt.allocPrint(arena, "{{\"departmentID\":\"{s}\",\"nextDepartmentID\":\"\"}}", .{dept_id});
    var sort_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/sort", .{
        .body = sort_body,
        .headers = &.{mk(tok.token)},
    });
    defer sort_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, sort_resp.body, "\"errCode\":0") != null);

    // /organization/department/expand without a department (initial table view)
    var all_expand_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/expand", .{
        .body = "{}",
        .headers = &.{mk(tok.token)},
    });
    defer all_expand_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, all_expand_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, all_expand_resp.body, a) != null);

    // /organization/department/all — nested tree contract
    var all_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/all", .{
        .body = "{}",
        .headers = &.{mk(tok.token)},
    });
    defer all_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, all_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, all_resp.body, "\"departments\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, all_resp.body, "\"subdepartments\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, all_resp.body, dept_id) != null);

    // /organization/department/member/add
    const member_body = try std.fmt.allocPrint(arena, "{{\"departmentID\":\"{s}\",\"userID\":\"{s}\",\"position\":\"Engineer\"}}", .{ dept_id, a });
    var member_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/member/add", .{
        .body = member_body,
        .headers = &.{mk(tok.token)},
    });
    defer member_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, member_resp.body, "\"errCode\":0") != null);

    // /organization/department/expand — UserInfo shape
    const expand_body = try std.fmt.allocPrint(arena, "{{\"departmentID\":\"{s}\"}}", .{dept_id});
    var expand_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/expand", .{
        .body = expand_body,
        .headers = &.{mk(tok.token)},
    });
    defer expand_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, expand_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, expand_resp.body, "\"members\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, expand_resp.body, "\"departments\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, expand_resp.body, a) != null);
    try std.testing.expect(std.mem.indexOf(u8, expand_resp.body, "\"member\":{") != null);

    // /organization/department/member/update
    const update_body = try std.fmt.allocPrint(arena, "{{\"departmentID\":\"{s}\",\"userID\":\"{s}\",\"position\":\"Senior\",\"station\":\"HQ\"}}", .{ dept_id, a });
    var update_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/member/update", .{
        .body = update_body,
        .headers = &.{mk(tok.token)},
    });
    defer update_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, update_resp.body, "\"errCode\":0") != null);

    // /organization/department/user — grouped memberships
    const du_body = try std.fmt.allocPrint(arena, "{{\"userIDs\":[\"{s}\"]}}", .{a});
    var du_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/user", .{
        .body = du_body,
        .headers = &.{mk(tok.token)},
    });
    defer du_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, du_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, du_resp.body, "\"members\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, du_resp.body, "\"Senior\"") != null);

    // /organization/user/add + /organization/user/update
    const new_uid = try std.fmt.allocPrint(arena, "http_u_{s}", .{suffix});
    const add_user_body = try std.fmt.allocPrint(arena, "{{\"user\":{{\"nickname\":\"HTTP User\",\"account\":\"{s}\",\"password\":\"test1234\",\"gender\":1}},\"departments\":[{{\"departmentID\":\"{s}\",\"position\":\"Analyst\"}}]}}", .{ new_uid, dept_id });
    var add_user_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/user/add", .{
        .body = add_user_body,
        .headers = &.{mk(tok.token)},
    });
    defer add_user_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, add_user_resp.body, "\"errCode\":0") != null);
    try std.testing.expect((try user_mod.getUser(new_uid)) != null);

    const upd_user_body = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"nickname\":\"HTTP User v2\",\"gender\":2}}", .{new_uid});
    var upd_user_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/user/update", .{
        .body = upd_user_body,
        .headers = &.{mk(tok.token)},
    });
    defer upd_user_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, upd_user_resp.body, "\"errCode\":0") != null);
    const updated_user = (try user_mod.getUser(new_uid)).?;
    try std.testing.expectEqualStrings("HTTP User v2", updated_user.nickname);
    try std.testing.expectEqual(@as(i16, 2), updated_user.gender);

    // /organization/department/member/move (single target)
    const move_body = try std.fmt.allocPrint(arena, "{{\"moves\":[{{\"userID\":\"{s}\",\"departmentID\":\"{s}\",\"currentDepartmentID\":\"{s}\",\"position\":\"Moved\"}}]}}", .{ new_uid, dept_id, dept_id });
    var move_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/member/move", .{
        .body = move_body,
        .headers = &.{mk(tok.token)},
    });
    defer move_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, move_resp.body, "\"errCode\":0") != null);

    // /organization/user/del — cascade (memberships + account), idempotent
    const del_user_body = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\"}}", .{new_uid});
    var del_user_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/user/del", .{
        .body = del_user_body,
        .headers = &.{mk(tok.token)},
    });
    defer del_user_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, del_user_resp.body, "\"errCode\":0") != null);
    try std.testing.expect((try user_mod.getUser(new_uid)) == null);
    const dept_members = try org_mod.getDepartmentMembers(arena, dept_id);
    for (dept_members) |dm| {
        try std.testing.expect(!std.mem.eql(u8, dm.user_id, new_uid));
    }
    var del_user_resp2 = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/user/del", .{
        .body = del_user_body,
        .headers = &.{mk(tok.token)},
    });
    defer del_user_resp2.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, del_user_resp2.body, "\"errCode\":0") != null);

    // /organization/import/template is public (window.open cannot send headers)
    var tpl = try zmodu.http.Testkit.dispatch(&holder.server, .GET, "/organization/import/template", null);
    defer tpl.deinit(kit_arena.allocator());
    try std.testing.expectEqual(@as(u16, 200), tpl.status_code);
    try std.testing.expect(std.mem.indexOf(u8, tpl.body, "department,parentDepartment") != null);

    // /organization/import — JSON payload
    const imp_uid = try std.fmt.allocPrint(arena, "imp_{s}", .{suffix});
    const import_body = try std.fmt.allocPrint(arena, "{{\"departments\":[{{\"name\":\"Imported {s}\",\"parentDepartmentID\":\"\"}}],\"users\":[{{\"nickname\":\"Imported User\",\"account\":\"{s}\",\"password\":\"test1234\"}}]}}", .{ suffix, imp_uid });
    var import_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/import", .{
        .body = import_body,
        .headers = &.{mk(tok.token)},
    });
    defer import_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, import_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, import_resp.body, "\"departments\":1") != null);

    // /organization/import — multipart CSV upload
    const csv_uid = try std.fmt.allocPrint(arena, "csv_{s}", .{suffix});
    const csv_body = try std.fmt.allocPrint(arena, "--zim-boundary\r\nContent-Disposition: form-data; name=\"data\"; filename=\"org.csv\"\r\nContent-Type: text/csv\r\n\r\n" ++
        "department,parentDepartment,userID,nickname,account,password,position\n" ++
        "CSV {s},,,CSV User,{s},123456,Dev\n" ++
        "--zim-boundary--\r\n", .{ suffix, csv_uid });
    var csv_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/import", .{
        .body = csv_body,
        .headers = &.{
            mk(tok.token),
            .{ "content-type", "multipart/form-data; boundary=zim-boundary" },
        },
    });
    defer csv_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, csv_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, csv_resp.body, "\"users\":1") != null);
    try std.testing.expect((try user_mod.getUser(csv_uid)) != null);
    _ = user_mod.deleteUser(csv_uid);

    // /organization/department/member/del
    const del_member_body = try std.fmt.allocPrint(arena, "{{\"departmentID\":\"{s}\",\"userID\":\"{s}\"}}", .{ dept_id, a });
    var del_member_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/member/del", .{
        .body = del_member_body,
        .headers = &.{mk(tok.token)},
    });
    defer del_member_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, del_member_resp.body, "\"errCode\":0") != null);

    // /organization/department/del removes the tree
    const del_body = try std.fmt.allocPrint(arena, "{{\"departmentIDs\":[\"{s}\"]}}", .{dept_id});
    var del_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/organization/department/del", .{
        .body = del_body,
        .headers = &.{mk(tok.token)},
    });
    defer del_resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, del_resp.body, "\"errCode\":0") != null);
    try std.testing.expect((try org_mod.getDepartment(arena, dept_id)) == null);

    // Cleanup imported users and departments created by the import checks.
    _ = user_mod.deleteUser(new_uid);
    _ = user_mod.deleteUser(imp_uid);
    const remaining = try org_mod.getAllDepartments(arena);
    for (remaining) |d| {
        if (std.mem.startsWith(u8, d.name, "Imported ") or std.mem.startsWith(u8, d.name, "CSV ")) {
            _ = try org_mod.deleteDepartments(&.{d.department_id});
        }
    }
}

test "db pool: parked waiters complete when slots are released" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const db_mod = @import("modules/db_postgres/service.zig");
    const conn_str = db_mod.getConnString();
    if (conn_str.len == 0) return;

    // A dedicated 2-slot pool: 8 workers × 5 queries forces the wait path.
    var pool = db_mod.PostgresClient.init(allocator, conn_str, 2);
    try pool.connect();
    defer pool.close();

    const Worker = struct {
        pool: *db_mod.PostgresClient,
        allocator: std.mem.Allocator,
        done: *std.atomic.Value(usize),
        failed: *std.atomic.Value(bool),

        fn run(self: @This()) void {
            for (0..5) |_| {
                const result = self.pool.queryParams("SELECT pg_sleep(0.002), 1", &.{}) catch {
                    self.failed.store(true, .release);
                    return;
                };
                for (result.rows) |row| {
                    for (row) |cell| self.allocator.free(cell);
                    self.allocator.free(row);
                }
                self.allocator.free(result.rows);
                _ = self.done.fetchAdd(1, .release);
            }
        }
    };

    var done = std.atomic.Value(usize).init(0);
    var failed = std.atomic.Value(bool).init(false);
    var threads: [8]std.Thread = undefined;
    for (&threads) |*t| {
        t.* = try std.Thread.spawn(.{}, Worker.run, .{Worker{
            .pool = &pool,
            .allocator = allocator,
            .done = &done,
            .failed = &failed,
        }});
    }
    for (&threads) |t| t.join();
    try std.testing.expect(!failed.load(.acquire));
    try std.testing.expectEqual(@as(usize, 40), done.load(.acquire));
}

test "zent pool: saturation waits instead of returning PoolExhausted" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    const zent = @import("zent");
    const drv = zent_db.getDriver() orelse return;

    // The zent pool is capped at min(max_conns/2, 16); 30 concurrent 10 ms
    // statements exceed it. With `max_wait_ms = 2000` they queue and all
    // succeed; with the old non-blocking default the tail would fail with
    // PoolExhausted (the 11.3% seen in the 3-replica cluster test).
    const Worker = struct {
        drv: zent.sql_driver.Driver,
        ok: *std.atomic.Value(usize),

        fn run(self: @This()) void {
            _ = self.drv.exec("SELECT pg_sleep(0.01)", &.{}) catch return;
            _ = self.ok.fetchAdd(1, .release);
        }
    };

    var ok = std.atomic.Value(usize).init(0);
    var threads: [30]std.Thread = undefined;
    for (&threads) |*t| {
        t.* = try std.Thread.spawn(.{}, Worker.run, .{Worker{ .drv = drv, .ok = &ok }});
    }
    for (&threads) |t| t.join();
    try std.testing.expectEqual(@as(usize, 30), ok.load(.acquire));
}

// ============================================================
// Phase 121: self-hosted bot agents — CRUD, unified admin token,
// in-process AI reply (single + group @mention)
// ============================================================

const FakeAiMsg = struct { role: []const u8 = "assistant", content: []const u8 };
const FakeAiChoice = struct { message: FakeAiMsg };
const FakeAiResp = struct { choices: []const FakeAiChoice };

fn testHeaderValue(head: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitSequence(u8, head, "\r\n");
    _ = it.next();
    while (it.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = std.mem.trim(u8, line[0..colon], " \t");
        if (std.ascii.eqlIgnoreCase(key, name)) {
            return std.mem.trim(u8, line[colon + 1 ..], " \t");
        }
    }
    return null;
}

const FakeAiServer = struct {
    listener: std.Io.net.Server,
    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(true),
    reply: []const u8,
    count: usize = 0,
    paths: [4][128]u8 = undefined,
    path_lens: [4]usize = .{ 0, 0, 0, 0 },
    bodies: [4][2048]u8 = undefined,
    body_lens: [4]usize = .{ 0, 0, 0, 0 },
    auths: [4][256]u8 = undefined,
    auth_lens: [4]usize = .{ 0, 0, 0, 0 },

    fn run(self: *FakeAiServer) void {
        const io = std.testing.io;
        while (self.running.load(.acquire)) {
            var fds = [_]std.posix.pollfd{.{ .fd = self.listener.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            const ready = std.posix.poll(&fds, 100) catch return;
            if (ready == 0) continue;
            const stream = self.listener.accept(io) catch return;
            self.handle(stream);
            stream.close(io);
        }
    }

    fn handle(self: *FakeAiServer, stream: std.Io.net.Stream) void {
        const io = std.testing.io;
        var buf: [8192]u8 = undefined;
        var total: usize = 0;
        while (total < buf.len) {
            var chunks = [_][]u8{buf[total..]};
            const n = stream.read(io, &chunks) catch return;
            if (n == 0) break;
            total += n;
            if (std.mem.indexOf(u8, buf[0..total], "\r\n\r\n")) |head_end| {
                const head_len = head_end + 4;
                const content_len = blk: {
                    const v = testHeaderValue(buf[0..head_len], "content-length") orelse break :blk 0;
                    break :blk std.fmt.parseInt(usize, v, 10) catch 0;
                };
                if (total >= head_len + content_len) break;
            }
        }
        const head_end = std.mem.indexOf(u8, buf[0..total], "\r\n\r\n") orelse return;
        const head = buf[0..head_end];
        const body_start = head_end + 4;
        const content_len = blk: {
            const v = testHeaderValue(head, "content-length") orelse break :blk 0;
            break :blk std.fmt.parseInt(usize, v, 10) catch 0;
        };
        const body = if (body_start + content_len <= total) buf[body_start .. body_start + content_len] else buf[body_start..total];

        const idx = self.count;
        if (idx < self.paths.len) {
            if (std.mem.indexOfScalar(u8, head, ' ')) |sp| {
                const rest = head[sp + 1 ..];
                const path = rest[0 .. std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len];
                const len = @min(path.len, self.paths[idx].len);
                @memcpy(self.paths[idx][0..len], path[0..len]);
                self.path_lens[idx] = len;
            }
            if (testHeaderValue(head, "authorization")) |value| {
                const len = @min(value.len, self.auths[idx].len);
                @memcpy(self.auths[idx][0..len], value[0..len]);
                self.auth_lens[idx] = len;
            }
            const blen = @min(body.len, self.bodies[idx].len);
            @memcpy(self.bodies[idx][0..blen], body[0..blen]);
            self.body_lens[idx] = blen;
        }
        self.count += 1;

        const alloc = std.heap.page_allocator;
        const choices = [_]FakeAiChoice{.{ .message = .{ .content = self.reply } }};
        const json_body = std.json.Stringify.valueAlloc(alloc, FakeAiResp{ .choices = &choices }, .{}) catch return;
        defer alloc.free(json_body);
        var write_buf: [1024]u8 = undefined;
        var writer = stream.writer(io, &write_buf);
        writer.interface.print(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
            .{ json_body.len, json_body },
        ) catch return;
        writer.interface.flush() catch {};
    }
};

test "bot agents: CRUD + admin-token-only auth + in-process AI reply (single + group)" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const admin_mod = @import("modules/admin/service.zig");
    const config_mod = @import("modules/config/api.zig");
    const auth_mod = @import("modules/auth/api.zig");
    const user_mod = @import("modules/user/api.zig");
    const group_mod = @import("modules/group/api.zig");
    const message_mod = @import("modules/message/api.zig");
    const bot_mod = @import("modules/bot/service.zig");
    const zent_db = @import("zent_db.zig");
    const arena = ctx.arena_ptr.allocator();
    const secret = config_mod.effectiveAdminSecret(config_mod.getConfig());
    if (config_mod.isWeakJwtSecret(secret)) return;

    try admin_mod.ensureAdminSeed();
    const admin_tok = try auth_mod.loginWithPassword("admin", secret, 1);
    const user_id = try ctx.register("bot_user");
    const suffix = try std.fmt.allocPrint(arena, "{d}", .{ctx.suffix});
    const bot_id = try std.fmt.allocPrint(arena, "bot_it_{s}", .{suffix});
    const gid = try std.fmt.allocPrint(arena, "bot_grp_{s}", .{suffix});
    defer {
        if (zent_db.getDriver()) |drv| {
            _ = drv.exec("DELETE FROM bot_agents WHERE user_id = $1", &.{.{ .string = bot_id }}) catch {};
            _ = drv.exec("DELETE FROM notification_accounts WHERE user_id = $1", &.{.{ .string = bot_id }}) catch {};
        }
        _ = group_mod.dismissGroup(gid) catch {};
        _ = user_mod.deleteUser(bot_id);
    }

    // Loopback fake OpenAI-compatible endpoint (2 requests: single + group).
    const addr = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var fake = FakeAiServer{
        .listener = try addr.listen(std.testing.io, .{ .reuse_address = true }),
        .reply = "pong from fake",
    };
    const fake_port = fake.listener.socket.address.getPort();
    var fake_thread = try std.Thread.spawn(.{}, FakeAiServer.run, .{&fake});
    defer {
        fake.running.store(false, .release);
        fake_thread.join();
        fake.listener.deinit(std.testing.io);
    }

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const kit = kit_arena.allocator();
    // Token-only headers: no X-Admin-Secret (unified Phase 121 admin auth).
    const admin_headers = [_]zmodu.http.Testkit.HeaderPair{.{ "token", admin_tok.token }};

    const user_tok = try auth_mod.loginWithPassword(user_id, "test1234", 1);
    const user_headers = [_]zmodu.http.Testkit.HeaderPair{.{ "token", user_tok.token }};

    const url = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/v1", .{fake_port});
    const create_body = try std.fmt.allocPrint(arena, "{{\"agent\":{{\"userID\":\"{s}\",\"nickname\":\"AI Bot\",\"url\":\"{s}\",\"key\":\"test-key\",\"model\":\"zim-test\",\"prompts\":\"You are zim bot\",\"identity\":\"assistant\"}}}}", .{ bot_id, url });

    // Ordinary user token cannot manage agents (unified admin gate).
    var create_denied = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/agent/create", .{
        .body = create_body,
        .headers = &user_headers,
    });
    defer create_denied.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, create_denied.body, "\"errCode\":0") == null);
    try std.testing.expect(std.mem.indexOf(u8, create_denied.body, "admin required") != null);

    // Admin token alone creates the agent; the userID gets the bot_ prefix.
    var create_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/agent/create", .{
        .body = create_body,
        .headers = &admin_headers,
    });
    defer create_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, create_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, create_resp.body, bot_id) != null);

    const bot_user = (try user_mod.getUser(bot_id)).?;
    try std.testing.expectEqual(user_mod.APP_MANAGER_ROBOT, bot_user.app_manager_level);
    // Robot accounts are not administrators and cannot exchange an admin token.
    try std.testing.expect(!admin_mod.isAdminUser(bot_id));
    try std.testing.expectError(error.AdminUserRequired, auth_mod.getAuth().getAdminToken(secret, bot_id));

    // Duplicate agent userID rejected.
    var dup_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/agent/create", .{
        .body = create_body,
        .headers = &admin_headers,
    });
    defer dup_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, dup_resp.body, "already exists") != null);

    // Page hides the API key but reports hasKey.
    var page_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/agent/page", .{
        .body = "{\"pagination\":{\"pageNumber\":1,\"showNumber\":10}}",
        .headers = &admin_headers,
    });
    defer page_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "AI Bot") != null);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "\"hasKey\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, page_resp.body, "test-key") == null);

    // Partial update syncs bot row + IM profile (prompts preserved).
    const update_body = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"nickname\":\"AI Bot v2\",\"model\":\"zim-test-2\"}}", .{bot_id});
    var update_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/agent/update", .{
        .body = update_body,
        .headers = &admin_headers,
    });
    defer update_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, update_resp.body, "\"errCode\":0") != null);
    const updated_agent = (try bot_mod.getAgent(arena, bot_id)).?;
    try std.testing.expectEqualStrings("AI Bot v2", updated_agent.nickname);
    try std.testing.expectEqualStrings("zim-test-2", updated_agent.model);
    try std.testing.expectEqualStrings("You are zim bot", updated_agent.prompts);
    try std.testing.expectEqualStrings("AI Bot v2", (try user_mod.getUser(bot_id)).?.nickname);

    // In-process AI reply (single chat): non-friend user -> bot is allowed by
    // the bot-agent exemption; the worker calls the fake endpoint and sends
    // the answer back as the bot.
    try core.getEventBus().subscribeAsync(.message_sent, bot_mod.onMessageSent, "bot-test");
    const sent = try message_mod.sendMessage(.{
        .send_id = user_id,
        .recv_id = bot_id,
        .session_type = .single,
        .content_type = .text,
        .content = "{\"content\":\"hello bot\"}",
    });
    var reply_found = false;
    for (0..500) |_| {
        const msgs = try message_mod.getMessages(sent.conversation_id, 0, 50);
        for (msgs) |m| {
            if (std.mem.eql(u8, m.sender_id, bot_id) and std.mem.indexOf(u8, m.content, "pong from fake") != null) {
                reply_found = true;
                break;
            }
        }
        if (reply_found) break;
        std.Io.sleep(std.testing.io, .{ .nanoseconds = 10_000_000 }, .real) catch {};
    }
    try std.testing.expect(reply_found);
    try std.testing.expectEqual(@as(usize, 1), fake.count);
    try std.testing.expectEqualStrings("/v1/chat/completions", fake.paths[0][0..fake.path_lens[0]]);
    try std.testing.expectEqualStrings("Bearer test-key", fake.auths[0][0..fake.auth_lens[0]]);
    const first_body = fake.bodies[0][0..fake.body_lens[0]];
    try std.testing.expect(std.mem.indexOf(u8, first_body, "\"model\":\"zim-test-2\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_body, "\"role\":\"system\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_body, "You are zim bot") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_body, "hello bot") != null);

    // Group @mention: bot joins the group automatically and answers there.
    _ = try group_mod.createGroup(.{ .group_id = gid, .group_name = "Bot Group", .creator_user_id = user_id });
    const at_content = try std.fmt.allocPrint(arena, "{{\"text\":\"@AI Bot hi group\",\"atUserList\":[\"{s}\"]}}", .{bot_id});
    const at_list = try std.fmt.allocPrint(arena, "[\"{s}\"]", .{bot_id});
    const grp_sent = try message_mod.sendMessage(.{
        .send_id = user_id,
        .group_id = gid,
        .session_type = .group,
        .content_type = .at_text,
        .content = at_content,
        .at_user_id_list = at_list,
    });
    var group_reply = false;
    for (0..500) |_| {
        const msgs = try message_mod.getMessages(grp_sent.conversation_id, 0, 50);
        for (msgs) |m| {
            if (std.mem.eql(u8, m.sender_id, bot_id) and std.mem.indexOf(u8, m.content, "pong from fake") != null) {
                group_reply = true;
                break;
            }
        }
        if (group_reply) break;
        std.Io.sleep(std.testing.io, .{ .nanoseconds = 10_000_000 }, .real) catch {};
    }
    try std.testing.expect(group_reply);
    try std.testing.expectEqual(@as(usize, 2), fake.count);
    try std.testing.expect(group_mod.isMember(gid, bot_id));
    const second_body = fake.bodies[1][0..fake.body_lens[1]];
    try std.testing.expect(std.mem.indexOf(u8, second_body, "hi group") != null);

    // Delete removes the agent row, notification account and robot user.
    const del_body = try std.fmt.allocPrint(arena, "{{\"userIDs\":[\"{s}\"]}}", .{bot_id});
    var del_resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/agent/delete", .{
        .body = del_body,
        .headers = &admin_headers,
    });
    defer del_resp.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, del_resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, del_resp.body, "\"deleted\":1") != null);
    try std.testing.expect((try user_mod.getUser(bot_id)) == null);
    try std.testing.expect(!bot_mod.agentExists(bot_id));
}

// ============================================================
// Phase 122: CORS allowlist + auth endpoint per-IP rate limiting
// ============================================================

test "gateway: CORS allowlist policy" {
    const gw = @import("modules/gateway/api.zig");
    try std.testing.expect(gw.corsAllowlistIsWildcard(""));
    try std.testing.expect(gw.corsAllowlistIsWildcard(" * "));
    try std.testing.expect(gw.corsOriginAllowed("", "https://evil.example"));
    try std.testing.expect(gw.corsOriginAllowed("*", "null"));

    const list = "https://panel.example.com, http://localhost:8000";
    try std.testing.expect(!gw.corsAllowlistIsWildcard(list));
    try std.testing.expect(gw.corsOriginAllowed(list, "https://panel.example.com"));
    try std.testing.expect(gw.corsOriginAllowed(list, "http://localhost:8000"));
    try std.testing.expect(gw.corsOriginAllowed(list, "HTTPS://PANEL.EXAMPLE.COM"));
    try std.testing.expect(!gw.corsOriginAllowed(list, "https://evil.example.com"));
    try std.testing.expect(!gw.corsOriginAllowed(list, "https://panel.example.com.evil.com"));
    try std.testing.expect(!gw.corsOriginAllowed(list, "http://localhost:8000/"));
}

test "auth: ip rate limiter enforces per-IP window and resets" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();
    auth_svc.initIpRateLimiter(allocator);
    defer auth_svc.deinitIpRateLimiter();

    try std.testing.expect(auth_svc.allowIpAuthAttempt("203.0.113.5", 2, 60_000));
    try std.testing.expect(auth_svc.allowIpAuthAttempt("203.0.113.5", 2, 60_000));
    try std.testing.expect(!auth_svc.allowIpAuthAttempt("203.0.113.5", 2, 60_000));
    try std.testing.expect(auth_svc.allowIpAuthAttempt("203.0.113.6", 2, 60_000));
    // unknown IP and limit 0 are unlimited
    try std.testing.expect(auth_svc.allowIpAuthAttempt("unknown", 1, 60_000));
    try std.testing.expect(auth_svc.allowIpAuthAttempt("unknown", 1, 60_000));
    try std.testing.expect(auth_svc.allowIpAuthAttempt("203.0.113.5", 0, 60_000));
    // window expiry resets the counter
    try std.testing.expect(auth_svc.allowIpAuthAttempt("203.0.113.7", 1, 1));
    try std.testing.expect(!auth_svc.allowIpAuthAttempt("203.0.113.7", 1, 1));
    std.Io.sleep(std.testing.io, .{ .nanoseconds = 5_000_000 }, .real) catch {};
    try std.testing.expect(auth_svc.allowIpAuthAttempt("203.0.113.7", 1, 1));
}

test "auth hardening: credential endpoints share the per-IP 429 gate" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const kit = kit_arena.allocator();
    const ip_headers = [_]zmodu.http.Testkit.HeaderPair{.{ "x-real-ip", "198.51.100.77" }};
    const verify_body = "{\"phoneNumber\":\"13800000000\",\"areaCode\":\"+86\",\"verifyCode\":\"000000\"}";

    // 60 allowed verify attempts (unknown code -> valid=false, no DB writes),
    // the 61st (default limit 60/min) is rejected before body parsing.
    for (0..60) |_| {
        var resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/code/verify", .{
            .body = verify_body,
            .headers = &ip_headers,
        });
        try std.testing.expect(std.mem.indexOf(u8, resp.body, "too many requests") == null);
        try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"valid\":false") != null);
        resp.deinit(kit);
    }
    var limited = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/code/verify", .{
        .body = verify_body,
        .headers = &ip_headers,
    });
    defer limited.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, limited.body, "\"errCode\":429") != null);
    try std.testing.expect(std.mem.indexOf(u8, limited.body, "too many requests") != null);

    // The bucket is shared with register / code send / password reset.
    var limited_register = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/register", .{
        .body = "{}",
        .headers = &ip_headers,
    });
    defer limited_register.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, limited_register.body, "too many requests") != null);

    var limited_send = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/code/send", .{
        .body = "{}",
        .headers = &ip_headers,
    });
    defer limited_send.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, limited_send.body, "too many requests") != null);

    // Another client IP is unaffected.
    const other_headers = [_]zmodu.http.Testkit.HeaderPair{.{ "x-real-ip", "198.51.100.78" }};
    var other = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/account/code/verify", .{
        .body = verify_body,
        .headers = &other_headers,
    });
    defer other.deinit(kit);
    try std.testing.expect(std.mem.indexOf(u8, other.body, "too many requests") == null);
    try std.testing.expect(std.mem.indexOf(u8, other.body, "\"valid\":false") != null);
}

// ============================================================
// Phase 1a read replica foundation: primary-only default path
// ============================================================

test "zent_db: read driver falls back to primary when no replica is configured" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const zent_db = @import("zent_db.zig");
    if (zent_db.getDriver() == null) return;
    // config/config.yaml ships no replica_conninfo -> primary-only.
    try std.testing.expect(!zent_db.replicaEnabled());
    zent_db.noteWrite();
    const drv = (try zent_db.getReadDriver()) orelse return error.TestUnexpectedResult;
    _ = try drv.exec("SELECT 1", &.{});
}

test "batch reads: latest messages per conversation + groups/members by ids" {
    const allocator = std.testing.allocator;
    var ctx = IntegrationCtx.init(allocator) orelse return;
    defer ctx.deinit();

    const message_mod = @import("modules/message/api.zig");
    const group_mod = @import("modules/group/api.zig");
    const auth_mod = @import("modules/auth/api.zig");
    const arena = ctx.arena_ptr.allocator();

    const a = try ctx.register("batch_a");
    const b = try ctx.register("batch_b");
    const c = try ctx.register("batch_c");
    try ctx.makeFriends(a, b);
    try ctx.makeFriends(a, c);

    const m1 = try message_mod.sendMessage(.{ .send_id = a, .recv_id = b, .session_type = .single, .content_type = .text, .content = "first" });
    _ = m1;
    const m2 = try message_mod.sendMessage(.{ .send_id = a, .recv_id = b, .session_type = .single, .content_type = .text, .content = "second" });
    const m3 = try message_mod.sendMessage(.{ .send_id = a, .recv_id = c, .session_type = .single, .content_type = .text, .content = "third" });

    const latest = try message_mod.getLatestMessagesByConversationIds(arena, &.{ m2.conversation_id, m3.conversation_id });
    try std.testing.expectEqual(@as(usize, 2), latest.len);
    var saw_second = false;
    var saw_third = false;
    for (latest) |m| {
        if (std.mem.eql(u8, m.conversation_id, m2.conversation_id)) {
            try std.testing.expectEqualStrings("second", m.content);
            saw_second = true;
        }
        if (std.mem.eql(u8, m.conversation_id, m3.conversation_id)) {
            try std.testing.expectEqualStrings("third", m.content);
            saw_third = true;
        }
    }
    try std.testing.expect(saw_second and saw_third);

    const g1 = try std.fmt.allocPrint(arena, "batch_g1_{d}", .{ctx.suffix});
    const g2 = try std.fmt.allocPrint(arena, "batch_g2_{d}", .{ctx.suffix});
    _ = try group_mod.createGroup(.{ .group_id = g1, .group_name = "Batch G1", .creator_user_id = a, .member_user_ids = &.{b} });
    _ = try group_mod.createGroup(.{ .group_id = g2, .group_name = "Batch G2", .creator_user_id = a, .member_user_ids = &.{ b, c } });
    defer {
        _ = group_mod.dismissGroup(g2) catch {};
        _ = group_mod.dismissGroup(g1) catch {};
    }

    const groups = try group_mod.getGroupsByIds(&.{ g1, g2 });
    try std.testing.expectEqual(@as(usize, 2), groups.len);
    var g1_count: u32 = 0;
    var g2_count: u32 = 0;
    for (groups) |g| {
        if (std.mem.eql(u8, g.group_id, g1)) {
            g1_count = g.member_count;
            try std.testing.expect(g.create_time > 1_000_000_000);
        }
        if (std.mem.eql(u8, g.group_id, g2)) g2_count = g.member_count;
    }
    try std.testing.expectEqual(@as(u32, 2), g1_count);
    try std.testing.expectEqual(@as(u32, 3), g2_count);

    const all_members = try group_mod.getMembersByGroupIds(arena, &.{ g1, g2 });
    try std.testing.expectEqual(@as(usize, 5), all_members.len);

    // groupIDs fallback of the incremental batch endpoint now uses one member
    // query while preserving authorization + requested group ordering.
    const tok_a = try auth_mod.loginWithPassword(a, "test1234", 1);
    var kit_arena = std.heap.ArenaAllocator.init(allocator);
    defer kit_arena.deinit();
    var holder = try buildTestServer(kit_arena.allocator());
    defer {
        holder.catalog.deinit();
        holder.server.deinit();
    }
    const body = try std.fmt.allocPrint(arena, "{{\"userID\":\"{s}\",\"groupIDs\":[\"{s}\",\"{s}\"]}}", .{ a, g2, g1 });
    var resp = try zmodu.http.Testkit.dispatchOpts(&holder.server, .POST, "/group/get_incremental_group_members_batch", .{
        .body = body,
        .headers = &.{.{ "token", tok_a.token }},
    });
    defer resp.deinit(kit_arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"errCode\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, resp.body, "\"members\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, resp.body, b) != null);
    try std.testing.expect(std.mem.indexOf(u8, resp.body, c) != null);
}
