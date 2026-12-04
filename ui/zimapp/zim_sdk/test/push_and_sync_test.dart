import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:zim_sdk/zim_sdk.dart';
import 'package:zim_sdk/src/client/method_channel.dart';
import 'package:zim_sdk/src/client/sync_service.dart';
import 'package:zim_sdk/src/db/local_db.dart';

/// Unit tests for the realtime push pipeline and the incremental sync
/// protocol. A fake HTTP transport replaces the backend; the local SQLite
/// cache runs through sqflite's FFI factory so version persistence and cache
/// updates are exercised for real.
void main() {
  late FakeHttpTransport http;
  late ZimSdkMethodChannel channel;

  setUpAll(() async {
    PathProviderPlatform.instance = _FakePathProvider();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await ZimLocalDB().init();
  });

  setUp(() async {
    final db = ZimLocalDB().db;
    for (final table in const [
      'conversations',
      'messages',
      'friends',
      'blacks',
      'groups',
      'group_members',
      'sync_state',
    ]) {
      await db.delete(table);
    }
    http = FakeHttpTransport();
    channel = ZimSdkMethodChannel(http: http, syncOnLogin: false);
  });

  Future<void> login([String userID = 'user-a']) async {
    http.handlers['/user/get_users_info'] = (_) => {
          'usersInfo': [_userInfo(userID)]
        };
    await channel.invokeMethod('login', {
      'ManagerName': 'imManager',
      'userID': userID,
      'token': 'token-$userID',
    });
  }

  group('2001 push dispatch', () {
    test('normal message → recvNewMessage + conversation listeners', () async {
      await login();
      final received = <Message>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onRecvNewMessage = received.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });

      final newConversations = <ConversationInfo>[];
      final changed = <ConversationInfo>[];
      await channel.invokeMethod('setConversationListener', {
        'ManagerName': 'conversationManager',
        'listener': OnConversationListener(
          onNewConversation: newConversations.addAll,
          onConversationChanged: changed.addAll,
        ),
      });
      http.handlers['/conversation/get_sorted_conversation_list'] = (_) => {
            'conversations': [
              _conversationJson(
                'si_user-a_user-b',
                userID: 'user-b',
                maxSeq: 7,
                unread: 1,
                latestContent: 'hello',
              )
            ],
          };

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'si_user-a_user-b',
          messages: [
            _msgData(
              sendID: 'user-b',
              recvID: 'user-a',
              clientMsgID: 'c-1',
              serverMsgID: 's-1',
              seq: 7,
              contentType: MessageType.text,
              content: '{"content":"hello"}',
            )
          ],
        ),
      });

      expect(received, hasLength(1));
      expect(received.single.textElem?.content, 'hello');
      expect(received.single.conversationID, 'si_user-a_user-b');
      expect(newConversations.map((e) => e.conversationID),
          contains('si_user-a_user-b'));
      expect(
          changed.map((e) => e.conversationID), contains('si_user-a_user-b'));
    });

    test('notificationMsgs → tips go to recvNewMessage and group listener',
        () async {
      await login();
      final received = <Message>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onRecvNewMessage = received.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });

      final joined = <GroupInfo>[];
      await channel.invokeMethod('setGroupListener', {
        'ManagerName': 'groupManager',
        'listener': OnGroupListener(onJoinedGroupAdded: joined.add),
      });
      http.handlers['/group/get_groups_info'] = (_) => {
            'groupInfos': [_groupJson('group-1')],
          };
      http.handlers['/group/get_group_members_info'] = (_) => {
            'members': [
              {'groupID': 'group-1', 'userID': 'user-a', 'roleLevel': 2}
            ],
          };

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_group-1',
          notifications: [
            _msgData(
              sendID: 'system',
              recvID: '',
              groupID: 'group-1',
              clientMsgID: 'n-1',
              seq: 1,
              sessionType: 3,
              contentType: MessageType.groupCreatedNotification,
              content:
                  '{"groupID":"group-1","groupName":"G1","creatorUserID":"user-a"}',
            )
          ],
        ),
      });

      expect(received, hasLength(1));
      expect(received.single.contentType, MessageType.groupCreatedNotification);
      expect(joined, hasLength(1));
      expect(joined.single.groupID, 'group-1');
      expect(joined.single.groupName, 'G1');
    });

    test('2101 revoke_notification → onNewRecvMessageRevoked only', () async {
      await login();
      final received = <Message>[];
      final revoked = <RevokedInfo>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onRecvNewMessage = received.add;
      advanced.onNewRecvMessageRevoked = revoked.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_user-a_user-b',
          notifications: [
            _msgData(
              sendID: 'user-b',
              recvID: 'user-a',
              clientMsgID: 'revoke-1',
              seq: 2,
              sessionType: 3,
              contentType: MessageType.revokeMessageNotification,
              content:
                  '{"clientMsgID":"c-1","serverMsgID":"s-1","revokeTime":1700000000123,"adminRevoke":false}',
            )
          ],
        ),
      });

      expect(received, isEmpty,
          reason: 'revocations are delivered through the dedicated listener');
      expect(revoked, hasLength(1));
      expect(revoked.single.clientMsgID, 'c-1');
      expect(revoked.single.revokerID, 'user-b');
      expect(revoked.single.revokeTime, 1700000000123);
    });

    test('2200 read receipt → onRecvC2CReadReceipt + local is_read', () async {
      await login();
      await ZimLocalDB().db.insert('messages', {
        'client_msg_id': 'c-1',
        'server_msg_id': 's-1',
        'conversation_id': 'si_user-a_user-b',
        'seq': 3,
        'send_id': 'user-a',
        'recv_id': 'user-b',
        'session_type': 1,
        'content_type': MessageType.text,
        'content': '{"content":"hi"}',
        'send_time': 1700000000000,
        'is_read': 0,
      });

      final receipts = <List<ReadReceiptInfo>>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onRecvC2CReadReceipt = receipts.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_user-a_user-b',
          notifications: [
            _msgData(
              sendID: 'user-b',
              recvID: 'user-a',
              clientMsgID: 'receipt-1',
              seq: 1,
              sessionType: 3,
              contentType: MessageType.readReceiptNotification,
              content: '{"conversationID":"si_user-a_user-b","hasReadSeq":3}',
            )
          ],
        ),
      });

      expect(receipts, hasLength(1));
      final info = receipts.single.single;
      expect(info.userID, 'user-b');
      expect(info.msgIDList, contains('c-1'));
      final row = await ZimLocalDB()
          .db
          .query('messages', where: 'client_msg_id = ?', whereArgs: ['c-1']);
      expect(row.single['is_read'], 1);
    });
  });

  group('login sync ordering', () {
    test('runs incremental sync before login returns and caches history',
        () async {
      final events = <String>[];
      final syncChannel = ZimSdkMethodChannel(http: http, syncOnLogin: true);
      await syncChannel.invokeMethod('setConversationListener', {
        'ManagerName': 'conversationManager',
        'listener': OnConversationListener(
          onSyncServerStart: (reinstall) => events.add('start'),
          onSyncServerProgress: (progress) => events.add('progress:$progress'),
          onSyncServerFinish: (reinstall) => events.add('finish'),
          onSyncServerFailed: (reinstall) => events.add('failed'),
        ),
      });

      http.handlers['/user/get_users_info'] = (_) => {
            'usersInfo': [_userInfo('user-a')]
          };
      http.handlers['/friend/get_incremental_friends'] = (_) => {
            'version': 1,
            'versionID': 'fv1',
            'full': true,
            'friendsInfo': const [],
          };
      http.handlers['/friend/get_incremental_blacks'] = (_) => {
            'version': 1,
            'versionID': 'bv1',
            'full': true,
            'blacksInfo': const [],
          };
      http.handlers['/group/get_incremental_join_groups'] = (_) => {
            'version': 1,
            'versionID': 'gv1',
            'full': true,
            'groups': const [],
          };
      http.handlers['/conversation/get_incremental_conversations'] = (_) => {
            'version': 2,
            'versionID': 'cv2',
            'full': true,
            'conversations': [
              _conversationJson(
                'si_user-a_user-b',
                userID: 'user-b',
                maxSeq: 2,
                unread: 1,
                latestContent: 'hi',
              )
            ],
          };
      http.handlers['/msg/pull_msg_by_seq'] = (body) {
        final seqs = (body['seqList'] as List).cast<int>();
        return {
          'messages': [
            for (final seq in seqs)
              {
                'clientMsgID': 'c$seq',
                'sendID': 'user-b',
                'recvID': 'user-a',
                'conversationID': 'si_user-a_user-b',
                'sessionType': 1,
                'contentType': MessageType.text,
                'content': '{"content":"hi"}',
                'seq': seq,
                'sendTime': 1700000000000 + seq,
                'status': MessageStatus.succeeded,
              }
          ],
        };
      };

      await syncChannel.invokeMethod('login', {
        'ManagerName': 'imManager',
        'userID': 'user-a',
        'token': 'token-user-a',
      });

      expect(events.first, 'start');
      expect(events.last, 'finish');
      expect(events.where((e) => e.startsWith('progress:')), isNotEmpty);

      final convs = await ZimLocalDB().getConversations();
      expect(
          convs.map((c) => c['conversation_id']), contains('si_user-a_user-b'));
      final messages = await ZimLocalDB().db.query('messages');
      expect(messages, isNotEmpty,
          reason: 'the newest history page is preloaded during login');
      final cursor = await ZimLocalDB().getSyncState('conversation:user-a');
      expect(cursor?['version'], 2);
      expect(cursor?['version_id'], 'cv2');
    });
  });

  group('incremental sync', () {
    test('friend delta applies insert/delete and persists version', () async {
      await login();
      await ZimLocalDB().insertFriend({
        'userID': 'gone',
        'friendUserID': 'gone',
        'nickname': 'Gone',
      });

      http.handlers['/friend/get_incremental_friends'] = (_) => {
            'version': 11,
            'versionID': 'v1',
            'full': false,
            'delete': ['gone'],
            'insert': [_friendJson('user-b')],
            'update': const [],
            'sortVersion': 2,
            'friendsInfo': [_friendJson('user-b')],
          };

      final manager = FriendshipManager(channel);
      final first = await manager.getIncrementalFriends();

      expect(first.version, 11);
      expect(first.versionID, 'v1');
      expect(first.full, isFalse);
      expect(first.items.map((f) => f.friendUserID), contains('user-b'));
      expect(first.deletedIDs, contains('gone'));

      final friends = await ZimLocalDB().getFriends();
      expect(friends.map((f) => f['user_id']), contains('user-b'));
      expect(friends.map((f) => f['user_id']), isNot(contains('gone')));

      // Second call must resume from the persisted cursor.
      http.handlers['/friend/get_incremental_friends'] = (_) => {
            'version': 12,
            'versionID': 'v2',
            'full': false,
            'delete': const [],
            'insert': const [],
            'update': const [],
            'friendsInfo': const [],
          };
      await manager.getIncrementalFriends();

      final requests = http.requests
          .where((r) => r.path == '/friend/get_incremental_friends')
          .toList();
      expect(requests, hasLength(2));
      expect(requests.last.body['version'], 11);
      expect(requests.last.body['versionID'], 'v1');
    });

    test('full=true falls back to the full friend list endpoint', () async {
      await login();
      http.handlers['/friend/get_incremental_friends'] = (_) => {
            'version': 20,
            'versionID': 'v20',
            'full': true,
            // no friendsInfo snapshot in the delta
          };
      http.handlers['/friend/get_friend_list'] = (_) => {
            'friendsInfo': [_friendJson('user-c')],
          };

      final result = await FriendshipManager(channel).getIncrementalFriends();

      expect(result.full, isTrue);
      expect(result.items.map((f) => f.friendUserID), contains('user-c'));
      expect(http.requests.any((r) => r.path == '/friend/get_friend_list'),
          isTrue);
    });

    test('group member batch handles respList and persists per-group cursor',
        () async {
      await login();
      http.handlers['/group/get_incremental_group_members_batch'] = (_) => {
            'respList': {
              'group-1': {
                'version': 5,
                'versionID': 'gv1',
                'full': false,
                'delete': const [],
                'insert': [
                  {
                    'groupID': 'group-1',
                    'userID': 'user-b',
                    'nickname': 'B',
                    'roleLevel': 1,
                  }
                ],
                'update': const [],
                'members': const [],
              }
            }
          };

      final manager = GroupManager(channel);
      final first = await manager.getIncrementalGroupMembersBatch(reqList: [
        const GroupMemberSyncRequest(groupID: 'group-1'),
      ]);
      expect(first['group-1'], isNotNull);
      expect(first['group-1']!.items.map((m) => m.userID), contains('user-b'));

      await manager.getIncrementalGroupMembersBatch(reqList: [
        const GroupMemberSyncRequest(groupID: 'group-1'),
      ]);
      final requests = http.requests
          .where((r) => r.path == '/group/get_incremental_group_members_batch')
          .toList();
      final lastReqList = (requests.last.body['reqList'] as List).first as Map;
      expect(lastReqList['groupID'], 'group-1');
      expect(lastReqList['version'], 5);
      expect(lastReqList['versionID'], 'gv1');
    });

    test('conversation delta applies rows and parses maxSeq', () async {
      await login();
      http.handlers['/conversation/get_incremental_conversations'] = (_) => {
            'version': 3,
            'versionID': 'cv1',
            'full': true,
            'delete': const [],
            'insert': const [],
            'update': const [],
            'conversations': [
              _conversationJson(
                'si_user-a_user-b',
                userID: 'user-b',
                maxSeq: 9,
                unread: 2,
                latestContent: 'yo',
              )
            ],
          };

      final result =
          await ConversationManager(channel).getIncrementalConversations();

      expect(result.full, isTrue);
      expect(result.items, hasLength(1));
      expect(result.items.single.conversationID, 'si_user-a_user-b');
      expect(result.items.single.maxSeq, 9);
      expect(result.items.single.unreadCount, 2);

      final rows = await ZimLocalDB().getConversations();
      expect(rows.single['conversation_id'], 'si_user-a_user-b');
      expect(rows.single['max_seq'], 9);
    });

    test('full ID endpoints return the server lists', () async {
      await login();
      http.handlers['/friend/get_full_friend_user_ids'] = (_) => {
            'userIDs': ['user-b']
          };
      http.handlers['/group/get_full_join_group_ids'] = (_) => {
            'groupIDs': ['group-1']
          };
      http.handlers['/conversation/get_full_conversation_ids'] = (_) => {
            'conversationIDs': ['si_user-a_user-b']
          };

      expect(
          await FriendshipManager(channel).getFullFriendUserIDs(), ['user-b']);
      expect(await GroupManager(channel).getFullJoinGroupIDs(), ['group-1']);
      expect(await ConversationManager(channel).getFullConversationIDs(),
          ['si_user-a_user-b']);
    });
  });

  group('history paging', () {
    test('getAdvancedHistoryMessageList pages over pull_msg_by_seq', () async {
      await login();
      await ZimLocalDB().insertConversation({
        'conversationID': 'si_user-a_user-b',
        'conversationType': 1,
        'userID': 'user-b',
        'maxSeq': 120,
        'minSeq': 1,
      });
      http.handlers['/msg/pull_msg_by_seq'] = (body) {
        final seqs = (body['seqList'] as List).cast<int>();
        return {
          'messages': [
            for (final seq in seqs)
              {
                'clientMsgID': 'c$seq',
                'serverMsgID': 's$seq',
                'conversationID': 'si_user-a_user-b',
                'sendID': 'user-a',
                'recvID': 'user-b',
                'sessionType': 1,
                'contentType': MessageType.text,
                'content': '{"content":"m$seq"}',
                'seq': seq,
                'sendTime': 1700000000000 + seq,
                'status': MessageStatus.succeeded,
              }
          ],
        };
      };

      final manager = MessageManager(channel);
      final first = await manager.getAdvancedHistoryMessageList(
        conversationID: 'si_user-a_user-b',
        count: 20,
      );
      expect(first.messageList, hasLength(20));
      expect(first.messageList!.first.seq, 120);
      expect(first.messageList!.last.seq, 101);
      expect(first.isEnd, isFalse);

      final second = await manager.getAdvancedHistoryMessageList(
        conversationID: 'si_user-a_user-b',
        count: 20,
        startMsg: first.messageList!.last,
      );
      expect(second.messageList, hasLength(20));
      expect(second.messageList!.first.seq, 100);
      expect(second.messageList!.last.seq, 81);

      final requests =
          http.requests.where((r) => r.path == '/msg/pull_msg_by_seq').toList();
      final firstSeqs = (requests.first.body['seqList'] as List).cast<int>();
      expect(firstSeqs.first, 101);
      expect(firstSeqs.last, 120);
      final secondSeqs = (requests.last.body['seqList'] as List).cast<int>();
      expect(secondSeqs.first, 81);
      expect(secondSeqs.last, 100);
    });
  });

  group('client gap closure: read receipts + group applications', () {
    test('2155 group read receipt → onRecvGroupReadReceipt + local is_read',
        () async {
      await login();
      await ZimLocalDB().db.insert('messages', {
        'client_msg_id': 'g-msg-1',
        'conversation_id': 'sg_group-1',
        'seq': 5,
        'send_id': 'user-a',
        'group_id': 'group-1',
        'session_type': 2,
        'content_type': MessageType.text,
        'content': '{"content":"group hi"}',
        'send_time': 1700000000000,
        'is_read': 0,
      });

      final receipts = <GroupMessageReceipt>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onRecvGroupReadReceipt = receipts.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });
      http.handlers['/msg/get_group_message_read_num'] = (body) => {
            'readNum': body['clientMsgID'] == 'g-msg-1' ? 2 : 1,
            'unreadNum': body['clientMsgID'] == 'g-msg-1' ? 3 : 4,
          };

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_group-1',
          notifications: [
            _msgData(
              sendID: 'user-b',
              groupID: 'group-1',
              clientMsgID: 'receipt-2155',
              seq: 1,
              sessionType: 3,
              contentType: MessageType.groupHasReadReceiptNotification,
              content:
                  '{"groupID":"group-1","msgIDList":["g-msg-1","g-msg-2"]}',
            )
          ],
        ),
      });

      expect(receipts, hasLength(1));
      final receipt = receipts.single;
      expect(receipt.conversationID, 'sg_group-1');
      expect(receipt.groupMessageReadInfo.map((e) => e.clientMsgID),
          ['g-msg-1', 'g-msg-2']);
      // Counters come from the backend, not the (deliberately small) push.
      expect(receipt.groupMessageReadInfo[0].hasReadCount, 2);
      expect(receipt.groupMessageReadInfo[0].unreadCount, 3);
      expect(receipt.groupMessageReadInfo[1].hasReadCount, 1);
      expect(receipt.groupMessageReadInfo[1].unreadCount, 4);
      expect(
          http.requests
              .where((r) => r.path == '/msg/get_group_message_read_num')
              .length,
          2);
      final row = await ZimLocalDB().db.query('messages',
          where: 'client_msg_id = ?', whereArgs: ['g-msg-1']);
      expect(row.single['is_read'], 1);
    });

    test('getGroupMessageReadMembers maps reader page + counters', () async {
      await login();
      http.handlers['/msg/get_group_message_read_members'] = (body) => {
            'total': 2,
            'hasReadCount': 2,
            'unreadCount': 1,
            'readMembers': [
              {
                'userID': 'user-b',
                'nickname': 'Bob',
                'faceURL': 'https://cdn/b.png',
                'readTime': 1700000000123,
              },
              {
                'userID': 'user-c',
                'nickname': 'Carol',
                'faceURL': '',
                'readTime': 1700000000456,
              },
            ],
          };

      final page = await MessageManager(channel)
          .getGroupMessageReadMembers('group-1', 'g-msg-1', page: 2, size: 1);

      final request = http.requests
          .lastWhere((r) => r.path == '/msg/get_group_message_read_members');
      expect(request.body['groupID'], 'group-1');
      expect(request.body['clientMsgID'], 'g-msg-1');
      expect(request.body['page'], 2);
      expect(request.body['size'], 1);

      expect(page.total, 2);
      expect(page.hasReadCount, 2);
      expect(page.unreadCount, 1);
      expect(page.readMembers.map((e) => e.userID), ['user-b', 'user-c']);
      expect(page.readMembers.first.nickname, 'Bob');
      expect(page.readMembers.first.faceURL, 'https://cdn/b.png');
      expect(page.readMembers.first.readTime, 1700000000123);
    });

    test('1503 join application → onGroupApplicationAdded', () async {
      await login();
      final added = <GroupApplicationInfo>[];
      await channel.invokeMethod('setGroupListener', {
        'ManagerName': 'groupManager',
        'listener': OnGroupListener(onGroupApplicationAdded: added.add),
      });

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_group-1',
          notifications: [
            _msgData(
              sendID: 'user-b',
              groupID: 'group-1',
              clientMsgID: 'apply-1503',
              seq: 1,
              sessionType: 3,
              contentType: MessageType.joinGroupApplicationNotification,
              content:
                  '{"groupID":"group-1","applicantUserID":"user-b","reqMsg":"let me in","handleResult":0}',
            )
          ],
        ),
      });

      expect(added, hasLength(1));
      expect(added.single.groupID, 'group-1');
      expect(added.single.userID, 'user-b');
      expect(added.single.reqMsg, 'let me in');
      expect(added.single.handleResult, 0);
    });

    test('1505 accepted → onGroupApplicationAccepted + joined groups refresh',
        () async {
      await login();
      final accepted = <GroupApplicationInfo>[];
      final joined = <GroupInfo>[];
      final listener = OnGroupListener(
        onGroupApplicationAccepted: accepted.add,
        onJoinedGroupAdded: joined.add,
      );
      await channel.invokeMethod('setGroupListener', {
        'ManagerName': 'groupManager',
        'listener': listener,
      });
      http.handlers['/group/get_groups_info'] = (_) => {
            'groupInfos': [_groupJson('group-1')],
          };
      http.handlers['/group/get_incremental_join_groups'] = (_) => {
            'version': 9,
            'versionID': 'gv9',
            'full': false,
            'delete': const [],
            'update': const [],
            // Newly joined groups travel through `insert`, not `groups`.
            'insert': [_groupJson('group-2')],
            'groups': const [],
          };

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_group-1',
          notifications: [
            _msgData(
              sendID: 'user-admin',
              groupID: 'group-1',
              clientMsgID: 'accepted-1505',
              seq: 1,
              sessionType: 3,
              contentType: MessageType.groupApplicationAcceptedNotification,
              content:
                  '{"groupID":"group-1","userID":"user-a","handleResult":1}',
            )
          ],
        ),
      });

      expect(accepted, hasLength(1));
      expect(accepted.single.groupID, 'group-1');
      expect(accepted.single.userID, 'user-a');
      expect(accepted.single.handleResult, 1);
      expect(joined.map((g) => g.groupID), contains('group-1'));
      expect(
        http.requests
            .any((r) => r.path == '/group/get_incremental_join_groups'),
        isTrue,
        reason: 'accepted application must refresh the joined group cache',
      );
      final cached = await ZimLocalDB().getGroup('group-2');
      expect(cached, isNotNull,
          reason: 'insert-only join deltas must land in the group cache');
    });

    test('1506 rejected → onGroupApplicationRejected', () async {
      await login();
      final rejected = <GroupApplicationInfo>[];
      await channel.invokeMethod('setGroupListener', {
        'ManagerName': 'groupManager',
        'listener': OnGroupListener(onGroupApplicationRejected: rejected.add),
      });

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_group-1',
          notifications: [
            _msgData(
              sendID: 'user-admin',
              groupID: 'group-1',
              clientMsgID: 'rejected-1506',
              seq: 1,
              sessionType: 3,
              contentType: MessageType.groupApplicationRejectedNotification,
              content:
                  '{"groupID":"group-1","userID":"user-a","handleResult":0}',
            )
          ],
        ),
      });

      expect(rejected, hasLength(1));
      expect(rejected.single.groupID, 'group-1');
      expect(rejected.single.userID, 'user-a');
      expect(rejected.single.handleResult, 0);
    });
  });

  group('legacy JSON recall frame', () {
    test('isRecall frame → revoke callback + cache marker', () async {
      await login();
      await ZimLocalDB().db.insert('messages', {
        'client_msg_id': 'c-1',
        'conversation_id': 'si_user-a_user-b',
        'seq': 5,
        'send_id': 'user-b',
        'recv_id': 'user-a',
        'session_type': 1,
        'content_type': MessageType.text,
        'content': '{"content":"to be recalled"}',
        'send_time': 1700000000000,
        'is_read': 0,
      });

      final revoked = <RevokedInfo>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onNewRecvMessageRevoked = revoked.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': jsonEncode({
          'conversationID': 'si_user-a_user-b',
          'seq': 5,
          'isRecall': true,
        }),
      });

      expect(revoked, hasLength(1));
      expect(revoked.single.clientMsgID, 'c-1');
      expect(revoked.single.sourceMessageSendID, 'user-b');

      final row = await ZimLocalDB().getMessage('c-1');
      expect(row?['content_type'], MessageType.revokeMessageNotification);
      expect(row?['content'], contains('c-1'));
    });

    test('dedupes with the 2101 notification (both arrival orders)', () async {
      await login();
      final revoked = <RevokedInfo>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onNewRecvMessageRevoked = revoked.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });
      for (final id in ['c-1', 'c-2']) {
        await ZimLocalDB().db.insert('messages', {
          'client_msg_id': id,
          'conversation_id': 'si_user-a_user-b',
          'seq': id == 'c-1' ? 5 : 6,
          'send_id': 'user-b',
          'recv_id': 'user-a',
          'session_type': 1,
          'content_type': MessageType.text,
          'content': '{"content":"hi"}',
          'send_time': 1700000000000,
          'is_read': 0,
        });
      }

      // Legacy frame first, then the 2101 tip for the same message.
      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': jsonEncode(
            {'conversationID': 'si_user-a_user-b', 'seq': 5, 'isRecall': true}),
      });
      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_user-a_user-b',
          notifications: [
            _msgData(
              sendID: 'user-b',
              recvID: 'user-a',
              clientMsgID: 'revoke-tip-1',
              seq: 1,
              sessionType: 3,
              contentType: MessageType.revokeMessageNotification,
              content:
                  '{"clientMsgID":"c-1","revokeTime":1700000000123,"adminRevoke":false}',
            )
          ],
        ),
      });

      // 2101 first, then the legacy frame for the same message.
      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_user-a_user-b',
          notifications: [
            _msgData(
              sendID: 'user-b',
              recvID: 'user-a',
              clientMsgID: 'revoke-tip-2',
              seq: 2,
              sessionType: 3,
              contentType: MessageType.revokeMessageNotification,
              content:
                  '{"clientMsgID":"c-2","revokeTime":1700000000456,"adminRevoke":false}',
            )
          ],
        ),
      });
      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': jsonEncode(
            {'conversationID': 'si_user-a_user-b', 'seq': 6, 'isRecall': true}),
      });

      expect(revoked.map((e) => e.clientMsgID), ['c-1', 'c-2']);
    });

    test('uncached recall pulls the message by seq before revoking', () async {
      await login();
      http.handlers['/msg/pull_msg_by_seq'] = (body) => {
            'messages': [
              {
                'sendID': 'user-b',
                'recvID': 'user-a',
                'clientMsgID': 'c-fetched',
                'serverMsgID': 's-fetched',
                'sessionType': 1,
                'contentType': MessageType.text,
                'content': '{"content":"never cached"}',
                'seq': 9,
                'sendTime': 1700000000000,
                'status': MessageStatus.succeeded,
                'conversationID': 'si_user-a_user-b',
              }
            ],
          };

      final revoked = <RevokedInfo>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onNewRecvMessageRevoked = revoked.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });

      expect(await ZimLocalDB().getMessageBySeq('si_user-a_user-b', 9),
          isNull);

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': jsonEncode({
          'conversationID': 'si_user-a_user-b',
          'seq': 9,
          'isRecall': true,
        }),
      });

      // The pull request uses the OpenIM begin/end/num/order shape.
      final pull = http.requests
          .lastWhere((r) => r.path == '/msg/pull_msg_by_seq');
      expect(pull.body['userID'], 'user-a');
      expect(pull.body['conversationID'], 'si_user-a_user-b');
      expect(pull.body['begin'], 9);
      expect(pull.body['end'], 9);
      expect(pull.body['num'], 1);
      expect(pull.body['order'], 1);

      expect(revoked, hasLength(1));
      expect(revoked.single.clientMsgID, 'c-fetched');
      expect(revoked.single.sourceMessageSendID, 'user-b');

      // Fetched message is cached and marked with the 2101 revoke content type.
      final row = await ZimLocalDB().getMessage('c-fetched');
      expect(row?['content_type'], MessageType.revokeMessageNotification);
      expect(row?['content'], contains('c-fetched'));
    });

    test('uncached recall pull failure degrades quietly', () async {
      await login();
      http.failingPaths.add('/msg/pull_msg_by_seq');

      final revoked = <RevokedInfo>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onNewRecvMessageRevoked = revoked.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });

      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': jsonEncode({
          'conversationID': 'si_user-a_user-b',
          'seq': 12,
          'isRecall': true,
        }),
      });

      expect(revoked, isEmpty);
      expect(http.requests.any((r) => r.path == '/msg/pull_msg_by_seq'),
          isTrue);
    });

    test('uncached dedupe with the official 2101 path (both orders)',
        () async {
      await login();
      http.handlers['/msg/pull_msg_by_seq'] = (body) => {
            'messages': [
              for (final seq in [11, 12])
                {
                  'sendID': 'user-b',
                  'recvID': 'user-a',
                  'clientMsgID': 'c-fetched-$seq',
                  'sessionType': 1,
                  'contentType': MessageType.text,
                  'content': '{"content":"uncached"}',
                  'seq': seq,
                  'sendTime': 1700000000000,
                  'status': MessageStatus.succeeded,
                  'conversationID': 'si_user-a_user-b',
                }
            ],
          };

      final revoked = <RevokedInfo>[];
      final advanced = OnAdvancedMsgListener();
      advanced.onNewRecvMessageRevoked = revoked.add;
      await channel.invokeMethod('setAdvancedMsgListener', {
        'ManagerName': 'messageManager',
        'listener': advanced,
      });

      // c-fetched-11: legacy frame first, then the 2101 tip.
      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': jsonEncode({
          'conversationID': 'si_user-a_user-b',
          'seq': 11,
          'isRecall': true,
        }),
      });
      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_user-a_user-b',
          notifications: [
            _msgData(
              sendID: 'user-b',
              recvID: 'user-a',
              clientMsgID: 'revoke-tip-11',
              seq: 1,
              sessionType: 3,
              contentType: MessageType.revokeMessageNotification,
              content:
                  '{"clientMsgID":"c-fetched-11","revokeTime":1700000000123,"adminRevoke":false}',
            )
          ],
        ),
      });

      // c-fetched-12: 2101 tip first, then the legacy frame.
      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': _pushBase64(
          conversationID: 'n_user-a_user-b',
          notifications: [
            _msgData(
              sendID: 'user-b',
              recvID: 'user-a',
              clientMsgID: 'revoke-tip-12',
              seq: 2,
              sessionType: 3,
              contentType: MessageType.revokeMessageNotification,
              content:
                  '{"clientMsgID":"c-fetched-12","revokeTime":1700000000456,"adminRevoke":false}',
            )
          ],
        ),
      });
      await channel.handlePush({
        'reqIdentifier': 2001,
        'data': jsonEncode({
          'conversationID': 'si_user-a_user-b',
          'seq': 12,
          'isRecall': true,
        }),
      });

      expect(revoked.map((e) => e.clientMsgID), ['c-fetched-11', 'c-fetched-12']);
    });
  });

  group('local blacklist table', () {
    test('incremental blacks apply insert/delete and persist the cursor',
        () async {
      await login();
      await ZimLocalDB().insertBlack({
        'ownerUserID': 'user-a',
        'blockUserID': 'old',
        'userID': 'old',
      });
      http.handlers['/friend/get_incremental_blacks'] = (_) => {
            'version': 4,
            'versionID': 'bv4',
            'full': false,
            'delete': ['old'],
            'insert': [_blackJson('user-b')],
            'update': const [],
          };

      final result = await FriendshipManager(channel).getIncrementalBlacks();

      expect(result.version, 4);
      expect(result.items.map((b) => b.userID), contains('user-b'));
      final rows = await ZimLocalDB().getBlacks();
      expect(rows.map((r) => r['block_user_id']), ['user-b']);
      final cursor = await ZimLocalDB().getSyncState('black:user-a');
      expect(cursor?['version'], 4);
      expect(cursor?['version_id'], 'bv4');
    });

    test('full=true falls back to get_black_list and replaces the cache',
        () async {
      await login();
      await ZimLocalDB().insertBlack({
        'ownerUserID': 'user-a',
        'blockUserID': 'stale',
        'userID': 'stale',
      });
      http.handlers['/friend/get_incremental_blacks'] = (_) => {
            'version': 7,
            'versionID': 'bv7',
            'full': true,
          };
      http.handlers['/friend/get_black_list'] = (_) => {
            'blacks': [_blackJson('user-c')],
          };

      final result = await FriendshipManager(channel).getIncrementalBlacks();

      expect(result.full, isTrue);
      expect(result.items.map((b) => b.userID), contains('user-c'));
      final rows = await ZimLocalDB().getBlacks();
      expect(rows.map((r) => r['block_user_id']), ['user-c']);
    });

    test('getBlacklist reads the local table before the network', () async {
      await login();
      await ZimLocalDB().insertBlack({
        'ownerUserID': 'user-a',
        'blockUserID': 'user-b',
        'userID': 'user-b',
        'nickname': 'Bob',
        'faceURL': 'https://x/bob.png',
        'createTime': 10,
      });

      final cached = await FriendshipManager(channel).getBlacklist();
      expect(cached.map((b) => b.userID), ['user-b']);
      expect(cached.single.nickname, 'Bob');
      expect(cached.single.faceURL, 'https://x/bob.png');
      expect(
        http.requests.any((r) => r.path == '/friend/get_black_list'),
        isFalse,
        reason: 'a warm local cache must not hit the server',
      );

      // Cold cache → HTTP fallback, then the response is cached.
      await ZimLocalDB().clearBlacks();
      http.handlers['/friend/get_black_list'] = (_) => {
            'blacks': [_blackJson('user-d')],
          };
      final fetched = await FriendshipManager(channel).getBlacklist();
      expect(fetched.map((b) => b.userID), ['user-d']);
      final rows = await ZimLocalDB().getBlacks();
      expect(rows.map((r) => r['block_user_id']), ['user-d']);
    });

    test('addBlacklist/removeBlacklist keep the local table in sync', () async {
      await login();
      await FriendshipManager(channel).addBlacklist(userID: 'user-e');
      var rows = await ZimLocalDB().getBlacks();
      expect(rows.map((r) => r['block_user_id']), contains('user-e'));

      await FriendshipManager(channel).removeBlacklist(userID: 'user-e');
      rows = await ZimLocalDB().getBlacks();
      expect(rows.map((r) => r['block_user_id']), isNot(contains('user-e')));
    });
  });

  group('group member sync (no cap)', () {
    test('batches every joined group in 50-group chunks with progress',
        () async {
      await channel.invokeMethod('login', {
        'ManagerName': 'imManager',
        'userID': 'user-a',
        'token': 'token-user-a',
      });
      http.handlers['/user/get_users_info'] = (_) => {
            'usersInfo': [_userInfo('user-a')]
          };
      final groups = [
        for (var i = 0; i < 60; i++)
          {'groupID': 'group-$i', 'groupName': 'G$i'},
      ];
      await ZimLocalDB().insertGroups(groups);
      http.handlers['/group/get_incremental_group_members_batch'] = (_) => {
            'respList': <String, dynamic>{},
          };

      final progress = <int>[];
      final sync = IncrementalSyncService(http: http);
      final result = await sync.syncAll('user-a', onProgress: progress.add);

      final batchRequests = http.requests
          .where((r) => r.path == '/group/get_incremental_group_members_batch')
          .toList();
      expect(batchRequests, hasLength(2),
          reason: '60 groups split into 50 + 10, not capped at 30');
      expect((batchRequests[0].body['reqList'] as List), hasLength(50));
      expect((batchRequests[1].body['reqList'] as List), hasLength(10));
      expect(result.errors, isEmpty);
      expect(progress, containsAllInOrder([5, 20, 35, 55]));
      expect(progress.where((p) => p > 55 && p <= 85), isNotEmpty,
          reason: 'chunk progress must be reported');
      expect(progress.last, 100);
    });

    test('failed batch chunk falls back to the lazy per-group endpoint',
        () async {
      await channel.invokeMethod('login', {
        'ManagerName': 'imManager',
        'userID': 'user-a',
        'token': 'token-user-a',
      });
      http.failingPaths.add('/group/get_incremental_group_members_batch');
      http.handlers['/group/get_incremental_group_members'] = (body) => {
            'version': 1,
            'versionID': 'mv1',
            'full': false,
            'delete': const [],
            'insert': [
              {
                'groupID': body['groupID'],
                'userID': 'user-b',
                'nickname': 'B',
                'roleLevel': 1,
              }
            ],
            'update': const [],
            'members': const [],
          };

      final sync = IncrementalSyncService(http: http);
      final errors =
          await sync.syncAllGroupMembers('user-a', ['group-1', 'group-2']);

      expect(errors, hasLength(1));
      expect(errors.single, contains('batch 1-2'));
      final perGroup = http.requests
          .where((r) => r.path == '/group/get_incremental_group_members')
          .toList();
      expect(perGroup, hasLength(2));
      final members = await ZimLocalDB().getGroupMembers('group-1');
      expect(members.map((m) => m['user_id']), contains('user-b'));
    });
  });
}

