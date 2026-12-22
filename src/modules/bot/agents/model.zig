const std = @import("std");

pub const Agent = struct {
    user_id: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    url: []const u8,
    api_key: []const u8,
    identity: []const u8,
    model: []const u8,
    prompts: []const u8,
    create_time: i64,
};

pub const AgentCreateInput = struct {
    user_id: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    url: []const u8,
    api_key: []const u8,
    identity: []const u8,
    model: []const u8,
    prompts: []const u8,
};

pub const AgentUpdateInput = struct {
    nickname: ?[]const u8 = null,
    face_url: ?[]const u8 = null,
    url: ?[]const u8 = null,
    api_key: ?[]const u8 = null,
    identity: ?[]const u8 = null,
    model: ?[]const u8 = null,
    prompts: ?[]const u8 = null,
};

/// OpenIM robot account prefix (Go chat constant.AgentUserIDPrefix = "bot_").
pub const agent_prefix = "bot_";

/// True when `user_id` is a bot agent userID (prefix convention).
pub fn isAgentUserId(user_id: []const u8) bool {
    return std.mem.startsWith(u8, user_id, agent_prefix);
}
