const std = @import("std");
const model = @import("contracts/model.zig");
const persistence = @import("persistence.zig");
const moments_store = @import("moments/store.zig");
const tags_store = @import("tags/store.zig");
const collects_store = @import("collects/store.zig");

pub const OfficeService = struct {
    allocator: std.mem.Allocator,
    pers: persistence.OfficePersistence,
    moments: moments_store.MomentStore,
    tags: tags_store.TagStore,
    collects: collects_store.CollectStore,

    pub fn init(allocator: std.mem.Allocator, db: anytype) OfficeService {
        return .{
            .allocator = allocator,
            .pers = persistence.OfficePersistence.init(allocator, db),
            .moments = moments_store.MomentStore.init(allocator, db),
            .tags = tags_store.TagStore.init(allocator, db),
            .collects = collects_store.CollectStore.init(allocator, db),
        };
    }

    pub fn createWorkMoment(self: *OfficeService, input: model.WorkMomentCreateInput) !model.WorkMoment {
        return self.moments.create(input);
    }

    pub fn deleteWorkMoment(self: *OfficeService, moment_id: []const u8, user_id: []const u8) bool {
        return self.moments.delete(moment_id, user_id);
    }

    pub fn getWorkMoment(self: *OfficeService, moment_id: []const u8) !?model.WorkMoment {
        return self.moments.get(moment_id);
    }

    pub fn getRecvWorkMoments(self: *OfficeService, allocator: std.mem.Allocator, user_id: []const u8, page: u32, size: u32) ![]model.WorkMoment {
        return self.moments.getRecvList(allocator, user_id, page, size);
    }

    pub fn getRecvWorkMomentsCount(self: *OfficeService, user_id: []const u8) !u32 {
        return self.moments.getRecvCount(user_id);
    }

    pub fn getSendWorkMoments(self: *OfficeService, allocator: std.mem.Allocator, target_user_id: []const u8, viewer_user_id: []const u8, page: u32, size: u32) ![]model.WorkMoment {
        return self.moments.getSendList(allocator, target_user_id, viewer_user_id, page, size);
    }

    pub fn likeWorkMoment(self: *OfficeService, moment_id: []const u8, user_id: []const u8, nickname: []const u8, face_url: []const u8) bool {
        return self.moments.like(moment_id, user_id, nickname, face_url);
    }

    pub fn unlikeWorkMoment(self: *OfficeService, moment_id: []const u8, user_id: []const u8) bool {
        return self.moments.unlike(moment_id, user_id);
    }

    pub fn addComment(self: *OfficeService, moment_id: []const u8, user_id: []const u8, nickname: []const u8, face_url: []const u8, reply_user_id: ?[]const u8, reply_nickname: ?[]const u8, reply_face_url: ?[]const u8, content: []const u8) bool {
        return self.moments.addComment(moment_id, user_id, nickname, face_url, reply_user_id, reply_nickname, reply_face_url, content);
    }

    pub fn deleteComment(self: *OfficeService, moment_id: []const u8, comment_id: []const u8) bool {
        return self.moments.deleteComment(moment_id, comment_id);
    }

    pub fn getUnreadWorkMomentsCount(self: *OfficeService, user_id: []const u8) u32 {
        return self.moments.getUnreadCount(user_id);
    }

    pub fn clearUnreadWorkMoments(self: *OfficeService, user_id: []const u8, read_type: i32) void {
        self.moments.clearUnread(user_id, read_type);
    }

    pub fn findRelevantWorkMoments(self: *OfficeService, allocator: std.mem.Allocator, user_id: []const u8, page: u32, size: u32) ![]model.WorkMoment {
        return self.moments.findRelevantWorkMoments(allocator, user_id, page, size);
    }

    pub fn getUserReadTime(self: *OfficeService, user_id: []const u8, read_type: model.ReadType) !i64 {
        return self.moments.getUserReadTime(user_id, read_type);
    }

    pub fn getTags(self: *OfficeService, allocator: std.mem.Allocator, user_id: []const u8) ![]model.Tag {
        return self.tags.getTags(allocator, user_id);
    }

    pub fn createTag(self: *OfficeService, input: model.TagCreateInput) !model.Tag {
        return self.tags.createTag(input);
    }

    pub fn deleteTag(self: *OfficeService, tag_id: []const u8) !bool {
        return self.tags.deleteTag(tag_id);
    }

    pub fn updateTag(self: *OfficeService, input: model.TagUpdateInput) !bool {
        return self.tags.updateTag(input);
    }

    pub fn addCollect(self: *OfficeService, user_id: []const u8, collect_type: []const u8, content: []const u8, uuid: []const u8) !model.Collect {
        return self.collects.addCollect(user_id, collect_type, content, uuid);
    }

    pub fn removeCollect(self: *OfficeService, user_id: []const u8, collect_ids: []const []const u8) !bool {
        return self.collects.removeCollect(user_id, collect_ids);
    }

    pub fn getCollects(self: *OfficeService, allocator: std.mem.Allocator, user_id: []const u8, collect_types: []const []const u8, page: u32, size: u32) ![]model.Collect {
        return self.collects.getCollects(allocator, user_id, collect_types, page, size);
    }

    pub fn getClientConfig(self: *OfficeService) !model.ClientConfig {
        return self.pers.getClientConfig();
    }
};
