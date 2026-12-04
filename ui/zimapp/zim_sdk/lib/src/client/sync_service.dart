import 'dart:math';

import '../db/local_db.dart';
import '../models/conversation_info.dart';
import '../models/group_info.dart';
import '../models/message.dart';
import '../models/user_info.dart';
import 'http_client.dart';

/// Server-backed incremental sync for friends, groups, conversations and
/// group members, plus history paging over `/msg/pull_msg_by_seq`.
///
/// Cursors (`version` / `versionID`) are persisted per scope in the local
/// SQLite `sync_state` table. When the backend answers `full: true` the local
/// cursor is too old, so the matching full-list endpoint is used as fallback
/// (unless the full snapshot was already embedded in the response).
class IncrementalSyncService {
  IncrementalSyncService({
    required this.http,
    ZimLocalDB? localDB,
  }) : localDB = localDB ?? ZimLocalDB();

  final ZimHttpTransport http;
  final ZimLocalDB localDB;

  // ─── Public incremental APIs ───

  Future<Map<String, dynamic>> incrementalFriends(String userID) async {
    final data = await _incremental(
      scope: 'friend:$userID',
      path: '/friend/get_incremental_friends',
      body: {'userID': userID},
      listKey: 'friendsInfo',
      fallbackPath: '/friend/get_friend_list',
      fallbackBody: {'userID': userID},
      fallbackListKey: 'friendsInfo',
    );
    await _applyFriends(data);
    await _saveCursor('friend:$userID', data);
    return data;
  }

  Future<Map<String, dynamic>> incrementalBlacks(String userID) async {
    final data = await _incremental(
      scope: 'black:$userID',
      path: '/friend/get_incremental_blacks',
      body: {'userID': userID},
      listKey: 'blacksInfo',
      fallbackPath: '/friend/get_black_list',
      fallbackBody: {'userID': userID},
      fallbackListKey: 'blacks',
    );
    await _applyBlacks(data, userID);
    await _saveCursor('black:$userID', data);
    return data;
  }

  Future<Map<String, dynamic>> incrementalJoinGroups(String userID) async {
    final data = await _incremental(
      scope: 'join_group:$userID',
      path: '/group/get_incremental_join_groups',
      body: {'userID': userID},
      listKey: 'groups',
      fallbackPath: '/group/get_joined_group_list',
      fallbackBody: {'userID': userID, 'fromUserID': userID},
      fallbackListKey: 'groups',
    );
    await _applyGroups(data);
    await _saveCursor('join_group:$userID', data);
    return data;
  }

  Future<Map<String, dynamic>> incrementalConversations(String userID) async {
    final data = await _incremental(
      scope: 'conversation:$userID',
      path: '/conversation/get_incremental_conversations',
      body: {'userID': userID},
      listKey: 'conversations',
      fallbackPath: '/conversation/get_sorted_conversation_list',
      fallbackBody: {'userID': userID},
      fallbackListKey: 'conversations',
    );
    await _applyConversations(data);
    await _saveCursor('conversation:$userID', data);
    return data;
  }

  Future<Map<String, dynamic>> incrementalGroupMembers(
    String groupID,
  ) async {
    final data = await _incremental(
      scope: 'group_member:$groupID',
      path: '/group/get_incremental_group_members',
      body: {'groupID': groupID},
      listKey: 'members',
      fallbackPath: '/group/get_group_member_list',
      fallbackBody: {'groupID': groupID, 'count': 100000},
      fallbackListKey: 'members',
    );
    await _applyGroupMembers(groupID, data);
    await _saveCursor('group_member:$groupID', data);
    return data;
  }

  /// Batch variant: `{userID, reqList:[{groupID,version,versionID}]}` →
  /// `{respList:{groupID:{...delta}}}`.
  ///
  /// Missing `version`/`versionID` fields are filled from the persisted
  /// per-group cursor.
  Future<Map<String, dynamic>> incrementalGroupMembersBatch(
    String userID,
    List<Map<String, dynamic>> reqList,
  ) async {
    final normalized = <Map<String, dynamic>>[];
    for (final raw in reqList) {
      final groupID = '${raw['groupID'] ?? ''}';
      if (groupID.isEmpty) continue;
      final cursor = await _readCursor('group_member:$groupID');
      final version = _asInt(raw['version']);
      final versionID = '${raw['versionID'] ?? ''}';
      normalized.add({
        'groupID': groupID,
        'version': version != 0 ? version : cursor.version,
        if ((versionID.isNotEmpty ? versionID : cursor.versionID).isNotEmpty)
          'versionID': versionID.isNotEmpty ? versionID : cursor.versionID,
      });
    }

    final data = await _post('/group/get_incremental_group_members_batch', {
      'userID': userID,
      'reqList': normalized,
    });

    final rawResp = data['respList'];
    if (rawResp is Map) {
      final out = <String, dynamic>{};
      for (final entry in rawResp.entries.toList()) {
        final groupID = '${entry.key}';
        if (entry.value is! Map) continue;
        final delta = Map<String, dynamic>.from(entry.value as Map);
        await _ensureGroupMemberSnapshot(groupID, delta);
        await _applyGroupMembers(groupID, delta);
        await _saveCursor('group_member:$groupID', delta);
        out[groupID] = delta;
      }
      data['respList'] = out;
    }
    return data;
  }

