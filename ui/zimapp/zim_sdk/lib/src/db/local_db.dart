import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

class ZimLocalDB {
  static final ZimLocalDB _instance = ZimLocalDB._internal();
  factory ZimLocalDB() => _instance;
  ZimLocalDB._internal();

  Database? _db;

  Future<void> init() async {
    if (_db != null) return;
    final String path;
    if (kIsWeb) {
      // Browsers persist the database in IndexedDB; there is no filesystem
      // path from path_provider.
      databaseFactory = databaseFactoryFfiWeb;
      path = 'zim_sdk.db';
    } else {
      final dir = await getApplicationDocumentsDirectory();
      path = join(dir.path, 'zim_sdk.db');
    }
    _db = await openDatabase(
      path,
      version: 3,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS conversations (
            conversation_id TEXT PRIMARY KEY,
            conversation_type INTEGER,
            user_id TEXT,
            group_id TEXT,
            show_name TEXT,
            face_url TEXT,
            recv_msg_opt INTEGER DEFAULT 0,
            unread_count INTEGER DEFAULT 0,
            latest_msg TEXT,
            latest_msg_send_time INTEGER DEFAULT 0,
            draft_text TEXT,
            draft_text_time INTEGER DEFAULT 0,
            is_pinned INTEGER DEFAULT 0,
            is_private_chat INTEGER DEFAULT 0,
            group_at_type INTEGER DEFAULT 0,
            attached_info TEXT,
            ex TEXT,
            msg_destruct_time INTEGER DEFAULT 0,
            is_msg_destruct INTEGER DEFAULT 0,
            max_seq INTEGER DEFAULT 0,
            min_seq INTEGER DEFAULT 0,
            has_read_seq INTEGER DEFAULT 0,
            sync_offset INTEGER DEFAULT 0,
            sync_offset_t INTEGER DEFAULT 0
          )
        ''');
        await db.execute(
            'CREATE INDEX idx_conv_time ON conversations(latest_msg_send_time DESC)');
        await db
            .execute('CREATE INDEX idx_conv_user ON conversations(user_id)');
        await db
            .execute('CREATE INDEX idx_conv_group ON conversations(group_id)');

        await db.execute('''
          CREATE TABLE IF NOT EXISTS messages (
            client_msg_id TEXT PRIMARY KEY,
            server_msg_id TEXT,
            conversation_id TEXT,
            seq INTEGER DEFAULT 0,
            send_id TEXT,
            recv_id TEXT,
            group_id TEXT,
            sender_platform_id INTEGER DEFAULT 0,
            sender_nickname TEXT,
            sender_face_url TEXT,
            session_type INTEGER DEFAULT 1,
            msg_from INTEGER DEFAULT 0,
            content_type INTEGER DEFAULT 101,
            content TEXT,
            status INTEGER DEFAULT 1,
            send_time INTEGER DEFAULT 0,
            create_time INTEGER DEFAULT 0,
            attached_info TEXT,
            ex TEXT,
            is_read INTEGER DEFAULT 0,
            has_reaction INTEGER DEFAULT 0
          )
        ''');
        await db.execute(
            'CREATE INDEX idx_msg_send_time ON messages(send_time DESC)');
        await db.execute('CREATE INDEX idx_msg_send_id ON messages(send_id)');
        await db.execute('CREATE INDEX idx_msg_recv_id ON messages(recv_id)');
        await db.execute('CREATE INDEX idx_msg_group ON messages(group_id)');
        await db
            .execute('CREATE INDEX idx_msg_session ON messages(session_type)');
        await db.execute(
            'CREATE INDEX idx_msg_content_type ON messages(content_type)');
        await db
            .execute('CREATE INDEX idx_msg_server ON messages(server_msg_id)');
        await db.execute(
            'CREATE INDEX idx_msg_conversation ON messages(conversation_id)');

        await db.execute('''
          CREATE TABLE IF NOT EXISTS friends (
            user_id TEXT PRIMARY KEY,
            remark TEXT,
            create_time INTEGER DEFAULT 0,
            add_source INTEGER DEFAULT 0,
            operator_user_id TEXT,
            nickname TEXT,
            face_url TEXT,
            ex TEXT,
            is_pinned INTEGER DEFAULT 0,
            attached_info TEXT
          )
        ''');
        await db
            .execute('CREATE INDEX idx_friend_nickname ON friends(nickname)');

        await db.execute('''
          CREATE TABLE IF NOT EXISTS groups (
            group_id TEXT PRIMARY KEY,
            group_name TEXT,
            notification TEXT,
            introduction TEXT,
            face_url TEXT,
            create_time INTEGER DEFAULT 0,
            status INTEGER DEFAULT 0,
            creator_user_id TEXT,
            group_type INTEGER DEFAULT 0,
            owner_user_id TEXT,
            member_count INTEGER DEFAULT 0,
            ex TEXT,
            attached_info TEXT,
            need_verification INTEGER DEFAULT 0,
            look_member_info INTEGER DEFAULT 0,
            apply_member_friend INTEGER DEFAULT 0,
            notification_update_time INTEGER DEFAULT 0,
            notification_user_id TEXT
          )
        ''');
        await db.execute('CREATE INDEX idx_group_name ON groups(group_name)');

        await db.execute('''
          CREATE TABLE IF NOT EXISTS group_members (
            group_id TEXT,
            user_id TEXT,
            nickname TEXT,
            face_url TEXT,
            role_level INTEGER DEFAULT 1,
            join_time INTEGER DEFAULT 0,
            join_source INTEGER DEFAULT 0,
            operator_user_id TEXT,
            ex TEXT,
            attached_info TEXT,
            group_nickname TEXT,
            user_group_face_url TEXT,
            PRIMARY KEY (group_id, user_id)
          )
        ''');
        await db.execute(
            'CREATE INDEX idx_member_group ON group_members(group_id)');
        await db
            .execute('CREATE INDEX idx_member_user ON group_members(user_id)');
        await db.execute(
            'CREATE INDEX idx_member_nickname ON group_members(nickname)');

        await _createBlacksTable(db);
        await _createSyncStateTable(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          // v2: conversation_id on cached messages (history paging / read
          // receipts) and the incremental sync cursors.
          try {
            await db.execute(
                'ALTER TABLE messages ADD COLUMN conversation_id TEXT');
          } catch (_) {
            // Column already exists (fresh install or retried migration).
          }
          try {
            await db.execute(
                'CREATE INDEX IF NOT EXISTS idx_msg_conversation ON messages(conversation_id)');
          } catch (_) {}
          await _createSyncStateTable(db);
        }
        if (oldVersion < 3) {
          // v3: local blacklist mirror so the blacklist UI can render from
          // cache before the network answers.
          await _createBlacksTable(db);
        }
      },
    );
  }

  Future<void> _createBlacksTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS blacks (
        owner_user_id TEXT,
        block_user_id TEXT,
        user_id TEXT,
        nickname TEXT,
        face_url TEXT,
        gender INTEGER DEFAULT 0,
        create_time INTEGER DEFAULT 0,
        add_source INTEGER DEFAULT 0,
        operator_user_id TEXT,
        ex TEXT,
        updated_at INTEGER DEFAULT 0,
        PRIMARY KEY (owner_user_id, block_user_id)
      )
    ''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_black_block ON blacks(block_user_id)');
  }

  Future<void> _createSyncStateTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_state (
        scope TEXT PRIMARY KEY,
        version INTEGER DEFAULT 0,
        version_id TEXT,
        sort_version INTEGER DEFAULT 0,
        updated_at INTEGER DEFAULT 0
      )
    ''');
  }

