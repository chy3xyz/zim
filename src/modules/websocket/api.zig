const std = @import("std");
const model = @import("protocol/model.zig");
const root = @import("root.zig");

pub const WSClient = model.WSClient;
pub const Frame = model.Frame;
pub const OpCode = model.OpCode;

pub fn setIo(io: std.Io) void {
    root.setIo(io);
}

pub fn init() !void {
    return root.init();
}

pub fn deinit() void {
    root.deinit();
}

pub fn startServer(io: std.Io, allocator: std.mem.Allocator, port: u16) !void {
    return root.startServer(io, allocator, port);
}

pub fn initBusDispatch() !void {
    return root.initBusDispatch();
}

pub fn deinitBusDispatch() void {
    root.deinitBusDispatch();
}

pub fn pushToUser(user_id: []const u8, message: []const u8) void {
    root.pushToUser(user_id, message);
}

pub fn pushToUsers(user_ids: []const []const u8, message: []const u8) void {
    root.pushToUsers(user_ids, message);
}

pub fn broadcast(message: []const u8) void {
    root.broadcast(message);
}

pub fn hasLocalClient(user_id: []const u8) bool {
    return root.hasLocalClient(user_id);
}

pub fn pushMsgProtobuf(user_id: []const u8, conversation_id: []const u8, msg_data: @import("sdkws").MsgData) void {
    root.pushMsgProtobuf(user_id, conversation_id, msg_data);
}

pub fn pushNotificationProtobuf(user_id: []const u8, conversation_id: []const u8, msg_data: @import("sdkws").MsgData) void {
    root.pushNotificationProtobuf(user_id, conversation_id, msg_data);
}

pub fn pushMsgProtobufToUsers(user_ids: []const []const u8, conversation_id: []const u8, msg_data: @import("sdkws").MsgData) void {
    root.pushMsgProtobufToUsers(user_ids, conversation_id, msg_data);
}

pub fn pushSignalToUsers(user_ids: []const []const u8, room_id: []const u8, signal_type: i32, from_user_id: []const u8, data: []const u8) void {
    root.pushSignalToUsers(user_ids, room_id, signal_type, from_user_id, data);
}

pub fn kickUser(user_id: []const u8, reason: []const u8) void {
    root.kickUser(user_id, reason);
}

pub fn isUserBackground(user_id: []const u8) bool {
    return root.isUserBackground(user_id);
}

pub fn pushOnlineStatusChange(user_id: []const u8, online: bool, platform_id: i32) void {
    root.pushOnlineStatusChange(user_id, online, platform_id);
}

pub fn setSignalParticipantsProvider(provider: ?*const fn ([]const u8) anyerror![]const []const u8) void {
    root.setSignalParticipantsProvider(provider);
}