// ─── Fixtures / fake transport ───

class FakeHttpTransport implements ZimHttpTransport {
  final List<({String path, Map<String, dynamic> body})> requests = [];
  final Map<String, dynamic Function(Map<String, dynamic>)> handlers = {};

  /// Paths that should simulate a transport/server failure.
  final Set<String> failingPaths = {};

  @override
  Future<Map<String, dynamic>> postRaw(String path,
      {Map<String, dynamic>? data}) async {
    final body = Map<String, dynamic>.from(data ?? const {});
    requests.add((path: path, body: body));
    if (failingPaths.contains(path)) {
      throw Exception('simulated failure: $path');
    }
    final handler = handlers[path];
    final payload = handler != null ? handler(body) : <String, dynamic>{};
    // Round-trip through JSON so every nested map is Map<String, dynamic>,
    // matching what Dio returns for a real HTTP response.
    final normalized = jsonDecode(jsonEncode(payload));
    return {
      'errCode': 0,
      'errMsg': '',
      'data': normalized is Map ? normalized : <String, dynamic>{},
    };
  }
}

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationDocumentsPath() async =>
      Directory.systemTemp.path;

  @override
  Future<String?> getTemporaryDirectoryPath() async =>
      Directory.systemTemp.path;

  @override
  Future<String?> getApplicationSupportPath() async =>
      Directory.systemTemp.path;
}