  /// Batch-syncs members of **all** joined groups, [batchSize] groups per
  /// request. Progress is reported as `done / total` groups after each chunk.
  ///
  /// A chunk that fails is retried through the lazy per-group endpoint
  /// ([incrementalGroupMembers]); per-chunk/per-group errors are returned
  /// instead of aborting the remaining groups.
  Future<List<String>> syncAllGroupMembers(
    String userID,
    List<String> groupIDs, {
    int batchSize = 50,
    void Function(int done, int total)? onProgress,
  }) async {
    final errors = <String>[];
    final ids = <String>[];
    final seen = <String>{};
    for (final id in groupIDs) {
      if (id.isNotEmpty && seen.add(id)) ids.add(id);
    }
    if (ids.isEmpty) {
      onProgress?.call(0, 0);
      return errors;
    }
    final size = batchSize <= 0 ? 50 : batchSize;
    for (var start = 0; start < ids.length; start += size) {
      final end = start + size < ids.length ? start + size : ids.length;
      final chunk = ids.sublist(start, end);
      try {
        await incrementalGroupMembersBatch(
          userID,
          [
            for (final gid in chunk) {'groupID': gid}
          ],
        );
      } catch (e) {
        errors.add('batch ${start + 1}-$end: $e');
        // Lazy fallback: one request per group so a single bad group does not
        // lose the rest of the chunk.
        for (final gid in chunk) {
          try {
            await incrementalGroupMembers(gid);
          } catch (e2) {
            errors.add('$gid: $e2');
          }
        }
      }
      onProgress?.call(end, ids.length);
    }
    return errors;
  }

  // ─── Full-list fallbacks / IDs ───

  Future<List<String>> fullFriendUserIDs(String userID) async {
    final data =
        await _post('/friend/get_full_friend_user_ids', {'userID': userID});
    return _stringIDs(data, const ['userIDs', 'friendUserIDs']);
  }

  Future<List<String>> fullJoinGroupIDs(String userID) async {
    final data =
        await _post('/group/get_full_join_group_ids', {'userID': userID});
    return _stringIDs(data, const ['groupIDs']);
  }

  Future<List<String>> fullConversationIDs(String userID) async {
    final data = await _post(
        '/conversation/get_full_conversation_ids', {'ownerUserID': userID});
    return _stringIDs(data, const ['conversationIDs']);
  }

  Future<List<String>> fullGroupMemberUserIDs(String groupID) async {
    final data = await _post(
        '/group/get_full_group_member_user_ids', {'groupID': groupID});
    return _stringIDs(data, const ['userIDs']);
  }

  // ─── Login sync orchestration ───

  /// Runs the whole post-login sync. Never throws: per-domain failures are
  /// collected in [SyncAllResult.errors] so a broken optional endpoint can
  /// not block login.
  ///
  /// Group members are synced for **every** joined group, batched through
  /// `/group/get_incremental_group_members_batch` in [groupMemberBatchSize]
  /// chunks (progress is reported between 55 and 85). A failed chunk falls
  /// back to the lazy per-group endpoint.
  Future<SyncAllResult> syncAll(
    String userID, {
    void Function(int progress)? onProgress,
    int groupMemberBatchSize = 50,
  }) async {
    final errors = <String>[];
    var fullConversations = false;

    Future<void> step(String name, Future<void> Function() run) async {
      try {
        await run();
      } catch (e) {
        errors.add('$name: $e');
      }
    }

    onProgress?.call(5);
    await step('friends', () => incrementalFriends(userID));
    onProgress?.call(20);
    await step('blacks', () => incrementalBlacks(userID));
    onProgress?.call(35);
    await step('joinGroups', () => incrementalJoinGroups(userID));

    onProgress?.call(55);
    await step('conversations', () async {
      final data = await incrementalConversations(userID);
      fullConversations = data['full'] == true;
    });

    onProgress?.call(55);
    await step('groupMembers', () async {
      final groups = await _joinedGroupIDs(userID);
      if (groups.isEmpty) {
        onProgress?.call(85);
        return;
      }
      final memberErrors = await syncAllGroupMembers(
        userID,
        groups,
        batchSize: groupMemberBatchSize,
        onProgress: (done, total) {
          final percent = total <= 0 ? 85 : 55 + (done * 30 ~/ total);
          onProgress?.call(percent.clamp(55, 85));
        },
      );
      for (final error in memberErrors) {
        errors.add('groupMembers: $error');
      }
    });

    onProgress?.call(85);
    await step('history', () => preloadRecentHistory(userID));

    onProgress?.call(100);
    return SyncAllResult(full: fullConversations, errors: errors);
  }