  Database get db {
    if (_db == null) throw StateError('DB not initialized');
    return _db!;
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }

  // ─── Helpers: sqflite can't bind nested Map/List values — store them as
  // JSON strings on insert and restore them on read. ───
  static String _toSnake(String k) {
    // clientMsgID -> client_msg_id (handle the ID/URL-style acronyms)
    var s = k.replaceAllMapped(
        RegExp(r'[A-Z][a-z]'), (m) => '_${m.group(0)!.toLowerCase()}');
    s = s.replaceAllMapped(
        RegExp(r'[A-Z]{2,}'), (m) => '_${m.group(0)!.toLowerCase()}');
    return s;
  }

  static String _toCamel(String k) {
    // client_msg_id -> clientMsgID
    var s = k.replaceAllMapped(
        RegExp(r'_([a-z])'), (m) => m.group(1)!.toUpperCase());
    return s.replaceAll(RegExp(r'Id$'), 'ID');
  }

  /// Renames a raw SQLite row (snake_case) into the camelCase shape expected
  /// by [Message.fromJson] / [ConversationInfo.fromJson].
  ///
  /// Storage keeps snake_case because the same helper serializes API payloads;
  /// this conversion is only needed on local-cache read paths.
  static Map<String, dynamic> camelizeRow(Map<String, dynamic> row) => {
        for (final entry in row.entries) _toCamel(entry.key): entry.value,
      };

