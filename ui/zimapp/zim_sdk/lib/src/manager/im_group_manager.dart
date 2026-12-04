import 'dart:convert';
import 'dart:developer';

import 'package:zim_sdk/zim_sdk.dart';

class GroupManager {
  final dynamic _channel;
  late OnGroupListener listener;

  GroupManager(this._channel);

  /// Group relationship listener
  Future setGroupListener(OnGroupListener listener) {
    this.listener = listener;
    return _channel.invokeMethod('setGroupListener', _buildParam({}));
  }

  /// Invite users to a group, allowing them to join without approval.
  /// [groupID] Group ID
  /// [userIDList] List of user IDs
  Future inviteUserToGroup({
    required String groupID,
    required List<String> userIDList,
    String? reason,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'inviteUserToGroup',
          _buildParam({
            'groupID': groupID,
            'userIDList': userIDList,
            'reason': reason,
            "operationID": Utils.checkOperationID(operationID),
          }));

  /// Remove group members
  /// [groupID] Group ID
  /// [userIDList] List of user IDs
  /// [reason] Reason for removal
  Future kickGroupMember({
    required String groupID,
    required List<String> userIDList,
    String? reason,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'kickGroupMember',
          _buildParam({
            'groupID': groupID,
            'userIDList': userIDList,
            'reason': reason,
            "operationID": Utils.checkOperationID(operationID),
          }));

  /// Query group member information
  /// [groupID] Group ID
  /// [userIDList] List of user IDs
  Future<List<GroupMembersInfo>> getGroupMembersInfo({
    required String groupID,
    required List<String> userIDList,
    String? operationID,
  }) =>
      _channel
          .invokeMethod(
              'getGroupMembersInfo',
              _buildParam({
                'groupID': groupID,
                'userIDList': userIDList,
                "operationID": Utils.checkOperationID(operationID),
              }))
          .then((value) =>
              Utils.toList(value, (map) => GroupMembersInfo.fromJson(map)));

  /// Paginate and retrieve the group member list
  /// [groupID] Group ID
  /// [filter] Member filter (0: All, 1: Group owner, 2: Administrator, 3: Regular member, 4: Admin + Regular member, 5: Group owner + Admin)
  /// [offset] Starting index
  /// [count] Total count
  Future<List<GroupMembersInfo>> getGroupMemberList({
    required String groupID,
    int filter = 0,
    int offset = 0,
    int count = 0,
    String? operationID,
  }) =>
      _channel
          .invokeMethod(
              'getGroupMemberList',
              _buildParam({
                'groupID': groupID,
                'filter': filter,
                'offset': offset,
                'count': count,
                'operationID': Utils.checkOperationID(operationID),
              }))
          .then((value) =>
              Utils.toList(value, (map) => GroupMembersInfo.fromJson(map)));

  /// Paginate and retrieve the group member list as a map
  /// [groupID] Group ID
  /// [filter] Member filter (0: All, 1: Group owner, 2: Administrator, 3: Regular member, 4: Admin + Regular member, 5: Group owner + Admin)
  /// [offset] Starting index
  /// [count] Total count
  Future<List<dynamic>> getGroupMemberListMap({
    required String groupID,
    int filter = 0,
    int offset = 0,
    int count = 0,
    String? operationID,
  }) =>
      _channel
          .invokeMethod(
              'getGroupMemberList',
              _buildParam({
                'groupID': groupID,
                'filter': filter,
                'offset': offset,
                'count': count,
                'operationID': Utils.checkOperationID(operationID),
              }))
          .then((value) => Utils.toListMap(value));

  /// Query the list of joined groups
  Future<List<GroupInfo>> getJoinedGroupList({String? operationID}) => _channel
      .invokeMethod(
          'getJoinedGroupList',
          _buildParam({
            'operationID': Utils.checkOperationID(operationID),
          }))
      .then((value) => Utils.toList(value, (map) => GroupInfo.fromJson(map)));

  Future<List<GroupInfo>> getJoinedGroupListPage(
          {String? operationID, int offset = 0, int count = 40}) =>
      _channel
          .invokeMethod(
              'getJoinedGroupListPage',
              _buildParam({
                'offset': offset,
                'count': count,
                'operationID': Utils.checkOperationID(operationID),
              }))
          .then(
              (value) => Utils.toList(value, (map) => GroupInfo.fromJson(map)));

  /// Query the list of joined groups
  Future<List<dynamic>> getJoinedGroupListMap({String? operationID}) => _channel
      .invokeMethod(
          'getJoinedGroupList',
          _buildParam({
            'operationID': Utils.checkOperationID(operationID),
          }))
      .then((value) => Utils.toListMap(value));

  /// Check if the user has joined a group
  /// [groupID] Group ID
  Future<bool> isJoinedGroup({
    required String groupID,
    String? operationID,
  }) =>
      _channel
          .invokeMethod(
              'isJoinGroup',
              _buildParam({
                'groupID': groupID,
                'operationID': Utils.checkOperationID(operationID),
              }))
          .then((value) => value == 'true' ? true : false);

  /// Create a new group
  /// [groupInfo] Group information
  /// [memberUserIDs] List of user IDs to add as initial members
  /// [adminUserIDs] List of user IDs to add as administrators
  /// [ownerUserID] User ID of the owner
  Future<GroupInfo> createGroup({
    required GroupInfo groupInfo,
    List<String> memberUserIDs = const [],
    List<String> adminUserIDs = const [],
    String? ownerUserID,
    String? operationID,
  }) =>
      _channel
          .invokeMethod(
              'createGroup',
              _buildParam({
                'groupInfo': groupInfo.toJson(),
                'memberUserIDs': memberUserIDs,
                'adminUserIDs': adminUserIDs,
                'ownerUserID': ownerUserID,
                'operationID': Utils.checkOperationID(operationID),
              }))
          .then((value) => value is GroupInfo
              ? value as GroupInfo
              : Utils.toObj<GroupInfo>(
                  value, (map) => GroupInfo.fromJson(map)));

  /// Edit group information
  Future<dynamic> setGroupInfo(
    GroupInfo groupInfo, {
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'setGroupInfo',
          _buildParam({
            'groupInfo': groupInfo.toJson(),
            'operationID': Utils.checkOperationID(operationID),
          }));

  /// Query group information
  Future<List<GroupInfo>> getGroupsInfo({
    required List<String> groupIDList,
    String? operationID,
  }) =>
      _channel
          .invokeMethod(
              'getGroupsInfo',
              _buildParam({
                'groupIDList': groupIDList,
                'operationID': Utils.checkOperationID(operationID),
              }))
          .then(
              (value) => Utils.toList(value, (map) => GroupInfo.fromJson(map)));

  /// Apply to join a group, requiring approval from an administrator or the group.
  /// [joinSource] 2: Invited, 3: Searched, 4: Using a QR code
  Future<dynamic> joinGroup(
          {required String groupID,
          String? reason,
          String? operationID,
          int joinSource = 3,
          String? ex}) =>
      _channel.invokeMethod(
          'joinGroup',
          _buildParam({
            'groupID': groupID,
            'reason': reason,
            'joinSource': joinSource,
            'ex': ex,
            'operationID': Utils.checkOperationID(operationID),
          }));

  /// Exit a group
  Future<dynamic> quitGroup({
    required String groupID,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'quitGroup',
          _buildParam({
            'groupID': groupID,
            'operationID': Utils.checkOperationID(operationID),
          }));

  // (Continuing the code)

  /// Transfer group ownership
  Future<dynamic> transferGroupOwner({
    required String groupID,
    required String userID,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'transferGroupOwner',
          _buildParam({
            'groupID': groupID,
            'userID': userID,
            'operationID': Utils.checkOperationID(operationID),
          }));

  /// Handle group membership applications received as a group owner or administrator
  Future<List<GroupApplicationInfo>> getGroupApplicationListAsRecipient({
    GetGroupApplicationListAsRecipientReq? req,
    String? operationID,
  }) {
    if (req != null && req.offset > 0) {
      assert(req.count > 0, 'count must be greater than 0');
    }
    return _channel
        .invokeMethod(
            'getGroupApplicationListAsRecipient',
            _buildParam({
              'req': req?.toJson() ?? {},
              "operationID": Utils.checkOperationID(operationID),
            }))
        .then((value) =>
            Utils.toList(value, (map) => GroupApplicationInfo.fromJson(map)));
  }

  /// Get the list of group membership applications sent by the user
  Future<List<GroupApplicationInfo>> getGroupApplicationListAsApplicant({
    GetGroupApplicationListAsApplicantReq? req,
    String? operationID,
  }) {
    if (req != null && req.offset > 0) {
      assert(req.count > 0, 'count must be greater than 0');
    }

    return _channel
        .invokeMethod(
            'getGroupApplicationListAsApplicant',
            _buildParam({
              'req': req?.toJson() ?? {},
              "operationID": Utils.checkOperationID(operationID),
            }))
        .then((value) =>
            Utils.toList(value, (map) => GroupApplicationInfo.fromJson(map)));
  }

  /// Accept a group membership application as an administrator or group owner
  /// Note: Membership applications require approval from administrators or the group.
  Future<dynamic> acceptGroupApplication({
    required String groupID,
    required String userID,
    String? handleMsg,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'acceptGroupApplication',
          _buildParam({
            'groupID': groupID,
            'userID': userID,
            'handleMsg': handleMsg,
            'operationID': Utils.checkOperationID(operationID),
          }));

  /// Refuse a group membership application as an administrator or group owner
  /// Note: Membership applications require approval from administrators or the group.
  Future<dynamic> refuseGroupApplication({
    required String groupID,
    required String userID,
    String? handleMsg,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'refuseGroupApplication',
          _buildParam({
            'groupID': groupID,
            'userID': userID,
            'handleMsg': handleMsg,
            'operationID': Utils.checkOperationID(operationID),
          }));

  // (Continuing the code)

  /// Dissolve a group
  /// [groupID] Group ID
  Future<dynamic> dismissGroup({
    required String groupID,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'dismissGroup',
          _buildParam({
            'groupID': groupID,
            'operationID': Utils.checkOperationID(operationID),
          }));

  /// Enable or disable group mute, preventing all group members from sending messages
  /// [groupID] Group ID
  /// [mute] true: Enable, false: Disable
  Future<dynamic> changeGroupMute({
    required String groupID,
    required bool mute,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'changeGroupMute',
          _buildParam({
            'groupID': groupID,
            'mute': mute,
            'operationID': Utils.checkOperationID(operationID),
          }));

  /// Mute a group member
  /// [groupID] Group ID
  /// [userID] Member ID to mute
  /// [seconds] Duration of the mute in seconds (set to 0 to unmute)
  Future<dynamic> changeGroupMemberMute({
    required String groupID,
    required String userID,
    int seconds = 0,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'changeGroupMemberMute',
          _buildParam({
            'groupID': groupID,
            'userID': userID,
            'seconds': seconds,
            'operationID': Utils.checkOperationID(operationID),
          }));

  /// Set the nickname of a group member
  /// [groupID] Group ID
  /// [userID] User ID of the group member
  /// [groupNickname] Group nickname
  @Deprecated('Use [setGroupMemberInfo] instead')
  Future<dynamic> setGroupMemberNickname({
    required String groupID,
    required String userID,
    String? groupNickname,
    String? operationID,
  }) {
    final req = SetGroupMemberInfo(
        groupID: groupID, userID: userID, nickname: groupNickname);

    return setGroupMemberInfo(groupMembersInfo: req, operationID: operationID);
  }

  /// Query a group
  /// [keywordList] Search keywords; currently, only one keyword is supported, and it cannot be empty.
  /// [isSearchGroupID] Whether to search by group ID (Note: cannot set both to false at the same time); defaults to false if not set.
  /// [isSearchGroupName] Whether to search by group name; defaults to false if not set.
  Future<List<GroupInfo>> searchGroups({
    List<String> keywordList = const [],
    bool isSearchGroupID = false,
    bool isSearchGroupName = false,
    String? operationID,
  }) async {
    final result = await _channel.invokeMethod(
      'searchGroups',
      _buildParam({
        'searchParam': {
          'keywordList': keywordList,
          'isSearchGroupID': isSearchGroupID,
          'isSearchGroupName': isSearchGroupName,
        },
        'operationID': Utils.checkOperationID(operationID),
      }),
    );

    return Utils.toList(result, (map) => GroupInfo.fromJson(map));
  }

  /// Full joined-group ID list (OpenIM `getFullJoinGroupIDs`).
  Future<List<String>> getFullJoinGroupIDs({String? operationID}) async {
    final value = await _channel.invokeMethod(
      'getFullJoinGroupIDs',
      _buildParam({'operationID': Utils.checkOperationID(operationID)}),
    );
    return _stringList(value, const ['groupIDs']);
  }

  /// Full member user ID list for one group.
  Future<List<String>> getFullGroupMemberUserIDs({
    required String groupID,
    String? operationID,
  }) async {
    final value = await _channel.invokeMethod(
      'getFullGroupMemberUserIDs',
      _buildParam({
        'groupID': groupID,
        'operationID': Utils.checkOperationID(operationID),
      }),
    );
    return _stringList(value, const ['userIDs']);
  }

  /// Incremental joined-group sync.
  Future<IncrementalSyncResult<GroupInfo>> getIncrementalJoinGroups({
    String? operationID,
  }) async {
    final value = await _channel.invokeMethod(
      'getIncrementalJoinGroups',
      _buildParam({'operationID': Utils.checkOperationID(operationID)}),
    );
    return IncrementalSyncResult.fromJson(
      _asMap(value),
      (json) => GroupInfo.fromJson(json),
      listKeys: const ['groups'],
    );
  }

  /// Incremental member sync for one group.
  Future<IncrementalSyncResult<GroupMembersInfo>> getIncrementalGroupMembers({
    required String groupID,
    String? operationID,
  }) async {
    final value = await _channel.invokeMethod(
      'getIncrementalGroupMembers',
      _buildParam({
        'groupID': groupID,
        'operationID': Utils.checkOperationID(operationID),
      }),
    );
    return IncrementalSyncResult.fromJson(
      _asMap(value),
      (json) => GroupMembersInfo.fromJson(json),
      listKeys: const ['members'],
    );
  }

  /// Batch incremental member sync (OpenIM
  /// `getIncrementalGroupMembersBatch`).
  Future<Map<String, IncrementalSyncResult<GroupMembersInfo>>>
      getIncrementalGroupMembersBatch({
    required List<GroupMemberSyncRequest> reqList,
    String? operationID,
  }) async {
    final value = await _channel.invokeMethod(
      'getIncrementalGroupMembersBatch',
      _buildParam({
        'reqList': reqList.map((e) => e.toJson()).toList(),
        'operationID': Utils.checkOperationID(operationID),
      }),
    );
    final data = _asMap(value);
    final rawResp = data['respList'];
    final out = <String, IncrementalSyncResult<GroupMembersInfo>>{};
    if (rawResp is Map) {
      for (final entry in rawResp.entries) {
        final delta = entry.value;
        if (delta is! Map) continue;
        out['${entry.key}'] = IncrementalSyncResult.fromJson(
          Map<String, dynamic>.from(delta),
          (json) => GroupMembersInfo.fromJson(json),
          listKeys: const ['members'],
        );
      }
    }
    return out;
  }

  Future<void> _syncJoinedGroupList() async {
    const pageSize = 100;
    var offset = 0;
    const maxPages = 10000;

    for (var i = 0; i < maxPages; i++) {
      final temp =
          await getJoinedGroupListPage(offset: offset, count: pageSize);

      if (temp.length < pageSize) {
        break;
      }

      offset += temp.length;
    }
  }

  /// Set group member role
  /// [groupID] Group ID
  /// [userID] User ID of the group member
  /// [roleLevel] Role level; see [GroupRoleLevel]
  @Deprecated('Use [setGroupMemberInfo] instead')
  Future<dynamic> setGroupMemberRoleLevel({
    required String groupID,
    required String userID,
    required int roleLevel,
    String? operationID,
  }) {
    final req = SetGroupMemberInfo(
        groupID: groupID, userID: userID, roleLevel: roleLevel);

    return setGroupMemberInfo(groupMembersInfo: req, operationID: operationID);
  }

  /// Get a group member list based on join time
  Future<List<GroupMembersInfo>> getGroupMemberListByJoinTime({
    required String groupID,
    int offset = 0,
    int count = 0,
    int joinTimeBegin = 0,
    int joinTimeEnd = 0,
    List<String> filterUserIDList = const [],
    String? operationID,
  }) =>
      _channel
          .invokeMethod(
              'getGroupMemberListByJoinTimeFilter',
              _buildParam({
                'groupID': groupID,
                'offset': offset,
                'count': count,
                'joinTimeBegin': joinTimeBegin,
                'joinTimeEnd': joinTimeEnd,
                'excludeUserIDList': filterUserIDList,
                'operationID': Utils.checkOperationID(operationID),
              }))
          .then((value) =>
              Utils.toList(value, (map) => GroupMembersInfo.fromJson(map)));

  /// Set group verification for joining
  /// [groupID] Group ID
  /// [needVerification] Verification setting; see [GroupVerification] class
  @Deprecated('Use [setGroupInfo] instead')
  Future<dynamic> setGroupVerification({
    required String groupID,
    required int needVerification,
    String? operationID,
  }) {
    final req = GroupInfo(groupID: groupID, needVerification: needVerification);

    return setGroupInfo(req, operationID: operationID);
  }

  /// Allow/disallow members to add friends through the group
  /// [groupID] Group ID
  /// [status] 0: Disable, 1: Enable
  @Deprecated('Use [setGroupInfo] instead')
  Future<dynamic> setGroupLookMemberInfo({
    required String groupID,
    required int status,
    String? operationID,
  }) {
    final req = GroupInfo(groupID: groupID, lookMemberInfo: status);

    return setGroupInfo(req, operationID: operationID);
  }

  /// Allow/disallow members to add friends through the group
  /// [groupID] Group ID
  /// [status] 0: Disable, 1: Enable
  @Deprecated('Use [setGroupInfo] instead')
  Future<dynamic> setGroupApplyMemberFriend({
    required String groupID,
    required int status,
    String? operationID,
  }) {
    final req = GroupInfo(groupID: groupID, applyMemberFriend: status);

    return setGroupInfo(req, operationID: operationID);
  }

  /// Search for group members
  /// [groupID] Group ID
  /// [keywordList] Search keywords; currently, only one keyword is supported, and it cannot be empty.
  /// [isSearchUserID] Whether to search by member ID
  /// [isSearchMemberNickname] Whether to search by member nickname
  /// [offset] Start index
  /// [count] Total count to retrieve
  Future<List<GroupMembersInfo>> searchGroupMembers({
    required String groupID,
    List<String> keywordList = const [],
    bool isSearchUserID = false,
    bool isSearchMemberNickname = false,
    int offset = 0,
    int count = 40,
    bool ensureLocalDataSynced = true,
    String? operationID,
  }) async {
    if (ensureLocalDataSynced) {
      final synced = await checkGroupMemberFullSync(groupID);

      if (!synced) {
        await _syncGroupMembersList(groupID);
      }
    }

    return _channel
        .invokeMethod(
            'searchGroupMembers',
            _buildParam({
              'searchParam': {
                'groupID': groupID,
                'keywordList': keywordList,
                'isSearchUserID': isSearchUserID,
                'isSearchMemberNickname': isSearchMemberNickname,
                'offset': offset,
                'count': count,
              },
              'operationID': Utils.checkOperationID(operationID),
            }))
        .then((value) =>
            Utils.toList(value, (map) => GroupMembersInfo.fromJson(map)));
  }

  Future<void> _syncGroupMembersList(String groupID) async {
    const pageSize = 100;
    var offset = 0;
    const maxPages = 100;

    for (var i = 0; i < maxPages; i++) {
      final temp = await getGroupMemberList(
          groupID: groupID, offset: offset, count: pageSize);

      if (temp.length < pageSize) {
        break;
      }

      offset += temp.length;
    }
  }

  /// Query a group
  /// [groupID] Group ID
  /// [keywordList] Search keyword, currently only supports searching with one keyword, and it cannot be empty
  /// [isSearchUserID] Whether to search member IDs with the keyword
  /// [isSearchMemberNickname] Whether to search member nicknames with the keyword
  /// [offset] Starting index
  /// [count] Total number to retrieve each time
  Future<List<dynamic>> searchGroupMembersListMap({
    required String groupID,
    List<String> keywordList = const [],
    bool isSearchUserID = false,
    bool isSearchMemberNickname = false,
    int offset = 0,
    int count = 40,
    bool ensureLocalDataSynced = true,
    String? operationID,
  }) async {
    if (ensureLocalDataSynced) {
      final synced = await checkGroupMemberFullSync(groupID);

      if (!synced) {
        await _syncGroupMembersList(groupID);
      }
    }

    return _channel
        .invokeMethod(
            'searchGroupMembers',
            _buildParam({
              'searchParam': {
                'groupID': groupID,
                'keywordList': keywordList,
                'isSearchUserID': isSearchUserID,
                'isSearchMemberNickname': isSearchMemberNickname,
                'offset': offset,
                'count': count,
              },
              'operationID': Utils.checkOperationID(operationID),
            }))
        .then((value) => Utils.toListMap(value));
  }

  /// Modify the GroupMemberInfo ex field
  Future<dynamic> setGroupMemberInfo({
    required SetGroupMemberInfo groupMembersInfo,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'setGroupMemberInfo',
          _buildParam({
            'info': groupMembersInfo.toJson(),
            'operationID': Utils.checkOperationID(operationID),
          }));

  Future<dynamic> getUsersInGroup(
    String groupID,
    List<String> userIDs, {
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'getUsersInGroup',
          _buildParam({
            'groupID': groupID,
            'userIDs': userIDs,
            'operationID': Utils.checkOperationID(operationID),
          }));

  Future<bool> checkGroupMemberFullSync(
    String groupID, {
    String? operationID,
  }) async {
    final result = await _channel.invokeMethod(
        'checkGroupMemberFullSync',
        _buildParam({
          'groupID': groupID,
          'operationID': Utils.checkOperationID(operationID),
        }));

    final map = jsonDecode(result) as Map<String, dynamic>?;

    if (map != null) {
      return map['IsFullSync'];
    }

    return false;
  }

  Future<bool> checkLocalGroupFullSync({
    String? operationID,
  }) async {
    final result = await _channel.invokeMethod(
        'checkLocalGroupFullSync',
        _buildParam({
          'operationID': Utils.checkOperationID(operationID),
        }));

    final map = jsonDecode(result) as Map<String, dynamic>?;

    if (map != null) {
      return map['IsFullSync'];
    }

    return false;
  }

  Future deleteGroupRequests({
    required List<DeleteGroupRequest> groupRequests,
    String? operationID,
  }) async {
    return _channel.invokeMethod(
        'deleteGroupRequests',
        _buildParam({
          'req': {
            'groupRequests': groupRequests.map((e) => e.toJson()).toList(),
          },
          'operationID': Utils.checkOperationID(operationID),
        }));
  }

  Future<int> getGroupApplicationUnhandledCount(
    GetGroupApplicationUnhandledCountReq req, {
    String? operationID,
  }) async {
    final value = await _channel.invokeMethod(
      'getGroupApplicationUnhandledCount',
      _buildParam({
        'req': req.toJson(),
        'operationID': Utils.checkOperationID(operationID),
      }),
    );
    return value is int ? value : int.tryParse('$value') ?? 0;
  }

  static Map _buildParam(Map<String, dynamic> param) {
    param["ManagerName"] = "groupManager";
    param = Utils.cleanMap(param);
    log('param: $param');

    return param;
  }

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  static List<String> _stringList(dynamic value, List<String> keys) {
    if (value is List) {
      return value.map((e) => '$e').where((e) => e.isNotEmpty).toList();
    }
    if (value is Map) {
      for (final key in keys) {
        final raw = value[key];
        if (raw is List) {
          return raw.map((e) => '$e').where((e) => e.isNotEmpty).toList();
        }
      }
    }
    return const [];
  }
}
