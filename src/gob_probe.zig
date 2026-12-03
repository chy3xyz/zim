//! CI protocol probe: encode/decode OpenIM GOB WebSocket frames.
//! Usage:
//!   gob_probe encode <sendID>  -> base64(GeneralWsReq GetMaxSeq)
//!   gob_probe decode <base64>  -> "<reqIdentifier> <errCode>"

const std = @import("std");
const gob = @import("modules/gob.zig");
const sdkws = @import("sdkws");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.MissingArguments;

    if (std.mem.eql(u8, args[1], "encode")) {
        const send_id = args[2];
        const proto_req = try (sdkws.GetMaxSeqReq{ .user_id = send_id }).encode(allocator);
        defer allocator.free(proto_req);
        const encoded = try gob.encodeReq(.{
            .req_identifier = 1001,
            .send_id = send_id,
            .data = proto_req,
        }, allocator);
        defer allocator.free(encoded);
        const b64 = try allocator.alloc(u8, std.base64.standard.Encoder.calcSize(encoded.len));
        defer allocator.free(b64);
        _ = std.base64.standard.Encoder.encode(b64, encoded);
        std.debug.print("{s}\n", .{b64});
        return;
    }

    if (std.mem.eql(u8, args[1], "decode")) {
        const b64 = args[2];
        const size = try std.base64.standard.Decoder.calcSizeForSlice(b64);
        const raw = try allocator.alloc(u8, size);
        defer allocator.free(raw);
        try std.base64.standard.Decoder.decode(raw, b64);
        const resp = try gob.decodeResp(raw, allocator);
        defer gob.freeResp(resp, allocator);
        std.debug.print("{d} {d}\n", .{ resp.req_identifier, resp.err_code });
        return;
    }

    return error.UnknownMode;
}