  /// Loads the newest page of history for the most recently active
  /// conversations so a fresh device does not open an empty chat page.
  Future<void> preloadRecentHistory(
    String userID, {
    int perConversation = 20,
    int maxConversations = 10,
  }) async {
    final rows = await localDB.getConversations();
    final conversations = <ConversationInfo>[];
    for (final row in rows) {
      try {
        final conv = ConversationInfo.fromJson(ZimLocalDB.camelizeRow(row));
        if (conv.conversationID.isNotEmpty) conversations.add(conv);
      } catch (_) {}
    }
    conversations.sort((a, b) =>
        (b.latestMsgSendTime ?? 0).compareTo(a.latestMsgSendTime ?? 0));

    for (final conv in conversations.take(maxConversations)) {
      final endSeq = conv.maxSeq ?? 0;
      if (endSeq <= 0) continue;
      final start = max(1, endSeq - perConversation + 1);
      await pullMessagesBySeqRange(conv.conversationID, start, endSeq);
    }
  }

  /// Pulls a contiguous seq range and caches the decoded messages.
  ///
  /// Returned newest-first, matching `AdvancedMessage.messageList` ordering.
  Future<List<Message>> pullMessagesBySeqRange(
    String conversationID,
    int startSeq,
    int endSeq,
  ) async {
    if (conversationID.isEmpty || endSeq < startSeq || startSeq < 1) {
      return const [];
    }
    // A very large range would blow up the request; clamp to 500 seqs.
    final begin = max(startSeq, endSeq - 499);
    final seqs = [for (var seq = begin; seq <= endSeq; seq++) seq];
    final data = await _post('/msg/pull_msg_by_seq', {
      'conversationID': conversationID,
      'seqList': seqs,
    });
    final messages = <Message>[];
    final raw = data['messages'];
    if (raw is List) {
      for (final item in raw.whereType<Map>()) {
        try {
          final message = Message.fromJson(Map<String, dynamic>.from(item));
          message.conversationID ??= conversationID;
          messages.add(message);
        } catch (_) {}
      }
    }
    messages.sort((a, b) => (b.seq ?? 0).compareTo(a.seq ?? 0));
    if (messages.isNotEmpty) {
      try {
        await localDB.insertMessages(messages.map((m) => m.toJson()).toList());
      } catch (_) {}
    }
    return messages;
  }

  // ─── Internals ───

  Future<Map<String, dynamic>> _incremental({
    required String scope,
    required String path,
    required Map<String, dynamic> body,
    required String listKey,
    required String fallbackPath,
    required Map<String, dynamic> fallbackBody,
    required String fallbackListKey,
  }) async {
    final cursor = await _readCursor(scope);
    final data = await _post(path, {
      ...body,
      'version': cursor.version,
      if (cursor.versionID.isNotEmpty) 'versionID': cursor.versionID,
    });

    if (data['full'] == true) {
      await _ensureSnapshot(
        data,
        listKey: listKey,
        fallbackPath: fallbackPath,
        fallbackBody: fallbackBody,
        fallbackListKey: fallbackListKey,
      );
    }
    return data;
  }

  Future<void> _ensureSnapshot(
    Map<String, dynamic> data, {
    required String listKey,
    required String fallbackPath,
    required Map<String, dynamic> fallbackBody,
    required String fallbackListKey,
  }) async {
    final embedded = data[listKey];
    if (embedded is List && embedded.isNotEmpty) return;

    final full = await _post(fallbackPath, fallbackBody);
    final list = full[fallbackListKey];
    if (list is List) {
      data[listKey] = list;
    } else if (listKey != fallbackListKey && full[listKey] is List) {
      data[listKey] = full[listKey];
    }
  }