Map<String, dynamic> _userInfo(String userID) => {
      'userID': userID,
      'nickname': userID,
      'faceURL': '',
    };

Map<String, dynamic> _blackJson(String userID) => {
      'ownerUserID': 'user-a',
      'blockUserID': userID,
      'userID': userID,
      'nickname': userID,
      'faceURL': '',
      'gender': 0,
      'createTime': 1,
      'addSource': 0,
      'operatorUserID': '',
      'ex': '',
      'blackUserInfo': {
        'userID': userID,
        'nickname': userID,
        'faceURL': '',
      },
    };

Map<String, dynamic> _friendJson(String userID) => {
      'ownerUserID': 'user-a',
      'friendUserID': userID,
      'userID': userID,
      'nickname': userID,
      'faceURL': '',
      'remark': '',
      'createTime': 1,
      'addSource': 0,
      'operatorUserID': '',
      'ex': '',
      'isPinned': false,
      'friendUser': {
        'userID': userID,
        'nickname': userID,
        'faceURL': '',
      },
    };

Map<String, dynamic> _groupJson(String groupID) => {
      'groupID': groupID,
      'groupName': 'G1',
      'notification': '',
      'introduction': '',
      'faceURL': '',
      'ownerUserID': 'user-a',
      'createTime': 1,
      'memberCount': 1,
      'status': 0,
      'creatorUserID': 'user-a',
      'groupType': 1,
    };

