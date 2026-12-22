const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const config_mod = @import("../config/api.zig");

const persistence = @import("persistence.zig");
pub const BlockInfo = persistence.BlockInfo;
pub const BlockUserRow = persistence.BlockUserRow;
pub const blockUser = persistence.blockUser;
pub const unblockUser = persistence.unblockUser;
pub const searchBlocks = persistence.searchBlocks;
pub const countBlocks = persistence.countBlocks;
pub const setAllowRegister = persistence.setAllowRegister;
pub const userExists = persistence.userExists;
pub const ensureAdminUser = persistence.ensureAdminUser;
pub const AppVersion = persistence.AppVersion;
pub const addAppVersion = persistence.addAppVersion;
pub const updateAppVersion = persistence.updateAppVersion;
pub const deleteAppVersions = persistence.deleteAppVersions;
pub const listAppVersions = persistence.listAppVersions;
pub const countAppVersions = persistence.countAppVersions;
pub const DefaultEntry = persistence.DefaultEntry;
pub const addDefaultUsers = persistence.addDefaultUsers;
pub const removeDefaultUsers = persistence.removeDefaultUsers;
pub const listDefaultUsers = persistence.listDefaultUsers;
pub const countDefaultUsers = persistence.countDefaultUsers;
pub const addDefaultGroups = persistence.addDefaultGroups;
pub const removeDefaultGroups = persistence.removeDefaultGroups;
pub const listDefaultGroups = persistence.listDefaultGroups;
pub const countDefaultGroups = persistence.countDefaultGroups;
pub const NotificationAccount = persistence.NotificationAccount;
pub const addNotificationAccount = persistence.addNotificationAccount;
pub const updateNotificationAccount = persistence.updateNotificationAccount;
pub const removeNotificationAccount = persistence.removeNotificationAccount;
pub const listNotificationAccounts = persistence.listNotificationAccounts;
pub const countNotificationAccounts = persistence.countNotificationAccounts;
pub const deleteLogs = persistence.deleteLogs;
pub const IpForbiddenRow = persistence.IpForbiddenRow;
pub const IpForbiddenAdd = persistence.IpForbiddenAdd;
pub const addIpForbiddens = persistence.addIpForbiddens;
pub const deleteIpForbiddens = persistence.deleteIpForbiddens;
pub const searchIpForbiddens = persistence.searchIpForbiddens;
pub const countIpForbiddens = persistence.countIpForbiddens;
pub const getIpForbidden = persistence.getIpForbidden;
pub const UserIpLimitRow = persistence.UserIpLimitRow;
pub const UserIpPair = persistence.UserIpPair;
pub const addUserIpLimits = persistence.addUserIpLimits;
pub const deleteUserIpLimits = persistence.deleteUserIpLimits;
pub const searchUserIpLimits = persistence.searchUserIpLimits;
pub const countUserIpLimits = persistence.countUserIpLimits;
pub const InvitationRow = persistence.InvitationRow;
pub const addInvitationCodes = persistence.addInvitationCodes;
pub const genInvitationCodes = persistence.genInvitationCodes;
pub const deleteInvitationCodes = persistence.deleteInvitationCodes;
pub const searchInvitationCodes = persistence.searchInvitationCodes;
pub const countInvitationCodes = persistence.countInvitationCodes;
pub const AppletRow = persistence.AppletRow;
pub const AppletInput = persistence.AppletInput;
pub const addApplet = persistence.addApplet;
pub const AppletUpdateInput = persistence.AppletUpdateInput;
pub const updateApplet = persistence.updateApplet;
pub const deleteApplets = persistence.deleteApplets;
pub const searchApplets = persistence.searchApplets;
pub const countApplets = persistence.countApplets;
pub const latestAppVersion = persistence.latestAppVersion;
pub const KvRow = persistence.KvRow;
pub const setClientConfigs = persistence.setClientConfigs;
pub const deleteClientConfigs = persistence.deleteClientConfigs;
pub const getClientConfigMap = persistence.getClientConfigMap;
pub const DayCountRow = persistence.DayCountRow;
pub const newUserCountRange = persistence.newUserCountRange;
pub const loginUserCountRange = persistence.loginUserCountRange;
pub const AdminRow = persistence.AdminRow;
pub const AdminAuthRow = persistence.AdminAuthRow;
pub const ensureSuperAdminAccount = persistence.ensureSuperAdminAccount;
pub const getAdminByAccount = persistence.getAdminByAccount;
pub const getAdminByUserId = persistence.getAdminByUserId;
pub const isSuperAdmin = persistence.isSuperAdmin;
pub const isAdminUser = persistence.isAdminUser;
pub const addAdminAccount = persistence.addAdminAccount;
pub const deleteAdminAccounts = persistence.deleteAdminAccounts;
pub const searchAdminAccounts = persistence.searchAdminAccounts;
pub const countAdminAccounts = persistence.countAdminAccounts;
pub const AdminUpdateInput = persistence.AdminUpdateInput;
pub const updateAdminAccount = persistence.updateAdminAccount;
pub const setUserManagerLevel = persistence.setUserManagerLevel;
pub const changeAdminPasswordHash = persistence.changeAdminPasswordHash;
pub const ConfigDocRow = persistence.ConfigDocRow;
pub const getConfigDocument = persistence.getConfigDocument;
pub const setConfigDocument = persistence.setConfigDocument;
pub const deleteConfigDocument = persistence.deleteConfigDocument;
pub const clearConfigDocuments = persistence.clearConfigDocuments;
pub const getClientConfigValue = persistence.getClientConfigValue;
pub const configManagerEnabled = persistence.configManagerEnabled;
pub const setConfigManagerEnabled = persistence.setConfigManagerEnabled;