  Future<void> _ensureGroupMemberSnapshot(
    String groupID,
    Map<String, dynamic> data,
  ) async {
    if (data['full'] != true) return;
    final embedded = data['members'];
    if (embedded is List && embedded.isNotEmpty) return;
    final full = await _post('/group/get_group_member_list', {
      'groupID': groupID,
      'count': 100000,
    });
    final list = full['members'];
    if (list is List) data['members'] = list;
  }

  /// Every group the user belongs to: the local cache unioned with the
  /// server's joined-group list. No cap — membership sync covers all groups.
  Future<List<String>> _joinedGroupIDs(String userID) async {
    final ids = <String>[];
    final seen = <String>{};
    void addAll(Iterable<String> values) {
      for (final id in values) {
        if (id.isNotEmpty && seen.add(id)) ids.add(id);
      }
    }

    try {
      final rows = await localDB.getGroups();
      addAll(rows.map((row) => '${row['group_id'] ?? ''}'));
    } catch (_) {}
    try {
      final data = await _post('/group/get_joined_group_list', {
        'userID': userID,
        'fromUserID': userID,
      });
      final list = data['groups'];
      if (list is List) {
        addAll(list.whereType<Map>().map((e) => '${e['groupID'] ?? ''}'));
      }
    } catch (_) {}
    return ids;
  }

  Future<void> _applyBlacks(
      Map<String, dynamic> data, String ownerUserID) async {
    try {
      final full = data['full'] == true;
      final merged = <String, Map<String, dynamic>>{};
      for (final item in [
        ..._mapList(data['blacksInfo']),
        ..._mapList(data['blacks']),
        ..._mapList(data['insert']),
        ..._mapList(data['update']),
      ]) {
        // Full-list fallback responses may nest the user profile.
        final nested = item['blackUserInfo'];
        final raw = nested is Map
            ? {
                ...Map<String, dynamic>.from(nested),
                if (item['userID'] != null) 'userID': item['userID'],
                if (item['nickname'] != null) 'nickname': item['nickname'],
                if (item['faceURL'] != null) 'faceURL': item['faceURL'],
                if (item['gender'] != null) 'gender': item['gender'],
                if (item['ownerUserID'] != null)
                  'ownerUserID': item['ownerUserID'],
                if (item['blockUserID'] != null)
                  'blockUserID': item['blockUserID'],
                if (item['operatorUserID'] != null)
                  'operatorUserID': item['operatorUserID'],
                if (item['createTime'] != null)
                  'createTime': item['createTime'],
                if (item['ex'] != null) 'ex': item['ex'],
              }
            : item;
        final black = BlacklistInfo.fromJson(raw);
        final blockUserID = black.blockUserID ?? black.userID ?? '';
        if (blockUserID.isEmpty) continue;
        merged[blockUserID] = {
          'ownerUserID': black.ownerUserID ?? ownerUserID,
          'blockUserID': blockUserID,
          'userID': black.userID ?? blockUserID,
          'nickname': black.nickname,
          'faceURL': black.faceURL,
          'gender': black.gender,
          'createTime': black.createTime ?? 0,
          'addSource': black.addSource,
          'operatorUserID': black.operatorUserID,
          'ex': black.ex,
        };
      }
      if (full) await localDB.clearBlacks();
      for (final id in _ids(data['delete'])) {
        await localDB.deleteBlack(id);
      }
      if (merged.isNotEmpty) {
        await localDB.insertBlacks(merged.values.toList());
      }
    } catch (_) {}
  }

  Future<void> _applyFriends(Map<String, dynamic> data) async {
    try {
      final full = data['full'] == true;
      final list = _mergeChanged(data, 'friendsInfo',
              (item) => '${item['friendUserID'] ?? item['userID'] ?? ''}')
          .map(FriendInfo.fromJson)
          .where((f) => (f.friendUserID ?? f.userID ?? '').isNotEmpty)
          .toList();
      if (full) await localDB.clearFriends();
      for (final id in _ids(data['delete'])) {
        await localDB.deleteFriend(id);
      }
      if (list.isNotEmpty) {
        await localDB.insertFriends(list.map((f) => f.toJson()).toList());
      }
    } catch (_) {}
  }

