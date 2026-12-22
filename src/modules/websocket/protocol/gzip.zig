//! Per-message gzip for OpenIM-compatible WebSocket compression.
//! The SDK appends `?compression=gzip`; every business binary frame is then a
//! gzip stream. Control frames (ping/pong/close) remain RFC 6455 control frames.

const std = @import("std");
const flate = std.compress.flate;

pub fn compress(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, @max(input.len / 2 + 64, 128));
    defer out.deinit();
    var window: [flate.max_window_len]u8 = undefined;
    var compressor = try flate.Compress.init(&out.writer, &window, .gzip, .default);
    try compressor.writer.writeAll(input);
    try compressor.finish();
    return try out.toOwnedSlice();
}

pub fn decompress(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var source: std.Io.Reader = .fixed(input);
    var window: [flate.max_window_len]u8 = undefined;
    var decompressor = flate.Decompress.init(&source, .gzip, &window);
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, @max(input.len * 2, 128));
    defer out.deinit();
    _ = decompressor.reader.streamRemaining(&out.writer) catch return error.InvalidGzip;
    return try out.toOwnedSlice();
}

test "gzip round-trip" {
    const allocator = std.testing.allocator;
    const input = "hello gzip websocket";
    const compressed = try compress(allocator, input);
    defer allocator.free(compressed);
    const plain = try decompress(allocator, compressed);
    defer allocator.free(plain);
    try std.testing.expectEqualStrings(input, plain);
}
