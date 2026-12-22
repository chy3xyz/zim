// RTC structs
pub const RtcParticipant = struct {
    user_id: []const u8,
    nickname: []const u8,
    joined_at: i64,
    is_muted: bool,
    is_video_on: bool,
};

pub const RtcMeeting = struct {
    room_id: []const u8,
    host_user_id: []const u8,
    meeting_name: []const u8,
    status: i32,
    create_time: i64,
    layout: i32,
    record_id: ?[]const u8,
};
