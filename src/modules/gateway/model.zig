// Response helper structs
pub const MemberInfo = struct {
    userID: []const u8,
    nickname: []const u8,
    faceURL: []const u8,
    departmentID: []const u8,
    departmentName: []const u8,
};

pub const UserElement = struct {
    user: struct {
        userId: []const u8,
        nickname: []const u8,
        faceUrl: []const u8,
        gender: i32,
    },
    members: []const MemberInfo,
};

pub const MemberUser = struct {
    member: MemberInfo,
    user: struct {
        userId: []const u8,
        nickname: []const u8,
        faceUrl: []const u8,
        gender: i32,
    },
};

pub const SearchResultItem = struct {
    userId: []const u8,
    nickname: []const u8,
    faceUrl: []const u8,
    gender: i32,
    members: []const MemberInfo,
};