  Map<String, dynamic> _serialize(Map<String, dynamic> data) {
    final out = <String, dynamic>{};
    for (final e in data.entries) {
      final v = e.value;
      if (v is bool) {
        // sqflite only binds num/String/Uint8List; bool columns are INTEGER.
        out[_toSnake(e.key)] = v ? 1 : 0;
      } else {
        out[_toSnake(e.key)] = (v is Map || v is List) ? jsonEncode(v) : v;
      }
    }
    return out;
  }

  final _columnCache = <String, Set<String>>{};

  Future<Set<String>> _columns(String table) async {
    if (_columnCache.containsKey(table)) return _columnCache[table]!;
    final rows = await _db!.rawQuery('PRAGMA table_info($table)');
    final cols = rows.map((r) => r['name'] as String).toSet();
    _columnCache[table] = cols;
    return cols;
  }

  Future<Map<String, dynamic>> _forInsert(
      String table, Map<String, dynamic> data) async {
    final cols = await _columns(table);
    return _serialize(data)..removeWhere((k, v) => !cols.contains(k));
  }

  Map<String, dynamic> _deserialize(Map<String, dynamic> row) {
    final out = <String, dynamic>{};
    for (final e in row.entries) {
      final v = e.value;
      if (v is String && (v.startsWith('{') || v.startsWith('['))) {
        try {
          out[_toCamel(e.key)] = jsonDecode(v);
          continue;
        } catch (_) {}
      }
      out[_toCamel(e.key)] = v;
    }
    return out;
  }