  Future<void> _applyGroups(Map<String, dynamic> data) async {
    try {
      final full = data['full'] == true;
      final list =
          _mergeChanged(data, 'groups', (item) => '${item['groupID'] ?? ''}')
              .map(GroupInfo.fromJson)
              .where((g) => g.groupID.isNotEmpty)
              .toList();
      if (full) await localDB.clearGroups();
      for (final id in _ids(data['delete'])) {
        await localDB.deleteGroup(id);
      }
      if (list.isNotEmpty) {
        await localDB.insertGroups(list.map((g) => g.toJson()).toList());
      }
    } catch (_) {}
  }

  Future<void> _applyConversations(Map<String, dynamic> data) async {
    try {
      final full = data['full'] == true;
      final list = _mergeChanged(data, 'conversations',
              (item) => '${item['conversationID'] ?? ''}')
          .map(ConversationInfo.fromJson)
          .where((c) => c.conversationID.isNotEmpty)
          .toList();
      if (full) await localDB.clearAllConversations();
      for (final id in _ids(data['delete'])) {
        await localDB.deleteConversation(id);
      }
      if (list.isNotEmpty) {
        await localDB.insertConversations(list.map((c) => c.toJson()).toList());
      }
    } catch (_) {}
  }

  Future<void> _applyGroupMembers(
      String groupID, Map<String, dynamic> data) async {
    try {
      final full = data['full'] == true;
      final list =
          _mergeChanged(data, 'members', (item) => '${item['userID'] ?? ''}')
              .map(GroupMembersInfo.fromJson)
              .where((m) => (m.userID ?? '').isNotEmpty)
              .toList();
      if (full) await localDB.deleteGroupMembers(groupID);
      for (final id in _ids(data['delete'])) {
        await localDB.deleteGroupMember(groupID, id);
      }
      if (list.isNotEmpty) {
        await localDB.insertGroupMembers(list.map((m) => m.toJson()).toList());
      }
    } catch (_) {}
  }

  Future<_SyncCursor> _readCursor(String scope) async {
    try {
      final row = await localDB.getSyncState(scope);
      if (row == null) return const _SyncCursor();
      return _SyncCursor(
        version: _asInt(row['version']),
        versionID: '${row['version_id'] ?? ''}',
      );
    } catch (_) {
      return const _SyncCursor();
    }
  }

  Future<void> _saveCursor(String scope, Map<String, dynamic> data) async {
    try {
      await localDB.setSyncState(
        scope,
        version: _asInt(data['version']),
        versionID: '${data['versionID'] ?? ''}',
        sortVersion: _asInt(data['sortVersion']),
      );
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _post(
      String path, Map<String, dynamic> body) async {
    final resp = await http
        .postRaw(path, data: body)
        .timeout(const Duration(seconds: 10));
    final errCode = _asInt(resp['errCode']);
    if (errCode != 0) {
      throw ZimSdkException(
          errCode, resp['errMsg']?.toString() ?? 'Unknown error');
    }
    final data = resp['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  static List<Map<String, dynamic>> _mapList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Merges the delta `insert`/`update` lists with the list field the backend
  /// also sends (`friendsInfo`, `blacksInfo`, `members`, ...).
  ///
  /// Non-full responses only expose *updated* rows in the named list — newly
  /// inserted entities travel exclusively through `insert` — so ignoring them
  /// silently loses entities until the next full sync.
  static List<Map<String, dynamic>> _mergeChanged(
    Map<String, dynamic> data,
    String listKey,
    String Function(Map<String, dynamic>) idOf,
  ) {
    final merged = <String, Map<String, dynamic>>{};
    for (final item in [
      ..._mapList(data[listKey]),
      ..._mapList(data['insert']),
      ..._mapList(data['update']),
    ]) {
      final id = idOf(item);
      if (id.isEmpty) continue;
      merged[id] = item;
    }
    return merged.values.toList();
  }

  static List<String> _ids(dynamic raw) {
    if (raw is! List) return const [];
    return raw.map((e) => '$e').where((e) => e.isNotEmpty).toList();
  }

  static List<String> _stringIDs(Map<String, dynamic> data, List<String> keys) {
    for (final key in keys) {
      final raw = data[key];
      if (raw is List) return _ids(raw);
    }
    return const [];
  }

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }
}

class _SyncCursor {
  const _SyncCursor({this.version = 0, this.versionID = ''});
  final int version;
  final String versionID;
}

/// Outcome of [IncrementalSyncService.syncAll].
class SyncAllResult {
  const SyncAllResult({required this.full, required this.errors});

  /// True when the conversation scope had to be fully re-synced.
  final bool full;

  /// Per-domain error descriptions (empty when every step succeeded).
  final List<String> errors;

  bool get isClean => errors.isEmpty;
}