Map<String, dynamic> _conversationJson(
  String conversationID, {
  required String userID,
  required int maxSeq,
  required int unread,
  required String latestContent,
}) =>
    {
      'conversationID': conversationID,
      'conversationType': 1,
      'userID': userID,
      'groupID': '',
      'showName': userID,
      'faceURL': '',
      'recvMsgOpt': 0,
      'isPinned': false,
      'maxSeq': maxSeq,
      'minSeq': 1,
      'hasReadSeq': maxSeq - unread,
      'unreadCount': unread,
      'latestMsg': jsonEncode({
        'clientMsgID': 'c-$maxSeq',
        'sendID': userID,
        'recvID': 'user-a',
        'contentType': MessageType.text,
        'content': '{"content":"$latestContent"}',
        'seq': maxSeq,
        'sendTime': 1700000000000 + maxSeq,
        'sessionType': 1,
      }),
      'latestMsgSendTime': 1700000000000 + maxSeq,
      'createTime': 1,
      'updateTime': 1,
    };

// ─── Minimal protobuf encoder for 2001 PushMessages ───

List<int> _varint(int value) {
  final out = <int>[];
  var v = value;
  while (true) {
    final b = v & 0x7f;
    v >>= 7;
    if (v == 0) {
      out.add(b);
      break;
    }
    out.add(b | 0x80);
  }
  return out;
}