  // ─── Conversations ───
  Future<void> insertConversation(Map<String, dynamic> data) async {
    await db.insert('conversations', await _forInsert('conversations', data),
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> insertConversations(List<Map<String, dynamic>> list) async {
    final batch = db.batch();
    for (final data in list) {
      batch.insert('conversations', await _forInsert('conversations', data),
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getConversations() async {
    return db.query('conversations', orderBy: 'latest_msg_send_time DESC');
  }

  Future<Map<String, dynamic>?> getConversation(String conversationID) async {
    final list = await db.query('conversations',
        where: 'conversation_id = ?', whereArgs: [conversationID]);
    return list.isNotEmpty ? list.first : null;
  }

  Future<void> deleteConversation(String conversationID) async {
    await db.delete('conversations',
        where: 'conversation_id = ?', whereArgs: [conversationID]);
  }

  Future<void> clearAllConversations() async {
    await db.delete('conversations');
  }

  // ─── Messages ───
  Future<void> insertMessage(Map<String, dynamic> data) async {
    await db.insert('messages', await _forInsert('messages', data),
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> insertMessages(List<Map<String, dynamic>> list) async {
    final batch = db.batch();
    for (final data in list) {
      batch.insert('messages', await _forInsert('messages', data),
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getMessages({
    String? conversationID,
    String? sendID,
    String? recvID,
    String? groupID,
    int? sessionType,
    int? contentType,
    int limit = 100,
    int offset = 0,
  }) async {
    final where = <String>[];
    final whereArgs = <dynamic>[];

    if (conversationID != null) {
      where.add('conversation_id = ?');
      whereArgs.add(conversationID);
    }
    if (sendID != null) {
      where.add('send_id = ?');
      whereArgs.add(sendID);
    }
    if (recvID != null) {
      where.add('recv_id = ?');
      whereArgs.add(recvID);
    }
    if (groupID != null) {
      where.add('group_id = ?');
      whereArgs.add(groupID);
    }
    if (sessionType != null) {
      where.add('session_type = ?');
      whereArgs.add(sessionType);
    }
    if (contentType != null) {
      where.add('content_type = ?');
      whereArgs.add(contentType);
    }

    return db.query(
      'messages',
      where: where.isNotEmpty ? where.join(' AND ') : null,
      whereArgs: whereArgs.isNotEmpty ? whereArgs : null,
      orderBy: 'send_time DESC',
      limit: limit,
      offset: offset,
    );
  }

  Future<List<Map<String, dynamic>>> searchMessages(String keyword,
      {int limit = 100}) async {
    return db.query(
      'messages',
      where: 'content LIKE ?',
      whereArgs: ['%$keyword%'],
      orderBy: 'send_time DESC',
      limit: limit,
    );
  }

  Future<void> deleteMessage(String clientMsgID) async {
    await db.delete('messages',
        where: 'client_msg_id = ?', whereArgs: [clientMsgID]);
  }

  Future<Map<String, dynamic>?> getMessage(String clientMsgID) async {
    final rows = await db.query('messages',
        where: 'client_msg_id = ?', whereArgs: [clientMsgID], limit: 1);
    return rows.isNotEmpty ? rows.first : null;
  }

  /// Resolves a cached message by its conversation + seq (legacy recall frames
  /// only carry those two fields).
  Future<Map<String, dynamic>?> getMessageBySeq(
      String conversationID, int seq) async {
    final rows = await db.query(
      'messages',
      where: 'conversation_id = ? AND seq = ?',
      whereArgs: [conversationID, seq],
      limit: 1,
    );
    return rows.isNotEmpty ? rows.first : null;
  }

  /// Marks cached messages as read by clientMsgID (group read receipts).
  Future<void> markMessagesReadByIDs(List<String> clientMsgIDs) async {
    if (clientMsgIDs.isEmpty) return;
    // SQLite caps variables per statement (999 by default); chunk to stay safe.
    const chunkSize = 400;
    for (var start = 0; start < clientMsgIDs.length; start += chunkSize) {
      final end = start + chunkSize < clientMsgIDs.length
          ? start + chunkSize
          : clientMsgIDs.length;
      final chunk = clientMsgIDs.sublist(start, end);
      final placeholders = List.filled(chunk.length, '?').join(',');
      await db.rawUpdate(
        'UPDATE messages SET is_read = 1 '
        'WHERE client_msg_id IN ($placeholders) AND is_read = 0',
        chunk,
      );
    }
  }

  Future<void> updateMessage(
      String clientMsgID, Map<String, dynamic> fields) async {
    final values = _serialize(fields);
    if (values.isEmpty) return;
    await db.update('messages', values,
        where: 'client_msg_id = ?', whereArgs: [clientMsgID]);
  }

  Future<void> markConversationMessagesReadThrough(
      String conversationID, int seq) async {
    await db.update(
      'messages',
      {'is_read': 1},
      where: 'conversation_id = ? AND seq <= ? AND is_read = 0',
      whereArgs: [conversationID, seq],
    );
  }

  Future<void> deleteMessagesByConversation(
      String sendID, String recvID) async {
    await db.delete(
      'messages',
      where: '(send_id = ? AND recv_id = ?) OR (send_id = ? AND recv_id = ?)',
      whereArgs: [sendID, recvID, recvID, sendID],
    );
  }

  Future<void> markMessagesAsRead(String sendID, String recvID) async {
    await db.update(
      'messages',
      {'is_read': 1},
      where: 'send_id = ? AND recv_id = ? AND is_read = 0',
      whereArgs: [sendID, recvID],
    );
  }

  // ─── Friends ───
  Future<void> insertFriend(Map<String, dynamic> data) async {
    await db.insert('friends', await _forInsert('friends', data),
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> insertFriends(List<Map<String, dynamic>> list) async {
    final batch = db.batch();
    for (final data in list) {
      batch.insert('friends', await _forInsert('friends', data),
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getFriends() async {
    return db.query('friends');
  }

  Future<List<Map<String, dynamic>>> searchFriends(String keyword) async {
    return db.query(
      'friends',
      where: 'nickname LIKE ? OR remark LIKE ? OR user_id LIKE ?',
      whereArgs: ['%$keyword%', '%$keyword%', '%$keyword%'],
    );
  }

  Future<void> deleteFriend(String userID) async {
    await db.delete('friends', where: 'user_id = ?', whereArgs: [userID]);
  }

  Future<void> clearFriends() async {
    await db.delete('friends');
  }

  // ─── Blacklist ───
  Future<void> insertBlack(Map<String, dynamic> data) async {
    await db.insert('blacks', await _forInsert('blacks', data),
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> insertBlacks(List<Map<String, dynamic>> list) async {
    final batch = db.batch();
    for (final data in list) {
      batch.insert('blacks', await _forInsert('blacks', data),
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getBlacks() async {
    return db.query('blacks', orderBy: 'create_time DESC');
  }

  Future<void> deleteBlack(String blockUserID) async {
    await db
        .delete('blacks', where: 'block_user_id = ?', whereArgs: [blockUserID]);
  }

  Future<void> clearBlacks() async {
    await db.delete('blacks');
  }

  // ─── Groups ───
  Future<void> insertGroup(Map<String, dynamic> data) async {
    await db.insert('groups', await _forInsert('groups', data),
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> insertGroups(List<Map<String, dynamic>> list) async {
    final batch = db.batch();
    for (final data in list) {
      batch.insert('groups', await _forInsert('groups', data),
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getGroups() async {
    return db.query('groups');
  }

  Future<Map<String, dynamic>?> getGroup(String groupID) async {
    final list =
        await db.query('groups', where: 'group_id = ?', whereArgs: [groupID]);
    return list.isNotEmpty ? list.first : null;
  }

  Future<void> deleteGroup(String groupID) async {
    await db.delete('groups', where: 'group_id = ?', whereArgs: [groupID]);
  }

  // ─── Group members ───
  Future<void> insertGroupMember(Map<String, dynamic> data) async {
    await db.insert('group_members', await _forInsert('group_members', data),
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> insertGroupMembers(List<Map<String, dynamic>> list) async {
    final batch = db.batch();
    for (final data in list) {
      batch.insert('group_members', await _forInsert('group_members', data),
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getGroupMembers(String groupID) async {
    return db
        .query('group_members', where: 'group_id = ?', whereArgs: [groupID]);
  }

  Future<void> deleteGroupMember(String groupID, String userID) async {
    await db.delete('group_members',
        where: 'group_id = ? AND user_id = ?', whereArgs: [groupID, userID]);
  }

  Future<void> deleteGroupMembers(String groupID) async {
    await db
        .delete('group_members', where: 'group_id = ?', whereArgs: [groupID]);
  }

  Future<void> clearGroups() async {
    await db.delete('groups');
  }

  // ─── Incremental sync cursors ───
  Future<Map<String, dynamic>?> getSyncState(String scope) async {
    final rows = await db.query('sync_state',
        where: 'scope = ?', whereArgs: [scope], limit: 1);
    return rows.isNotEmpty ? rows.first : null;
  }

  Future<void> setSyncState(
    String scope, {
    required int version,
    String? versionID,
    int sortVersion = 0,
  }) async {
    await db.insert(
      'sync_state',
      {
        'scope': scope,
        'version': version,
        'version_id': versionID ?? '',
        'sort_version': sortVersion,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