pub fn init() !void {
    // Seeding needs the zent pool, which is initialized after app.start().
    // main.zig calls ensureAdminSeed() explicitly at that point.
    std.log.info("AdminModule initialized", .{});
}

/// Seed/promote the built-in admin account (user_id `admin`, password =
/// effective admin secret — `[admin] secret` when set, otherwise the legacy
/// `[jwt] secret`). Rotating the credential rotates the admin password on the
/// next restart.
///
/// Refuses to create a known-credential administrator when the deployment
/// still uses a weak/default admin secret.
pub fn ensureAdminSeed() !void {
    const cfg = config_mod.getConfig();
    const admin_secret = config_mod.effectiveAdminSecret(cfg);
    if (admin_secret.len == 0) return;
    if (config_mod.isWeakJwtSecret(admin_secret)) {
        core.logWarn("[Admin] weak admin secret — admin account seeding disabled", .{});
        return;
    }
    var enc = zmodu.security.PasswordEncoder.init(core.getGlobalAllocator(), core.getIo());
    const hash = enc.encode(admin_secret) catch return;
    defer core.getGlobalAllocator().free(hash);
    try persistence.ensureAdminUser("admin", hash);
    // Mirror into admin_accounts (level 100 super admin) so the
    // /account/* multi-admin surface sees the seeded root account.
    persistence.ensureSuperAdminAccount("admin", "admin", hash) catch |err| {
        core.logJson(.{ .event = "admin_super_seed_failed", .module = "admin", .level = "warn", .err = @errorName(err) });
    };
    core.logInfo("[Admin] admin account seeded/updated", .{});
}

pub fn deinit() void {
    std.log.info("AdminModule deinitialized", .{});
}

pub fn isBlocked(user_id: []const u8) bool {
    return persistence.isBlocked(user_id);
}

pub fn getAllowRegister() bool {
    return persistence.getAllowRegister();
}

pub fn isIpRegisterForbidden(ip: []const u8) bool {
    return persistence.isIpRegisterForbidden(ip);
}

pub fn isIpLoginForbidden(ip: []const u8) bool {
    return persistence.isIpLoginForbidden(ip);
}

pub fn isUserIpLimited(user_id: []const u8, ip: []const u8) bool {
    return persistence.isUserIpLimited(user_id, ip);
}

pub fn needInvitationCodeRegister() bool {
    return persistence.needInvitationCodeRegister();
}

pub fn checkInvitationCodeUsable(code: []const u8) bool {
    return persistence.checkInvitationCodeUsable(code);
}

pub fn useInvitationCode(code: []const u8, user_id: []const u8) bool {
    return persistence.useInvitationCode(code, user_id);
}