List<int> _tag(int field, int wire) => _varint((field << 3) | wire);

List<int> _bytesField(int field, List<int> bytes) =>
    [..._tag(field, 2), ..._varint(bytes.length), ...bytes];

List<int> _stringField(int field, String value) =>
    _bytesField(field, utf8.encode(value));

List<int> _intField(int field, int value) =>
    [..._tag(field, 0), ..._varint(value)];

List<int> _msgData({
  required String sendID,
  String recvID = '',
  String groupID = '',
  required String clientMsgID,
  String serverMsgID = '',
  int sessionType = 1,
  int contentType = MessageType.text,
  required String content,
  int seq = 1,
  int sendTime = 1700000000000,
}) =>
    [
      ..._stringField(1, sendID),
      ..._stringField(2, recvID),
      ..._stringField(3, groupID),
      ..._stringField(4, clientMsgID),
      if (serverMsgID.isNotEmpty) ..._stringField(5, serverMsgID),
      ..._intField(9, sessionType),
      ..._intField(11, contentType),
      ..._stringField(12, content),
      ..._intField(14, seq),
      ..._intField(15, sendTime),
    ];

String _pushBase64({
  required String conversationID,
  List<List<int>> messages = const [],
  List<List<int>> notifications = const [],
}) {
  List<int> entry(List<List<int>> list) => [
        ..._stringField(1, conversationID),
        ..._bytesField(2, [for (final msg in list) ..._bytesField(1, msg)]),
      ];
  final push = <int>[
    if (messages.isNotEmpty) ..._bytesField(1, entry(messages)),
    if (notifications.isNotEmpty) ..._bytesField(2, entry(notifications)),
  ];
  return base64Encode(push);
}
