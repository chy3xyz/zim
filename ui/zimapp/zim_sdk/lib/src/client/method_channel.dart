import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:math' show max, min;

import 'package:uuid/uuid.dart';

import '../enum/conversation_type.dart';
import '../enum/login_status.dart';
import '../enum/message_status.dart';
import '../enum/message_type.dart';
import '../listener/advanced_msg_listener.dart';
import '../listener/connect_listener.dart';
import '../listener/conversation_listener.dart';
import '../listener/friendship_listener.dart';
import '../listener/group_listener.dart';
import '../listener/rtc_signal_listener.dart';
import '../listener/upload_file_listener.dart';
import '../models/conversation_info.dart';
import '../models/group_info.dart';
import '../models/message.dart';
import '../models/rtc_signal.dart';
import '../models/user_info.dart';
import 'http_client.dart';
import 'media_message_uploader.dart';
import 'object_uploader.dart';
import 'push_codec.dart';
import 'sync_service.dart';
import 'ws_client.dart';
import '../db/local_db.dart';

/// Method-channel-style adapter that routes native SDK calls to zim HTTP APIs.
class ZimSdkMethodChannel {
  ZimSdkMethodChannel({
    ZimObjectUploader? objectUploader,
    ZimHttpTransport? http,
    ZimLocalDB? localDB,
    this.syncOnLogin = true,
  })  : objectUploader = objectUploader ?? ZimObjectUploader(),
        _http = http ?? httpClient,
        _localDB = localDB ?? ZimLocalDB() {
    mediaUploader = MediaMessageUploader(uploader: this.objectUploader);
    _sync = IncrementalSyncService(http: _http, localDB: _localDB);
  }

  /// When true (production default) `login` awaits the incremental sync so
  /// conversations/history are cached before callers load the home page.
  final bool syncOnLogin;

  String? _apiUrl;
  String? _wsUrl;
  String? _dataDir;
  String? _token;
  String? _userID;
  int? _platformID;
  bool _initialized = false;
  bool _logined = false;

  final ZimLocalDB _localDB;
  final ZimHttpTransport _http;
  final _wsClient = ZimWsClient();
  late final IncrementalSyncService _sync;

  /// Object storage helper shared by `uploadFile` and media messages.
  final ZimObjectUploader objectUploader;

  /// Uploads local paths referenced by media messages before they are sent.
  late final MediaMessageUploader mediaUploader;

  StreamSubscription? _wsSub;
  OnConnectListener? _connectListener;
  OnRtcSignalListener? _rtcSignalListener;
  final _rtcSignalController = StreamController<RtcSignal>.broadcast();
  OnAdvancedMsgListener? _advancedMsgListener;
  OnConversationListener? _conversationListener;
  OnFriendshipListener? _friendshipListener;
  OnGroupListener? _groupListener;
  OnUploadFileListener? _uploadFileListener;

  Future<T?> invokeMethod<T>(
      String method, Map<String, dynamic> arguments) async {
    final manager = arguments['ManagerName'] as String? ?? '';
    final operationID = arguments['operationID'] as String?;
    final args = Map<String, dynamic>.from(arguments)
      ..remove('ManagerName')
      ..remove('operationID');

    try {
      switch (manager) {
        case 'imManager':
          return await _handleIMManager(method, args, operationID) as T?;
        case 'conversationManager':
          return await _handleConversationManager(method, args, operationID)
              as T?;
        case 'messageManager':
          return await _handleMessageManager(method, args, operationID) as T?;
        case 'friendshipManager':
          return await _handleFriendshipManager(method, args, operationID)
              as T?;
        case 'groupManager':
          return await _handleGroupManager(method, args, operationID) as T?;
        case 'userManager':
          return await _handleUserManager(method, args, operationID) as T?;
        default:
          throw UnsupportedError('Unknown manager: $manager, method: $method');
      }
    } catch (e, s) {
      log('ZimSdkMethodChannel error: $e\n$s');
      rethrow;
    }
  }

  // ─── IMManager ───
  Future<dynamic> _handleIMManager(
      String method, Map<String, dynamic> args, String? operationID) async {
    switch (method) {
      case 'initSDK':
        _apiUrl = args['apiAddr'] as String?;
        _wsUrl = args['wsAddr'] as String?;
        _dataDir = args['dataDir'] as String?;
        _platformID = args['platformID'] as int?;
        _connectListener = args['listener'] as OnConnectListener?;
        if (_apiUrl != null) {
          httpClient.init(baseUrl: _apiUrl!);
        }
        await _localDB.init();
        _initialized = true;
        return true;

      case 'unInitSDK':
        _wsClient.disconnect();
        _wsSub?.cancel();
        await _localDB.close();
        _initialized = false;
        return null;

      case 'login':
        _userID = args['userID'] as String?;
        _token = args['token'] as String?;
        if (_token != null) {
          httpClient.setToken(_token);
        }
        // Connect WebSocket and start dispatching pushes. Subscribe before
        // connect so the Login response and early pushes are not dropped.
        _connectListener?.connecting();
        if (_wsUrl != null && _userID != null && _token != null) {
          _wsClient.init(
            wsUrl: _wsUrl!,
            token: _token!,
            userID: _userID!,
            platformID: _platformID,
          );
          _wsSub?.cancel();
          _wsSub = _wsClient.messageStream.listen(_onWsPush);
          try {
            await _wsClient.connect();
            _connectListener?.connectSuccess();
          } catch (e) {
            _connectListener?.connectFailed(null, e.toString());
          }
        }
        _logined = true;
        // Fetch self user info, then run the incremental sync so a fresh
        // device has conversations/friends/groups cached before the home page
        // asks for them (login returns only after sync completed/failed).
        UserInfo selfInfo = UserInfo(userID: _userID);
        try {
          final info = await _post('/user/get_users_info', {
            'userIDs': [_userID],
          });
          final list = info?['usersInfo'] as List<dynamic>? ??
              info?['users'] as List<dynamic>? ??
              [];
          if (list.isNotEmpty) {
            selfInfo = UserInfo.fromJson(list.first as Map<String, dynamic>);
          }
        } catch (_) {}
        if (syncOnLogin) await _syncAfterLogin();
        return selfInfo;

      case 'logout':
        _wsClient.disconnect();
        _wsSub?.cancel();
        _token = null;
        _logined = false;
        return null;

      case 'getLoginStatus':
        if (!_initialized) return LoginStatus.logout;
        if (_logined) return LoginStatus.logged;
        // Not logged in yet — report logout, NOT logging: the login flow
        // skips the real login call when status is logging/logged, which
        // would leave the token unset (401 on subsequent authed requests).
        return LoginStatus.logout;

      case 'uploadFile':
        // Upload a local file to the object storage behind the zim server.
        // Returns the OpenIM-compatible JSON string: {"url": "..."}.
        final filePath = args['filePath'] as String?;
        if (filePath == null || filePath.isEmpty) {
          throw ArgumentError('uploadFile requires filePath');
        }
        final id = args['id'] as String? ?? '';
        final uploadResult = await objectUploader.uploadFile(
          filePath: filePath,
          fileName: args['name'] as String? ?? args['fileName'] as String?,
          contentType: args['contentType'] as String?,
          onProgress: (sent, total) =>
              _uploadFileListener?.uploadProgress(id, total, sent, sent),
        );
        _uploadFileListener?.complete(
            id, uploadResult.size, uploadResult.url, 1);
        return ZimObjectUploader.encodeUploadResult(uploadResult);

      case 'setUploadFileListener':
        _uploadFileListener = args['listener'] as OnUploadFileListener?;
        return null;

      case 'setRtcSignalListener':
        _rtcSignalListener = args['listener'] as OnRtcSignalListener?;
        return null;

      case 'removeRtcSignalListener':
        _rtcSignalListener = null;
        return null;

      case 'cancelUpload':
        // Uploads are a single presigned PUT without a cancel token; nothing
        // to abort once the request is in flight.
        return null;

      case 'updateFcmToken':
      case 'uploadLogs':
      case 'logs':
      case 'setListenerForService':
        // Stubs - not critical for basic functionality
        return null;

      default:
        throw UnsupportedError('IMManager method not implemented: $method');
    }
  }

  // ─── ConversationManager ───
  Future<dynamic> _handleConversationManager(
      String method, Map<String, dynamic> args, String? operationID) async {
    switch (method) {
      case 'setConversationListener':
        _conversationListener = args['listener'] as OnConversationListener?;
        return null;

      case 'getAllConversationList':
        try {
          final convs = await _fetchConversations();
          return convs;
        } catch (_) {
          // Fallback to local cache
          final local = await _localDB.getConversations();
          return local
              .map((m) => ConversationInfo.fromJson(ZimLocalDB.camelizeRow(m)))
              .toList();
        }

      case 'getConversationListSplit':
        final all = await _handleConversationManager(
                'getAllConversationList', {}, operationID)
            as List<ConversationInfo>;
        final offset = args['offset'] as int? ?? 0;
        final count = args['count'] as int? ?? 20;
        return all.skip(offset).take(count).toList();

      case 'getOneConversation':
        final sourceID = args['sourceID'] as String?;
        final sessionType = args['sessionType'] as int?;
        if (sourceID == null || sessionType == null) return null;
        try {
          final convID = _conversationID(sourceID, sessionType);
          final resp = await _post('/conversation/get_conversation', {
            'ownerUserID': _userID,
            'conversationID': convID,
          });
          final data = resp?['conversation'] as Map<String, dynamic>? ?? resp;
          if (data != null && data['conversationID'] != null) {
            return ConversationInfo.fromJson(data);
          }
        } catch (_) {}
        // Fallback to local
        final local = await _localDB
            .getConversation(_conversationID(sourceID, sessionType));
        return local != null
            ? ConversationInfo.fromJson(ZimLocalDB.camelizeRow(local))
            : null;

      case 'getMultipleConversation':
        final list = args['conversationIDList'] as List<dynamic>? ?? [];
        try {
          final resp = await _post('/conversation/get_conversations', {
            'ownerUserID': _userID,
            'conversationIDs': list,
          });
          final data = resp?['conversations'] as List<dynamic>? ?? [];
          return data
              .map((e) => ConversationInfo.fromJson(e as Map<String, dynamic>))
              .toList();
        } catch (_) {
          final result = <ConversationInfo>[];
          for (final id in list) {
            final local = await _localDB.getConversation(id as String);
            if (local != null) {
              result.add(
                  ConversationInfo.fromJson(ZimLocalDB.camelizeRow(local)));
            }
          }
          return result;
        }

      case 'setConversation':
        final req = args['req'] as Map<String, dynamic>?;
        if (req == null) return null;
        try {
          await _post('/conversation/set_conversations', {
            'ownerUserID': _userID,
            'conversations': [req],
          });
        } catch (_) {}
        // Update local cache
        final convID = req['conversationID'] as String?;
        if (convID != null) {
          final local = await _localDB.getConversation(convID);
          if (local != null) {
            local.addAll(req);
            await _localDB.insertConversation(local);
          }
        }
        return null;

      case 'setConversationDraft':
        return _handleConversationManager(
            'setConversation',
            {
              'req': {
                'conversationID': args['conversationID'],
                'draftText': args['draftText'],
                'draftTextTime': DateTime.now().millisecondsSinceEpoch,
              }
            },
            operationID);

      case 'pinConversation':
        return _handleConversationManager(
            'setConversation',
            {
              'req': {
                'conversationID': args['conversationID'],
                'isPinned': args['isPinned'],
              }
            },
            operationID);

      case 'hideConversation':
        // Mark as hidden in local DB
        final convID = args['conversationID'] as String?;
        if (convID != null) {
          await _localDB.deleteConversation(convID);
        }
        return null;

      case 'hideAllConversations':
        await _localDB.clearAllConversations();
        return null;

      case 'getTotalUnreadMsgCount':
        try {
          final resp =
              await _post('/conversation/get_sorted_conversation_list', {
            'userID': _userID,
          });
          final list = resp?['conversationElems'] as List<dynamic>? ?? [];
          int total = 0;
          for (final e in list) {
            final c = e['conversation'] as Map<String, dynamic>?;
            if (c != null) total += (c['unreadCount'] as int? ?? 0);
          }
          return total;
        } catch (_) {
          final local = await _localDB.getConversations();
          int total = 0;
          for (final m in local) {
            total += (m['unread_count'] as int? ?? 0);
          }
          return total;
        }

      case 'setConversationRecvMessageOpt':
        return _handleConversationManager(
            'setConversation',
            {
              'req': {
                'conversationID': args['conversationID'],
                'recvMsgOpt': args['opt'],
              }
            },
            operationID);

      case 'deleteConversationAndDeleteAllMsg':
        final convID = args['conversationID'] as String?;
        if (convID != null) {
          await _localDB.deleteConversation(convID);
          await _localDB.deleteMessagesByConversation(convID, '');
        }
        return null;

      case 'clearConversationAndDeleteAllMsg':
        final convID = args['conversationID'] as String?;
        if (convID != null) {
          await _localDB.deleteMessagesByConversation(convID, '');
          final local = await _localDB.getConversation(convID);
          if (local != null) {
            local['latest_msg'] = null;
            local['latest_msg_send_time'] = 0;
            local['unread_count'] = 0;
            await _localDB.insertConversation(local);
          }
        }
        return null;

      case 'deleteAllConversationFromLocal':
        await _localDB.clearAllConversations();
        return null;

      case 'resetConversationGroupAtType':
        return _handleConversationManager(
            'setConversation',
            {
              'req': {
                'conversationID': args['conversationID'],
                'groupAtType': 0,
              }
            },
            operationID);

      case 'getAtAllTag':
        return '@All';

      case 'markConversationMessageAsRead':
        final convID = args['conversationID'] as String?;
        if (convID != null) {
          int? hasReadSeq;
          Map<String, dynamic>? local;
          try {
            local = await _localDB.getConversation(convID);
            hasReadSeq = local?['max_seq'] as int?;
          } catch (_) {}
          try {
            await _post('/msg/mark_conversation_as_read', {
              'ownerUserID': _userID,
              'conversationID': convID,
              'hasReadSeq': hasReadSeq ?? 0,
            });
          } catch (_) {}
          if (local != null) {
            local['unread_count'] = 0;
            local['has_read_seq'] = local['max_seq'] ?? hasReadSeq ?? 0;
            await _localDB.insertConversation(local);
          }
        }
        return null;

      case 'getFullConversationIDs':
        if (_userID == null) return <String>[];
        return _sync.fullConversationIDs(_userID!);

      case 'getIncrementalConversations':
        if (_userID == null) return <String, dynamic>{};
        return _sync.incrementalConversations(_userID!);

      case 'setConversationBurnDuration':
      case 'setConversationIsMsgDestruct':
      case 'setConversationMsgDestructTime':
      case 'setConversationEx':
      case 'changeInputStates':
        return _handleConversationManager(
            'setConversation',
            {
              'req': args,
            },
            operationID);

      default:
        throw UnsupportedError(
            'ConversationManager method not implemented: $method');
    }
  }

  // ─── MessageManager ───
  Future<dynamic> _handleMessageManager(
      String method, Map<String, dynamic> args, String? operationID) async {
    switch (method) {
      case 'setAdvancedMsgListener':
        _advancedMsgListener = args['listener'] as OnAdvancedMsgListener?;
        return null;

      case 'setMsgSendProgressListener':
        return null;

      case 'setCustomBusinessListener':
        return null;

      case 'setMessageKvInfoListener':
        return null;

      case 'sendMessage':
      case 'sendMessageNotOss':
        // `sendMessage` passes `recvID`; `sendMessageNotOss` (OpenIM API)
        // passes `userID`. Accept both so neither lands on an empty receiver.
        final msg = args['message'] as Map<String, dynamic>?;
        if (msg == null) throw ArgumentError('message is required');
        final recvID = (args['recvID'] ?? args['userID'] ?? '') as String;
        final groupID = (args['groupID'] ?? '') as String;

        final message = Message.fromJson(msg);
        // Media messages created from local paths carry only `sourcePath` /
        // `videoPath` / `filePath`; upload the bytes and rewrite the element
        // with remote URLs before handing it to the server. No-op for text or
        // messages that already carry URLs (idempotent, uploads once).
        await mediaUploader.hydrate(message);
        return _sendMessage(message, recvID: recvID, groupID: groupID);

      case 'getHistoryMessageList':
        final req = args['req'] as Map<String, dynamic>? ?? args;
        final explicitConvID = req['conversationID'] as String?;
        final convID = (explicitConvID != null && explicitConvID.isNotEmpty)
            ? explicitConvID
            : _conversationID(
                (req['groupID'] as String?)?.isNotEmpty == true
                    ? req['groupID'] as String
                    : (req['userID'] as String? ??
                        req['sourceID'] as String? ??
                        ''),
                (req['groupID'] as String?)?.isNotEmpty == true ? 2 : 1,
              );
        final count = req['count'] as int? ?? 20;
        try {
          final page = await _historyPage(
            conversationID: convID,
            startSeq: null,
            count: count,
            newest: true,
          );
          return (page.messageList ?? const <Message>[]).reversed.toList();
        } catch (_) {
          // Fallback to local
          final local = await _localDB.getMessages(
            conversationID: convID,
            limit: count,
          );
          return local
              .map((m) => Message.fromJson(ZimLocalDB.camelizeRow(m)))
              .toList();
        }

      case 'getAdvancedHistoryMessageList':
      case 'getAdvancedHistoryMessageListReverse':
        final convID = args['conversationID'] as String? ?? '';
        final count = args['count'] as int? ?? 40;
        final startClientMsgID = args['startClientMsgID'] as String? ?? '';
        final newest = method == 'getAdvancedHistoryMessageListReverse';
        int? startSeq = args['startSeq'] as int?;
        if (startSeq == null && startClientMsgID.isNotEmpty) {
          try {
            final row = await _localDB.getMessage(startClientMsgID);
            startSeq = row?['seq'] as int?;
          } catch (_) {}
        }
        return _historyPage(
          conversationID: convID,
          startSeq: startSeq,
          count: count,
          newest: newest,
        );

      case 'deleteMessageFromLocalStorage':
        final clientMsgID = args['clientMsgID'] as String?;
        if (clientMsgID != null) {
          await _localDB.deleteMessage(clientMsgID);
        }
        return null;

      case 'deleteMessageFromLocalAndSvr':
        final clientMsgID = args['clientMsgID'] as String?;
        if (clientMsgID != null) {
          try {
            await _post('/msg/delete_msgs', {
              'clientMsgIDs': [clientMsgID]
            });
          } catch (_) {}
          await _localDB.deleteMessage(clientMsgID);
        }
        return null;

      case 'deleteAllMsgFromLocal':
        await _localDB.db.delete('messages');
        return null;

      case 'deleteAllMsgFromLocalAndSvr':
        try {
          await _post('/msg/user_clear_all_msg', {});
        } catch (_) {}
        await _localDB.db.delete('messages');
        return null;

      case 'revokeMessage':
        final clientMsgID = args['clientMsgID'] as String?;
        if (clientMsgID != null) {
          try {
            await _post('/msg/revoke_msg', {'clientMsgID': clientMsgID});
          } catch (_) {}
        }
        return null;

      case 'modifyMessage':
        final req = args['req'] as Map<String, dynamic>? ?? {};
        final msg = req['message'] as Map<String, dynamic>? ?? {};
        final conversationID = req['conversationID'] as String? ?? '';
        final seq = msg['seq'] as int?;
        if (conversationID.isEmpty || seq == null) {
          throw ArgumentError('modifyMessage requires conversationID and seq');
        }
        final content = msg['content'] as String? ??
            MessageContent.encode(Message.fromJson(msg));
        await _post('/msg/modify_message', {
          'conversationID': conversationID,
          'seq': seq,
          'userID': _userID,
          'newContent': content,
        });
        return null;

      case 'insertSingleMessageToLocalStorage':
      case 'insertGroupMessageToLocalStorage':
        final msg = args['message'] as Map<String, dynamic>?;
        if (msg != null) {
          await _localDB.insertMessage(Message.fromJson(msg).toJson());
        }
        return null;

      case 'searchLocalMessages':
        final req = args['req'] as Map<String, dynamic>?;
        if (req == null) return <Message>[];
        final keyword = req['keyword'] as String? ?? '';
        final count = req['count'] as int? ?? 20;
        final local = await _localDB.getMessages(limit: count);
        // Simple keyword filter
        final filtered = local.where((m) {
          final content = m['content'] as String? ?? '';
          return content.toLowerCase().contains(keyword.toLowerCase());
        }).toList();
        return filtered.map((m) => Message.fromJson(m)).toList();

      case 'markC2CMessageAsRead':
        final userID = args['userID'] as String?;
        final msgIDs = args['msgIDList'] as List<dynamic>?;
        if (userID != null && msgIDs != null && msgIDs.isNotEmpty) {
          try {
            await _post('/msg/mark_user_message_read', {
              'userID': userID,
              'msgIDs': msgIDs,
            });
          } catch (_) {}
        }
        return null;

      case 'markGroupMessageAsRead':
        final groupID = args['groupID'] as String?;
        final msgIDs = args['msgIDList'] as List<dynamic>?;
        if (groupID != null && msgIDs != null && msgIDs.isNotEmpty) {
          try {
            await _post('/msg/mark_group_message_read', {
              'groupID': groupID,
              'msgIDs': msgIDs,
            });
          } catch (_) {}
        }
        return null;

      case 'getGroupMessageReadMembers':
        final groupID = args['groupID'] as String? ?? '';
        final clientMsgID = args['clientMsgID'] as String? ?? '';
        if (groupID.isEmpty || clientMsgID.isEmpty) return null;
        return _fetchGroupReadMembersPage(
          'sg_$groupID',
          clientMsgID,
          offset: 0,
          limit: _asInt(args['size']) ?? 50,
          page: _asInt(args['page']) ?? 1,
        );

      case 'getGroupMessageReaderList':
        final conversationID = args['conversationID'] as String? ?? '';
        final clientMsgID = args['clientMsgID'] as String? ?? '';
        final filter = _asInt(args['filter']) ?? 0;
        final offset = _asInt(args['offset']) ?? 0;
        final count = _asInt(args['count']) ?? 20;
        if (conversationID.isEmpty || clientMsgID.isEmpty) {
          return <GroupMembersInfo>[];
        }
        final readGroupID = conversationID.startsWith('sg_')
            ? conversationID.substring(3)
            : conversationID;
        if (filter == 0) {
          final page = await _fetchGroupReadMembersPage(
            conversationID,
            clientMsgID,
            offset: offset,
            limit: count <= 0 ? 20 : min(count, 200),
          );
          if (page == null) return <GroupMembersInfo>[];
          return [
            for (final m in page.readMembers)
              GroupMembersInfo(
                groupID: readGroupID,
                userID: m.userID,
                nickname: m.nickname,
                faceURL: m.faceURL,
              ),
          ];
        }
        // Unread = every group member minus the readers of this message.
        final readerIDs =
            await _fetchAllGroupReadMemberIDs(conversationID, clientMsgID);
        final members = await _fetchGroupMemberInfos(readGroupID);
        final unread = <GroupMembersInfo>[
          for (final m in members)
            if (m.userID != null && !readerIDs.contains(m.userID)) m,
        ];
        if (offset <= 0 && (count <= 0 || count >= unread.length)) {
          return unread;
        }
        return unread.skip(offset).take(count <= 0 ? 20 : count).toList();

      case 'typingStatusUpdate':
        return null;

      case 'createTextMessage':
        final text = args['text'] as String? ?? '';
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.text,
          textElem: TextElem(content: text),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'createTextAtMessage':
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.atText,
          textElem: TextElem(content: args['text'] ?? ''),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'createImageMessage':
        // Official API: create from a local image path (element starts with
        // only `sourcePath`; the upload happens on send / from-full-path).
        return _newMediaMessage(
          contentType: MessageType.picture,
          pictureElem: PictureElem(sourcePath: args['imagePath'] as String?),
        );

      case 'createImageMessageByURL':
        return _newMediaMessage(
          contentType: MessageType.picture,
          pictureElem: PictureElem.fromJson(_unwrapElem(args, 'pictureElem')),
        );

      case 'createImageMessageFromFullPath':
        final imagePath = args['imagePath'] as String?;
        if (imagePath == null || imagePath.isEmpty) {
          throw ArgumentError('imagePath is required');
        }
        final image = _newMediaMessage(
          contentType: MessageType.picture,
          pictureElem: PictureElem(sourcePath: imagePath),
        );
        // Reads the file, uploads it and fills source/big/snapshot URLs.
        await mediaUploader.hydrate(image);
        return image;

      case 'createVoiceMessage':
        return _newMediaMessage(
          contentType: MessageType.voice,
          soundElem: SoundElem.fromJson(args),
        );

      case 'createVoiceMessageByURL':
        return _newMediaMessage(
          contentType: MessageType.voice,
          soundElem: SoundElem.fromJson(_unwrapElem(args, 'soundElem')),
        );

      case 'createSoundMessageFromFullPath':
        final soundPath = args['soundPath'] as String?;
        if (soundPath == null || soundPath.isEmpty) {
          throw ArgumentError('soundPath is required');
        }
        final sound = _newMediaMessage(
          contentType: MessageType.voice,
          soundElem: SoundElem(
            soundPath: soundPath,
            duration: args['duration'] as int? ?? 0,
          ),
        );
        await mediaUploader.hydrate(sound);
        return sound;

      case 'createVideoMessage':
        return _newMediaMessage(
          contentType: MessageType.video,
          videoElem: VideoElem.fromJson(args),
        );

      case 'createVideoMessageByURL':
        return _newMediaMessage(
          contentType: MessageType.video,
          videoElem: VideoElem.fromJson(_unwrapElem(args, 'videoElem')),
        );

      case 'createVideoMessageFromFullPath':
        final videoPath = args['videoPath'] as String?;
        if (videoPath == null || videoPath.isEmpty) {
          throw ArgumentError('videoPath is required');
        }
        final snapshotPath = args['snapshotPath'] as String?;
        final video = _newMediaMessage(
          contentType: MessageType.video,
          videoElem: VideoElem(
            videoPath: videoPath,
            videoType: args['videoType'] as String?,
            duration: args['duration'] as int? ?? 0,
            snapshotPath: (snapshotPath == null || snapshotPath.isEmpty)
                ? null
                : snapshotPath,
          ),
        );
        await mediaUploader.hydrate(video);
        return video;

      case 'createFileMessage':
        return _newMediaMessage(
          contentType: MessageType.file,
          fileElem: FileElem.fromJson(args),
        );

      case 'createFileMessageByURL':
        return _newMediaMessage(
          contentType: MessageType.file,
          fileElem: FileElem.fromJson(_unwrapElem(args, 'fileElem')),
        );

      case 'createFileMessageFromFullPath':
        final filePath = args['filePath'] as String?;
        if (filePath == null || filePath.isEmpty) {
          throw ArgumentError('filePath is required');
        }
        final fileName = args['fileName'] as String?;
        final file = _newMediaMessage(
          contentType: MessageType.file,
          fileElem: FileElem(
            filePath: filePath,
            fileName: (fileName == null || fileName.isEmpty) ? null : fileName,
          ),
        );
        await mediaUploader.hydrate(file);
        return file;

      case 'createMergerMessage':
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.merger,
          mergeElem: MergeElem.fromJson(args),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'createForwardMessage':
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.merger,
          mergeElem: MergeElem.fromJson(args),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'createLocationMessage':
      case 'createLocationMessageByURL':
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.location,
          locationElem: LocationElem.fromJson(args),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'createCustomMessage':
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.custom,
          customElem: CustomElem.fromJson(args),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'createQuoteMessage':
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.quote,
          quoteElem: QuoteElem.fromJson(args),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'createCardMessage':
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.card,
          cardElem: CardElem.fromJson(args),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'createFaceMessage':
        return Message(
          clientMsgID: const Uuid().v4(),
          contentType: MessageType.customFace,
          faceElem: FaceElem.fromJson(args),
          sendID: _userID,
          createTime: DateTime.now().millisecondsSinceEpoch,
          status: MessageStatus.sending,
        );

      case 'newestSeq':
        try {
          final resp = await _post('/msg/newest_seq', {});
          return resp?['seq'] as int? ?? 0;
        } catch (_) {
          return 0;
        }

      case 'getServerTime':
        try {
          final resp = await _post('/msg/get_server_time', {});
          return resp?['serverTime'] as int? ??
              DateTime.now().millisecondsSinceEpoch;
        } catch (_) {
          return DateTime.now().millisecondsSinceEpoch;
        }

      case 'setMessageLocalEx':
      case 'setMessageReactionExtensions':
      case 'deleteMessageReactionExtensions':
      case 'getMessageListReactionExtensions':
      case 'addMessageReactionExtensions':
      case 'getMessageListSomeReactionExtensions':
      case 'setAppBadge':
        return null;

      default:
        throw UnsupportedError(
            'MessageManager method not implemented: $method');
    }
  }

  // ─── FriendshipManager ───
  Future<dynamic> _handleFriendshipManager(
      String method, Map<String, dynamic> args, String? operationID) async {
    switch (method) {
      case 'setFriendListener':
        _friendshipListener = args['listener'] as OnFriendshipListener?;
        return null;

      case 'getFriendsInfo':
        final userIDs = args['userIDList'] as List<dynamic>? ?? [];
        if (userIDs.isEmpty) return <FriendInfo>[];
        try {
          final resp = await _post('/friend/get_designated_friends', {
            'ownerUserID': _userID,
            'friendUserIDs': userIDs,
          });
          final list = resp?['friendsInfo'] as List<dynamic>? ??
              resp?['friends'] as List<dynamic>? ??
              [];
          final friends = list
              .map((e) => FriendInfo.fromJson(e as Map<String, dynamic>))
              .toList();
          await _localDB.insertFriends(friends.map((f) => f.toJson()).toList());
          return friends;
        } catch (_) {
          final local = await _localDB.getFriends();
          return local
              .map((m) => FriendInfo.fromJson(ZimLocalDB.camelizeRow(m)))
              .where((f) => userIDs.contains(f.friendUserID ?? f.userID))
              .toList();
        }

      case 'getFriendList':
        try {
          final resp =
              await _post('/friend/get_friend_list', {'userID': _userID});
          final list = resp?['friendsInfo'] as List<dynamic>? ??
              resp?['friends'] as List<dynamic>? ??
              [];
          final friends = list
              .map((e) => FriendInfo.fromJson(e as Map<String, dynamic>))
              .toList();
          await _localDB.insertFriends(friends.map((f) => f.toJson()).toList());
          return friends;
        } catch (_) {
          final local = await _localDB.getFriends();
          return local
              .map((m) => FriendInfo.fromJson(ZimLocalDB.camelizeRow(m)))
              .toList();
        }

      case 'getFriendListPage':
        final offset = args['offset'] as int? ?? 0;
        final count = args['count'] as int? ?? 20;
        try {
          final resp =
              await _post('/friend/get_friend_list', {'userID': _userID});
          final list = resp?['friendsInfo'] as List<dynamic>? ?? [];
          final friends = list
              .map((e) => FriendInfo.fromJson(e as Map<String, dynamic>))
              .toList();
          return friends.skip(offset).take(count).toList();
        } catch (_) {
          final local = await _localDB.getFriends();
          return local
              .skip(offset)
              .take(count)
              .map((m) => FriendInfo.fromJson(ZimLocalDB.camelizeRow(m)))
              .toList();
        }

      case 'addFriend':
        try {
          await _post('/friend/add_friend', {
            'fromUserID': _userID,
            'toUserID': args['toUserID'],
            'reqMsg': args['reqMsg'] ?? '',
          });
        } catch (_) {}
        return null;

      case 'acceptFriendApplication':
        try {
          await _post('/friend/add_friend_response', {
            'fromUserID': args['toUserID'] ?? args['userID'],
            'toUserID': _userID,
            'handleResult': 1,
            'handleMsg': args['handleMsg'] ?? '',
          });
        } catch (_) {}
        return null;

      case 'refuseFriendApplication':
        try {
          await _post('/friend/add_friend_response', {
            'fromUserID': args['toUserID'] ?? args['userID'],
            'toUserID': _userID,
            'handleResult': 0,
            'handleMsg': args['handleMsg'] ?? '',
          });
        } catch (_) {}
        return null;

      case 'deleteFriend':
        final userID =
            args['friendUserID'] as String? ?? args['userID'] as String?;
        if (userID != null) {
          try {
            await _post('/friend/delete_friend', {
              'ownerUserID': _userID,
              'friendUserID': userID,
            });
          } catch (_) {}
          await _localDB.deleteFriend(userID);
        }
        return null;

      case 'setFriendRemark':
        try {
          await _post('/friend/set_friend_remark', {
            'ownerUserID': _userID,
            'friendUserID': args['friendUserID'] ?? args['userID'],
            'remark': args['remark'] ?? '',
          });
        } catch (_) {}
        return null;

      case 'getFriendApplicationListAsRecipient':
        try {
          final resp = await _post('/friend/get_friend_apply_list', {
            'userID': _userID,
          });
          return resp?['friendRequests'] as List<dynamic>? ??
              resp?['FriendRequests'] as List<dynamic>? ??
              [];
        } catch (_) {
          return [];
        }

      case 'getFriendApplicationListAsApplicant':
        try {
          final resp = await _post('/friend/get_self_friend_apply_list', {
            'userID': _userID,
          });
          return resp?['friendRequests'] as List<dynamic>? ?? [];
        } catch (_) {
          return [];
        }

      case 'addBlacklist':
        final addUserID = '${args['toUserID'] ?? args['userID'] ?? ''}';
        if (addUserID.isEmpty) return null;
        try {
          await _post('/friend/add_black', {
            'ownerUserID': _userID,
            'blockUserID': addUserID,
          });
          await _localDB.insertBlack({
            'ownerUserID': _userID,
            'blockUserID': addUserID,
            'userID': addUserID,
            'createTime': DateTime.now().millisecondsSinceEpoch,
            'addSource': 0,
          });
        } catch (_) {}
        return null;

      case 'removeBlacklist':
        final removeUserID = '${args['toUserID'] ?? args['userID'] ?? ''}';
        if (removeUserID.isEmpty) return null;
        try {
          await _post('/friend/remove_black', {
            'ownerUserID': _userID,
            'blockUserID': removeUserID,
          });
          await _localDB.deleteBlack(removeUserID);
        } catch (_) {}
        return null;

      case 'getBlacklist':
        // Local-first: the blacks table is kept in sync at login and by the
        // 1207/1208 pushes, so the UI renders instantly and offline. The
        // server remains the fallback when the cache is empty.
        final localBlacks = <Map<String, dynamic>>[];
        try {
          for (final row in await _localDB.getBlacks()) {
            final owner = '${row['owner_user_id'] ?? ''}';
            if (_userID == null || owner.isEmpty || owner == _userID) {
              localBlacks.add(row);
            }
          }
        } catch (_) {}
        if (localBlacks.isNotEmpty) {
          return localBlacks.map((row) {
            final json = ZimLocalDB.camelizeRow(row);
            // `face_url` camelizes to `faceUrl`, while the OpenIM model field
            // is `faceURL` (same asymmetry as the friend/group rows).
            json['faceURL'] = row['face_url'];
            return json;
          }).toList();
        }
        try {
          final resp = await _post('/friend/get_black_list', {
            'userID': _userID,
          });
          final list = resp?['blacksInfo'] as List<dynamic>? ??
              resp?['blacks'] as List<dynamic>? ??
              [];
          final rows = <Map<String, dynamic>>[];
          for (final item in list.whereType<Map>()) {
            final raw = Map<String, dynamic>.from(item);
            final blockUserID = '${raw['blockUserID'] ?? raw['userID'] ?? ''}';
            if (blockUserID.isEmpty) continue;
            rows.add({
              'ownerUserID': raw['ownerUserID'] ?? _userID ?? '',
              'blockUserID': blockUserID,
              'userID': raw['userID'] ?? blockUserID,
              'nickname': raw['nickname'],
              'faceURL': raw['faceURL'],
              'gender': raw['gender'],
              'createTime': raw['createTime'],
              'addSource': raw['addSource'],
              'operatorUserID': raw['operatorUserID'],
              'ex': raw['ex'],
            });
          }
          if (rows.isNotEmpty) {
            try {
              await _localDB.clearBlacks();
              await _localDB.insertBlacks(rows);
            } catch (_) {}
          }
          return list;
        } catch (_) {
          return [];
        }

      case 'checkFriend':
        final userIDs = args['userIDList'] as List<dynamic>? ?? [];
        final result = <Map<String, dynamic>>[];
        for (final id in userIDs) {
          try {
            final resp = await _post('/friend/is_friend', {
              'userID1': _userID,
              'userID2': '$id',
            });
            result.add({
              'userID': '$id',
              'result': resp?['inUserFriends'] == true ? 1 : 0,
            });
          } catch (_) {
            result.add({'userID': '$id', 'result': 0});
          }
        }
        return result;

      case 'getFullFriendUserIDs':
        if (_userID == null) return <String>[];
        return _sync.fullFriendUserIDs(_userID!);

      case 'getIncrementalFriends':
        if (_userID == null) return <String, dynamic>{};
        return _sync.incrementalFriends(_userID!);

      case 'getIncrementalBlacks':
        if (_userID == null) return <String, dynamic>{};
        return _sync.incrementalBlacks(_userID!);

      case 'updateFriends':
      case 'deleteFriendRequestsFromBoth':
      case 'refuseFriendApplicationByBoth':
      case 'acceptFriendApplicationByBoth':
      case 'getSpecifiedFriendsInfo':
      case 'getFriendIDList':
      case 'setFriendsEx':
        return null;

      case 'getFriendApplicationUnhandledCount':
        final resp = await _post(
          '/friend/get_self_unhandled_apply_count',
          {'userID': _userID},
        );
        return resp?['count'] as int? ?? 0;

      default:
        throw UnsupportedError(
            'FriendshipManager method not implemented: $method');
    }
  }

  // ─── GroupManager ───
  Future<dynamic> _handleGroupManager(
      String method, Map<String, dynamic> args, String? operationID) async {
    switch (method) {
      case 'setGroupListener':
        _groupListener = args['listener'] as OnGroupListener?;
        return null;

      case 'createGroup':
        try {
          final resp = await _post('/group/create_group', {
            'groupInfo': args['groupInfo'],
            'memberUserIDs': args['memberUserIDList'] ?? [],
            'adminUserIDs': args['adminUserIDList'] ?? [],
            'ownerUserID': _userID,
          });
          return GroupInfo.fromJson(
              resp?['groupInfo'] as Map<String, dynamic>? ?? {});
        } catch (e) {
          rethrow;
        }

      case 'joinGroup':
        try {
          await _post('/group/join_group', {
            'groupID': args['groupID'],
            'reqMsg': args['reqMsg'] ?? '',
            'joinSource': args['joinSource'] ?? 2,
          });
        } catch (_) {}
        return null;

      case 'quitGroup':
        try {
          await _post('/group/quit_group', {'groupID': args['groupID']});
        } catch (_) {}
        return null;

      case 'dismissGroup':
        try {
          await _post('/group/dismiss_group', {'groupID': args['groupID']});
        } catch (_) {}
        return null;

      case 'getJoinedGroupList':
        try {
          final resp = await _post('/group/get_joined_group_list', {
            'userID': _userID,
            'fromUserID': _userID,
          });
          final list = resp?['groupsInfo'] as List<dynamic>? ??
              resp?['groups'] as List<dynamic>? ??
              [];
          final groups = list
              .map((e) => GroupInfo.fromJson(e as Map<String, dynamic>))
              .toList();
          await _localDB.insertGroups(groups.map((g) => g.toJson()).toList());
          return groups;
        } catch (_) {
          final local = await _localDB.getGroups();
          return local
              .map((m) => GroupInfo.fromJson(ZimLocalDB.camelizeRow(m)))
              .toList();
        }

      case 'getGroupsInfo':
        final groupIDs = args['groupIDList'] as List<dynamic>? ?? [];
        if (groupIDs.isEmpty) return <GroupInfo>[];
        try {
          final resp =
              await _post('/group/get_groups_info', {'groupIDs': groupIDs});
          final list = resp?['groupInfos'] as List<dynamic>? ??
              resp?['groupsInfo'] as List<dynamic>? ??
              [];
          final groups = list
              .map((e) => GroupInfo.fromJson(e as Map<String, dynamic>))
              .toList();
          await _localDB.insertGroups(groups.map((g) => g.toJson()).toList());
          return groups;
        } catch (_) {
          final result = <GroupInfo>[];
          for (final id in groupIDs) {
            final local = await _localDB.getGroup(id as String);
            if (local != null) {
              result.add(GroupInfo.fromJson(ZimLocalDB.camelizeRow(local)));
            }
          }
          return result;
        }

      case 'setGroupInfo':
        try {
          await _post('/group/set_group_info', {
            'groupID': args['groupID'],
            'groupInfo': args['groupInfo'],
          });
        } catch (_) {}
        return null;

      case 'getGroupMemberList':
        try {
          final resp = await _post('/group/get_group_member_list', {
            'groupID': args['groupID'],
          });
          final list = resp?['members'] as List<dynamic>? ?? [];
          final members = list
              .map((e) => GroupMembersInfo.fromJson(e as Map<String, dynamic>))
              .toList();
          await _localDB
              .insertGroupMembers(members.map((m) => m.toJson()).toList());
          // The backend returns the full list; paginate client-side to keep
          // the official API contract.
          final offset = args['offset'] as int? ?? 0;
          final count = args['count'] as int? ?? 0;
          if (count > 0) {
            return members.skip(offset).take(count).toList();
          }
          return members;
        } catch (_) {
          return [];
        }

      case 'getGroupMembersInfo':
        try {
          final resp = await _post('/group/get_group_members_info', {
            'groupID': args['groupID'],
            'userIDs': args['userIDList'] ?? [],
          });
          final list = resp?['members'] as List<dynamic>? ?? [];
          final members = list
              .map((e) => GroupMembersInfo.fromJson(e as Map<String, dynamic>))
              .toList();
          await _localDB
              .insertGroupMembers(members.map((m) => m.toJson()).toList());
          return members;
        } catch (_) {
          return [];
        }

      case 'kickGroupMember':
        try {
          await _post('/group/kick_group', {
            'groupID': args['groupID'],
            'kickedUserIDs': args['reason'] != null ? [args['reason']] : [],
          });
        } catch (_) {}
        return null;

      case 'transferGroupOwner':
        try {
          await _post('/group/transfer_group', {
            'groupID': args['groupID'],
            'newOwnerUserID': args['newOwnerUserID'],
          });
        } catch (_) {}
        return null;

      case 'inviteUserToGroup':
        try {
          await _post('/group/invite_user_to_group', {
            'groupID': args['groupID'],
            'invitedUserIDs': args['invitedUserIDList'] ?? [],
            'reason': args['reason'] ?? '',
          });
        } catch (_) {}
        return null;

      case 'acceptGroupApplication':
        try {
          await _post('/group/group_application_response', {
            'groupID': args['groupID'],
            'fromUserID': args['fromUserID'],
            'handleResult': 1,
            'handleMsg': args['handleMsg'] ?? '',
          });
        } catch (_) {}
        return null;

      case 'refuseGroupApplication':
        try {
          await _post('/group/group_application_response', {
            'groupID': args['groupID'],
            'fromUserID': args['fromUserID'],
            'handleResult': 0,
            'handleMsg': args['handleMsg'] ?? '',
          });
        } catch (_) {}
        return null;

      case 'isJoinedGroup':
        try {
          final resp = await _post('/group/get_joined_group_list', {});
          final list = resp?['groupsInfo'] as List<dynamic>? ?? [];
          return list.any((g) => g['groupID'] == args['groupID']);
        } catch (_) {
          return false;
        }

      case 'muteGroupMember':
        try {
          await _post('/group/mute_group_member', {
            'groupID': args['groupID'],
            'userID': args['userID'],
            'mutedSeconds': args['mutedSeconds'] ?? 0,
          });
        } catch (_) {}
        return null;

      case 'cancelMuteGroupMember':
        try {
          await _post('/group/cancel_mute_group_member', {
            'groupID': args['groupID'],
            'userID': args['userID'],
          });
        } catch (_) {}
        return null;

      case 'muteGroup':
        try {
          await _post('/group/mute_group', {'groupID': args['groupID']});
        } catch (_) {}
        return null;

      case 'cancelMuteGroup':
        try {
          await _post('/group/cancel_mute_group', {'groupID': args['groupID']});
        } catch (_) {}
        return null;

      case 'setGroupMemberNickname':
      case 'setGroupMemberRoleLevel':
      case 'setGroupMemberInfo':
      case 'setGroupVerification':
      case 'setGroupLookMemberInfo':
      case 'setGroupApplyMemberFriend':
      case 'setGroupInfoEx':
      case 'getGroupApplicationListAsRecipient':
      case 'getGroupApplicationListAsApplicant':
      case 'getUserReqGroupApplicationList':
      case 'getGroupMemberOwnerAndAdmin':
      case 'getGroupMemberListByJoinTime':
      case 'getGroupMemberListByJoinTimeFilter':
      case 'getGroupAbstractInfo':
      case 'getUsersInGroup':
      case 'getSpecifiedUserGroupRequestInfo':
      case 'getGroupMemberUserIDList':
      case 'searchGroupMembers':
      case 'searchGroups':
      case 'setGroupMemberInfoEx':
      case 'setGroupMemberRoleLevelBySelf':
      case 'checkGroupMemberFullSync':
      case 'checkLocalGroupFullSync':
      case 'deleteGroupRequestsFromBoth':
      case 'getFullJoinGroupIDs':
        if (_userID == null) return <String>[];
        return _sync.fullJoinGroupIDs(_userID!);

      case 'getFullGroupMemberUserIDs':
        return _sync.fullGroupMemberUserIDs('${args['groupID']}');

      case 'getIncrementalJoinGroups':
        if (_userID == null) return <String, dynamic>{};
        return _sync.incrementalJoinGroups(_userID!);

      case 'getIncrementalGroupMembers':
        return _sync.incrementalGroupMembers('${args['groupID']}');

      case 'getIncrementalGroupMembersBatch':
        if (_userID == null) return <String, dynamic>{};
        final reqList = <Map<String, dynamic>>[];
        for (final item in (args['reqList'] as List<dynamic>? ?? [])) {
          if (item is Map) {
            reqList.add(Map<String, dynamic>.from(item));
          }
        }
        return _sync.incrementalGroupMembersBatch(_userID!, reqList);

      case 'setGroupMemberNicknameBySelf':
        return null;

      case 'getGroupApplicationUnhandledCount':
        final resp = await _post(
          '/group/get_group_application_unhandled_count',
          {'userID': _userID},
        );
        return resp?['count'] as int? ?? 0;

      default:
        throw UnsupportedError('GroupManager method not implemented: $method');
    }
  }

  // ─── UserManager ───
  Future<dynamic> _handleUserManager(
      String method, Map<String, dynamic> args, String? operationID) async {
    switch (method) {
      case 'setUserListener':
        return null;

      case 'getUsersInfo':
        final userIDs = args['userIDList'] as List<dynamic>? ?? [];
        if (userIDs.isEmpty) return <PublicUserInfo>[];
        try {
          final resp =
              await _post('/user/get_users_info', {'userIDs': userIDs});
          final list = resp?['usersInfo'] as List<dynamic>? ??
              resp?['users'] as List<dynamic>? ??
              [];
          return list
              .map((e) => PublicUserInfo.fromJson(e as Map<String, dynamic>))
              .toList();
        } catch (_) {
          return userIDs
              .map((id) => PublicUserInfo(userID: id as String))
              .toList();
        }

      case 'getSelfUserInfo':
        try {
          final resp = await _post('/user/get_users_info', {
            'userIDs': [_userID]
          });
          final list = resp?['usersInfo'] as List<dynamic>? ??
              resp?['users'] as List<dynamic>? ??
              [];
          if (list.isNotEmpty)
            return UserInfo.fromJson(list.first as Map<String, dynamic>);
        } catch (_) {}
        return UserInfo(userID: _userID);

      case 'setSelfInfo':
        try {
          await _post('/user/update_user_info', args);
        } catch (_) {}
        return null;

      case 'subscribeUsersStatus':
      case 'getSubscribeUsersStatus':
      case 'getUserStatus':
      case 'setAppBackgroundStatus':
      case 'networkStatusChanged':
      case 'setGlobalRecvMessageOpt':
        return null;

      default:
        throw UnsupportedError('UserManager method not implemented: $method');
    }
  }

  // ─── WebSocket push dispatch ───
  Future<void> _pushChain = Future<void>.value();

  void _onWsPush(Map<String, dynamic> data) {
    // Serialize push handling: messages/tips can arrive back-to-back and the
    // conversation refresh + SQLite writes must not interleave.
    _pushChain = _pushChain.then((_) => _handleWsPush(data)).catchError(
          (Object error) => log('WS push handling failed: $error'),
        );
  }

  /// Routes one decoded WebSocket envelope. Exposed so tests can feed pushes
  /// without a live socket.
  Future<void> handlePush(Map<String, dynamic> data) => _handleWsPush(data);

  /// Broadcast stream of every RTC signal (1004 / legacy `rtc_*` / 2001
  /// business notification) after it has been decoded.
  Stream<RtcSignal> get rtcSignalStream => _rtcSignalController.stream;

  Future<void> _handleWsPush(Map<String, dynamic> data) async {
    // `/rtc-meeting/invite` and the other RTC endpoints push bare JSON frames
    // (`{"event":"rtc_invite","roomID":"..."}`) without a reqIdentifier
    // wrapper. Surface them before the normal envelope switch.
    final event = data['event'];
    if (event is String && event.startsWith('rtc_')) {
      final signal = _rtcSignalFromEvent(data, event);
      if (signal != null) _dispatchRtcSignal(signal);
      return;
    }

    final reqId = data['reqIdentifier'] as int? ?? 0;
    switch (reqId) {
      case 0:
        // Login response: {"errCode":0,"data":{"userID":"..."}}
        final payload = data['data'];
        if (data['errCode'] == 0 &&
            payload is Map &&
            payload['userID'] is String) {
          _connectListener?.connectSuccess();
        }
      case 1004:
        final raw = data['data'];
        if (raw is! String || raw.isEmpty) return;
        final signal = PushCodec.decodeRtcSignal(raw);
        if (signal != null) _dispatchRtcSignal(signal);
      case 2001:
        final raw = data['data'];
        if (raw is! String || raw.isEmpty) return;
        // Legacy JSON recall frame (kept by the backend for old clients):
        // {"conversationID":"si_a_b","seq":5,"isRecall":true}. It is not
        // base64/protobuf; parse it before handing anything to PushCodec.
        if (PushCodec.isJsonPayload(raw)) {
          await _handleLegacyRecallFrame(raw);
          return;
        }
        PushPayload payload;
        try {
          payload = PushCodec.decodePushPayload(raw);
        } catch (_) {
          return;
        }
        // Snapshot before ingest so `newConversation` fires for conversations
        // the client has not seen yet.
        final previousIds = await _localConversationIDs();
        for (final msg in payload.messages) {
          await _ingestMessage(msg);
        }
        for (final msg in payload.notifications) {
          await _ingestNotification(msg);
        }
        if (!payload.isEmpty) {
          await _notifyConversationChanged(previousIds: previousIds);
        }
      case 2002:
        _connectListener?.kickedOffline();
        _wsClient.disconnect();
      case 2003:
        _connectListener?.userTokenExpired();
        _wsClient.disconnect();
    }
  }

  /// Builds a signal from a bare JSON frame pushed by the RTC HTTP handlers
  /// (`{"event":"rtc_invite","roomID":"..."}` / `rtc_signal` / `rtc_reject`).
  RtcSignal? _rtcSignalFromEvent(Map<String, dynamic> data, String event) {
    final roomID = '${data['roomID'] ?? data['roomId'] ?? ''}';
    if (roomID.isEmpty) return null;
    final fromUserID =
        '${data['fromUserID'] ?? data['userID'] ?? data['sendID'] ?? ''}';
    var signalType = RtcSignalType.fromEvent(event) ?? RtcSignalType.state;
    var payload = jsonEncode(data);
    if (event == 'rtc_signal') {
      final signal = data['signal'];
      if (signal is String && signal.isNotEmpty) payload = signal;
    }
    // The HTTP `/rtc-meeting/signal` endpoint carries an opaque string that
    // may itself be JSON with a `signalType` field.
    final payloadMap = RtcSignal(
      roomID: roomID,
      signalType: signalType,
      fromUserID: fromUserID,
      data: payload,
      event: event,
    ).dataJson;
    final payloadType = payloadMap['signalType'];
    if (payloadType is num) signalType = payloadType.toInt();
    return RtcSignal(
      roomID: roomID,
      signalType: signalType,
      fromUserID: fromUserID,
      data: payload,
      event: event,
    );
  }

  /// Builds a signal from an `rtc_*` business notification (contentType 2001)
  /// pushed by the SFU webhook bridge.
  RtcSignal? _rtcSignalFromNotification(Message msg) {
    if (msg.contentType != MessageType.businessNotification) return null;
    final content = msg.notificationElem?.detail ?? '';
    final decoded = RtcSignal(
      roomID: '',
      signalType: RtcSignalType.state,
      fromUserID: '',
      data: content,
    ).dataJson;
    final event = decoded['event'];
    if (event is! String || !event.startsWith('rtc_')) return null;

    var roomID = '${decoded['roomID'] ?? decoded['roomId'] ?? ''}';
    if (roomID.isEmpty) {
      final conversationID = msg.conversationID ?? '';
      if (conversationID.startsWith('n_')) {
        roomID = conversationID.substring(2);
      }
    }
    if (roomID.isEmpty) return null;
    final fromUserID =
        '${decoded['userID'] ?? decoded['fromUserID'] ?? msg.sendID ?? ''}';
    return RtcSignal(
      roomID: roomID,
      signalType: RtcSignalType.fromEvent(event) ?? RtcSignalType.state,
      fromUserID: fromUserID,
      data: content,
      event: event,
    );
  }

  void _dispatchRtcSignal(RtcSignal signal) {
    if (!_rtcSignalController.isClosed) {
      _rtcSignalController.add(signal);
    }
    final listener = _rtcSignalListener;
    if (listener == null) return;
    try {
      listener.rtcSignal(signal);
    } catch (e) {
      log('RTC signal listener failed: $e');
    }
  }

  Future<void> _ingestMessage(Message msg) async {
    msg.conversationID ??= _conversationIDForMessage(msg);
    try {
      await _localDB.insertMessage(msg.toJson());
    } catch (_) {}
    await _touchLocalConversation(msg);
    try {
      _advancedMsgListener?.recvNewMessage(msg);
    } catch (e) {
      log('advanced message listener failed: $e');
    }
  }

  Future<void> _ingestNotification(Message msg) async {
    // RTC control notifications (`rtc_invite`, `rtc_room_finished`, ...) are
    // signalling, not chat content: surface them on the RTC stream/listener
    // and skip the notification conversation cache.
    final rtcSignal = _rtcSignalFromNotification(msg);
    if (rtcSignal != null) {
      _dispatchRtcSignal(rtcSignal);
      return;
    }
    msg.conversationID ??= _conversationIDForMessage(msg);
    try {
      await _localDB.insertMessage(msg.toJson());
    } catch (_) {}

    final contentType = msg.contentType ?? 0;
    try {
      if (contentType == MessageType.revokeMessageNotification) {
        await _handleRevokeNotification(msg);
        return;
      }
      if (contentType == MessageType.readReceiptNotification) {
        await _handleReadReceiptNotification(msg);
        return;
      }
      if (contentType == MessageType.groupHasReadReceiptNotification) {
        await _handleGroupReadReceiptNotification(msg);
        return;
      }

      // Friend/group/system tips: OpenIM delivers them to `recvNewMessage` so
      // the notification conversation renders the tip, plus the dedicated
      // friendship/group listeners.
      if (contentType >= MessageType.friendNotificationBegin &&
          contentType <= MessageType.groupNotificationEnd) {
        await _dispatchFriendGroupNotification(msg, contentType);
        _advancedMsgListener?.recvNewMessage(msg);
      } else if (contentType == MessageType.businessNotification ||
          contentType == MessageType.conversationChangeNotification ||
          contentType == MessageType.userInfoUpdatedNotification ||
          contentType == MessageType.burnAfterReadingNotification) {
        _advancedMsgListener?.recvNewMessage(msg);
      }
    } catch (e) {
      log('notification dispatch failed ($contentType): $e');
    }
    await _touchLocalConversation(msg, countUnread: false);
  }

  /// clientMsgIDs already announced through [OnAdvancedMsgListener]
  /// (`2101` notification and the legacy JSON recall frame can both describe
  /// the same revoke; the callback must fire once).
  final Set<String> _revokedMessageIDs = <String>{};
  static const int _maxRevokedHistory = 1024;

  Future<void> _handleRevokeNotification(Message msg) async {
    final detail = _decodeDetail(msg);
    final clientMsgID = '${detail['clientMsgID'] ?? ''}';
    if (clientMsgID.isEmpty) return;
    final revokeTime = _asInt(detail['revokeTime']) ?? msg.sendTime;
    Map<String, dynamic>? original;
    try {
      original = await _localDB.getMessage(clientMsgID);
    } catch (_) {}

    final info = RevokedInfo(
      revokerID: msg.sendID,
      clientMsgID: clientMsgID,
      revokeTime: revokeTime,
      sourceMessageSendTime: original?['send_time'] as int?,
      sourceMessageSendID: original?['send_id'] as String?,
      sourceMessageSenderNickname: original?['sender_nickname'] as String?,
      sessionType: (msg.groupID ?? '').isNotEmpty
          ? ConversationType.group
          : ConversationType.single,
    );
    await _emitRevoked(info);
  }

  /// Parses the non-protobuf 2001 recall frame emitted by the backend
  /// (`{"reqIdentifier":2001,"data":"{\"conversationID\",\"seq\",\"isRecall\":true}"}`).
  /// The frame carries no clientMsgID, so the cached row is resolved by
  /// conversation + seq. When the message is not cached yet (fresh install,
  /// history not synced) it is pulled from `/msg/pull_msg_by_seq` and cached
  /// before the callback fires. Another revoke path may already have handled
  /// this message — the callback is deduped in [_emitRevoked].
  Future<void> _handleLegacyRecallFrame(String raw) async {
    final frame = PushCodec.decodeLegacyRecall(raw);
    if (frame == null) return;
    final conversationID = frame.conversationID;
    final seq = frame.seq;

    Map<String, dynamic>? original;
    Message? fetched;
    try {
      original = await _localDB.getMessageBySeq(conversationID, seq);
    } catch (_) {}
    if (original == null) {
      fetched = await _fetchMessageBySeq(conversationID, seq);
      // Failure fallback: an unresolved recall is dropped silently (the
      // message itself is still fetchable on the next history pull).
      if (fetched == null) return;
      try {
        await _localDB.insertMessage(fetched.toJson());
      } catch (_) {}
      try {
        original = await _localDB.getMessageBySeq(conversationID, seq);
      } catch (_) {}
    }

    final clientMsgID =
        '${original?['client_msg_id'] ?? fetched?.clientMsgID ?? ''}';
    if (clientMsgID.isEmpty) return;
    // Already turned into a revoke tip (e.g. by a 2101 that arrived first).
    if (_asInt(original?['content_type']) ==
        MessageType.revokeMessageNotification) {
      return;
    }

    final sendID = original?['send_id'] as String? ?? fetched?.sendID;
    final info = RevokedInfo(
      revokerID: sendID ?? frame.userID,
      clientMsgID: clientMsgID,
      revokeTime: frame.revokeTime ?? DateTime.now().millisecondsSinceEpoch,
      sourceMessageSendTime:
          original?['send_time'] as int? ?? fetched?.sendTime,
      sourceMessageSendID: sendID,
      sourceMessageSenderNickname:
          original?['sender_nickname'] as String? ?? fetched?.senderNickname,
      sessionType:
          '${original?['group_id'] ?? fetched?.groupID ?? ''}'.isNotEmpty ||
                  conversationID.startsWith('sg_')
              ? ConversationType.superGroup
              : ConversationType.single,
    );
    await _emitRevoked(info);
  }

  /// Resolves a single message by conversation + seq through
  /// `/msg/pull_msg_by_seq` (OpenIM `begin/end/num/order` shape). Returns null
  /// on any transport/protocol failure so the recall path can degrade quietly.
  Future<Message?> _fetchMessageBySeq(String conversationID, int seq) async {
    try {
      final resp = await _http.postRaw('/msg/pull_msg_by_seq', data: {
        'userID': _userID,
        'conversationID': conversationID,
        'begin': seq,
        'end': seq,
        'num': 1,
        'order': 1,
      }).timeout(const Duration(seconds: 5));
      final data = resp['data'];
      if (data is! Map) return null;
      final raw = data['messages'];
      if (raw is! List) return null;
      Message? fallback;
      for (final item in raw) {
        if (item is! Map) continue;
        try {
          final msg = Message.fromJson(Map<String, dynamic>.from(item));
          if ((msg.seq ?? 0) == seq) return msg;
          fallback ??= msg;
        } catch (_) {}
      }
      return fallback;
    } catch (e) {
      log('legacy recall fetch failed for $conversationID#$seq: $e');
      return null;
    }
  }

  /// Fires the revoke listener once per message and mirrors the revoke tip
  /// into the local cache.
  Future<void> _emitRevoked(RevokedInfo info) async {
    final clientMsgID = info.clientMsgID ?? '';
    if (clientMsgID.isEmpty) return;
    if (!_revokedMessageIDs.add(clientMsgID)) return;
    while (_revokedMessageIDs.length > _maxRevokedHistory) {
      _revokedMessageIDs.remove(_revokedMessageIDs.first);
    }
    _advancedMsgListener?.newRecvMessageRevoked(info);
    await _applyRevokeToCache(info);
  }

  Future<void> _applyRevokeToCache(RevokedInfo info) async {
    final clientMsgID = info.clientMsgID ?? '';
    if (clientMsgID.isEmpty) return;
    try {
      await _localDB.updateMessage(clientMsgID, {
        'content_type': MessageType.revokeMessageNotification,
        'content': jsonEncode({
          'revokerID': info.revokerID,
          'clientMsgID': clientMsgID,
          'revokeTime': info.revokeTime,
          'sessionType': info.sessionType,
        }),
      });
    } catch (_) {}
  }

  /// Group read receipt (`2155`): `{"groupID":"g","msgIDList":["..."]}`.
  ///
  /// The push stays intentionally small (no per-reader breakdown), so the
  /// real counters are fetched from `/msg/get_group_message_read_num` and the
  /// callback reports them per message. Any `readMembers` the backend may add
  /// later is passed through when present.
  Future<void> _handleGroupReadReceiptNotification(Message msg) async {
    final detail = _decodeDetail(msg);
    final groupID = '${detail['groupID'] ?? msg.groupID ?? ''}';
    final msgIDList = <String>[
      ..._stringList(detail['msgIDList']),
      ..._stringList(detail['msgIDs']),
    ];
    if (groupID.isEmpty || msgIDList.isEmpty) return;
    final conversationID = 'sg_$groupID';

    try {
      await _localDB.markMessagesReadByIDs(msgIDList);
    } catch (_) {}

    final pushedReadMembers = <Map<String, dynamic>>[];
    final rawReadMembers = detail['readMembers'];
    if (rawReadMembers is List) {
      for (final item in rawReadMembers.whereType<Map>()) {
        pushedReadMembers.add(Map<String, dynamic>.from(item));
      }
    }

    final readInfo = <Map<String, dynamic>>[];
    for (final id in msgIDList) {
      final counts = await _fetchGroupReadCounts(conversationID, id);
      readInfo.add({
        'clientMsgID': id,
        'hasReadCount': counts?['read'] ?? 1,
        'unreadCount': counts?['unread'] ?? 0,
        'readMembers': pushedReadMembers,
      });
    }

    final receipt = GroupMessageReceipt.fromJson({
      'conversationID': conversationID,
      'groupMessageReadInfo': readInfo,
    });
    _advancedMsgListener?.recvGroupReadReceipt(receipt);
  }

  /// `{read, unread}` for one group message, or null when the lookup fails
  /// (the receipt then keeps its legacy "someone read it" defaults).
  Future<Map<String, int>?> _fetchGroupReadCounts(
      String conversationID, String clientMsgID) async {
    try {
      final data = await _post('/msg/get_group_message_read_num', {
        'conversationID': conversationID,
        'clientMsgID': clientMsgID,
      }).timeout(const Duration(seconds: 3));
      if (data == null) return null;
      return {
        'read': _asInt(data['readNum']) ?? 0,
        'unread': _asInt(data['unreadNum']) ?? 0,
      };
    } catch (e) {
      log('group read count fetch failed for $clientMsgID: $e');
      return null;
    }
  }

  /// One page of group message readers
  /// (`/msg/get_group_message_read_members`). [page] wins over [offset] when
  /// positive; the backend caps the page size at 200.
  Future<GroupMessageReadMembers?> _fetchGroupReadMembersPage(
    String conversationID,
    String clientMsgID, {
    int offset = 0,
    int limit = 50,
    int page = 0,
  }) async {
    final groupID = conversationID.startsWith('sg_')
        ? conversationID.substring(3)
        : conversationID;
    final size = limit <= 0 ? 20 : min(limit, 200);
    try {
      final data = await _post('/msg/get_group_message_read_members', {
        'groupID': groupID,
        'conversationID': conversationID,
        'clientMsgID': clientMsgID,
        'page': page > 0 ? page : offset ~/ size + 1,
        'size': size,
      });
      if (data == null) return null;
      return GroupMessageReadMembers.fromJson({
        ...data,
        'groupID': groupID,
        'clientMsgID': clientMsgID,
      });
    } catch (e) {
      log('group read members fetch failed for $clientMsgID: $e');
      return null;
    }
  }

  /// Every reader ID of a message (pages of 200, hard stop at 50 pages).
  Future<Set<String>> _fetchAllGroupReadMemberIDs(
      String conversationID, String clientMsgID) async {
    final ids = <String>{};
    var page = 1;
    var total = 0;
    while (page <= 50) {
      final data = await _fetchGroupReadMembersPage(
        conversationID,
        clientMsgID,
        page: page,
        limit: 200,
      );
      if (data == null) break;
      total = data.total;
      for (final m in data.readMembers) {
        if (m.userID.isNotEmpty) ids.add(m.userID);
      }
      if (data.readMembers.isEmpty || ids.length >= total) break;
      page += 1;
    }
    return ids;
  }

  /// Full member list of a group (used to derive the unread receipt tab).
  Future<List<GroupMembersInfo>> _fetchGroupMemberInfos(String groupID) async {
    if (groupID.isEmpty) return const [];
    try {
      final data = await _post('/group/get_group_member_list', {
        'groupID': groupID,
      });
      final raw = data?['members'];
      if (raw is! List) return const [];
      return [
        for (final item in raw.whereType<Map>())
          GroupMembersInfo.fromJson(Map<String, dynamic>.from(item)),
      ];
    } catch (e) {
      log('group member fetch failed for $groupID: $e');
      return const [];
    }
  }

  Future<void> _handleReadReceiptNotification(Message msg) async {
    final detail = _decodeDetail(msg);
    final conversationID = '${detail['conversationID'] ?? ''}'.isNotEmpty
        ? '${detail['conversationID']}'
        : (msg.conversationID ?? _conversationIDForMessage(msg));
    final hasReadSeq = _asInt(detail['hasReadSeq']) ?? 0;

    final readIDs = <String>[];
    try {
      final rows = await _localDB.getMessages(
          conversationID: conversationID, limit: 5000);
      for (final row in rows) {
        final seq = _asInt(row['seq']) ?? 0;
        if (seq > 0 && seq <= hasReadSeq) {
          final id = '${row['client_msg_id'] ?? ''}';
          if (id.isNotEmpty) readIDs.add(id);
        }
      }
      if (hasReadSeq > 0) {
        await _localDB.markConversationMessagesReadThrough(
            conversationID, hasReadSeq);
      }
    } catch (_) {}

    _advancedMsgListener?.recvC2CReadReceipt([
      ReadReceiptInfo(
        userID: msg.sendID,
        msgIDList: readIDs,
        readTime: msg.sendTime,
        msgFrom: msg.msgFrom,
        contentType: MessageType.readReceiptNotification,
        sessionType: ConversationType.single,
      ),
    ]);
  }

  Future<void> _dispatchFriendGroupNotification(
      Message msg, int contentType) async {
    final detail = _decodeDetail(msg);
    if (contentType >= MessageType.friendNotificationBegin &&
        contentType < MessageType.groupNotificationBegin) {
      await _dispatchFriendNotification(msg, contentType, detail);
    } else if (contentType >= MessageType.groupNotificationBegin &&
        contentType <= MessageType.groupNotificationEnd) {
      await _dispatchGroupNotification(msg, contentType, detail);
    }
  }

  Future<void> _dispatchFriendNotification(
      Message msg, int contentType, Map<String, dynamic> detail) async {
    final listener = _friendshipListener;
    if (listener == null) return;

    final other = _otherUserID(detail, msg);
    switch (contentType) {
      case MessageType.friendApplicationApprovedNotification:
        final friend = await _fetchFriendInfo(other);
        if (friend != null) listener.friendAdded(friend);
      case MessageType.friendApplicationRejectedNotification:
        listener.friendApplicationRejected(_friendApplication(
          detail,
          msg,
          handleResult: 0,
        ));
      case MessageType.friendApplicationNotification:
        listener.friendApplicationAdded(_friendApplication(detail, msg));
      case MessageType.friendAddedNotification:
        final friend = await _fetchFriendInfo(other);
        if (friend != null) listener.friendAdded(friend);
      case MessageType.friendDeletedNotification:
        final friend = await _fetchFriendInfo(other) ??
            FriendInfo(friendUserID: other, userID: other);
        try {
          await _localDB.deleteFriend(other);
        } catch (_) {}
        listener.friendDeleted(friend);
      case MessageType.friendRemarkSetNotification:
        final friend = await _fetchFriendInfo(other);
        if (friend != null) listener.friendInfoChanged(friend);
      case MessageType.blackAddedNotification:
        try {
          await _localDB.insertBlack({
            'ownerUserID': _userID,
            'blockUserID': other,
            'userID': other,
            'createTime': msg.sendTime,
            'addSource': 0,
          });
        } catch (_) {}
        listener.blackAdded(_blackInfo(other));
      case MessageType.blackDeletedNotification:
        try {
          await _localDB.deleteBlack(other);
        } catch (_) {}
        listener.blackDeleted(_blackInfo(other));
    }
  }

  Future<void> _dispatchGroupNotification(
      Message msg, int contentType, Map<String, dynamic> detail) async {
    final listener = _groupListener;
    final groupID = '${detail['groupID'] ?? msg.groupID ?? ''}';
    if (groupID.isEmpty) return;
    if (listener == null) {
      // Accepted applications still refresh the local group cache even when
      // no listener is registered.
      if (contentType == MessageType.groupApplicationAcceptedNotification) {
        await _refreshJoinedGroups();
      }
      return;
    }

    switch (contentType) {
      case MessageType.joinGroupApplicationNotification:
        final applicant =
            '${detail['applicantUserID'] ?? detail['userID'] ?? msg.sendID ?? ''}';
        listener.groupApplicationAdded(_groupApplication(
          detail,
          msg,
          groupID: groupID,
          userID: applicant,
          handleResult: 0,
        ));
      case MessageType.groupApplicationAcceptedNotification:
        final accepted =
            '${detail['userID'] ?? detail['applicantUserID'] ?? ''}';
        listener.groupApplicationAccepted(_groupApplication(
          detail,
          msg,
          groupID: groupID,
          userID: accepted.isEmpty ? (_userID ?? '') : accepted,
          handleResult: 1,
        ));
        if (accepted.isEmpty || accepted == _userID) {
          listener.joinedGroupAdded(await _fetchGroupInfo(groupID));
        }
        await _refreshJoinedGroups();
      case MessageType.groupApplicationRejectedNotification:
        final rejected =
            '${detail['userID'] ?? detail['applicantUserID'] ?? ''}';
        listener.groupApplicationRejected(_groupApplication(
          detail,
          msg,
          groupID: groupID,
          userID: rejected.isEmpty ? (_userID ?? '') : rejected,
          handleResult: 0,
        ));
      case MessageType.groupCreatedNotification:
      case MessageType.memberInvitedNotification:
        final invited = _stringList(detail['invitedUserIDList']);
        if (contentType == MessageType.groupCreatedNotification ||
            invited.isEmpty ||
            invited.contains(_userID)) {
          final group = await _fetchGroupInfo(groupID);
          listener.joinedGroupAdded(group);
          if (contentType == MessageType.memberInvitedNotification) {
            final member = await _fetchGroupMember(groupID, _userID ?? '');
            listener.groupMemberAdded(member);
          }
        } else {
          for (final uid in invited) {
            listener.groupMemberAdded(await _fetchGroupMember(groupID, uid));
          }
        }
      case MessageType.groupInfoSetNotification:
        listener.groupInfoChanged(await _fetchGroupInfo(groupID));
      case MessageType.memberQuitNotification:
        final quitUser = '${detail['quitUserID'] ?? msg.sendID ?? ''}';
        if (quitUser.isNotEmpty && quitUser == _userID) {
          final group = await _fetchGroupInfo(groupID);
          listener.joinedGroupDeleted(group);
          try {
            await _localDB.deleteGroup(groupID);
            await _localDB.deleteGroupMembers(groupID);
          } catch (_) {}
        } else if (quitUser.isNotEmpty) {
          listener
              .groupMemberDeleted(await _fetchGroupMember(groupID, quitUser));
        }
      case MessageType.groupOwnerTransferredNotification:
        final group = await _fetchGroupInfo(groupID);
        listener.groupInfoChanged(group);
        final uid = '${detail['userID'] ?? detail['newOwnerUserID'] ?? ''}';
        if (uid.isNotEmpty) {
          listener
              .groupMemberInfoChanged(await _fetchGroupMember(groupID, uid));
        }
      case MessageType.memberKickedNotification:
        final kicked = <String>[
          ..._stringList(detail['kickedUserIDList']),
          ..._stringList(detail['kickedUserList']),
        ];
        if (kicked.isEmpty) {
          final uid = '${detail['userID'] ?? ''}';
          if (uid.isNotEmpty) kicked.add(uid);
        }
        if (kicked.contains(_userID)) {
          final group = await _fetchGroupInfo(groupID);
          listener.joinedGroupDeleted(group);
          try {
            await _localDB.deleteGroup(groupID);
            await _localDB.deleteGroupMembers(groupID);
          } catch (_) {}
        } else {
          for (final uid in kicked) {
            listener.groupMemberDeleted(await _fetchGroupMember(groupID, uid));
          }
        }
      case MessageType.memberEnterNotification:
        final uid = '${detail['entrantUserID'] ?? detail['userID'] ?? ''}';
        if (uid.isNotEmpty) {
          listener.groupMemberAdded(await _fetchGroupMember(groupID, uid));
        }
      case MessageType.dismissGroupNotification:
        final group = await _fetchGroupInfo(groupID);
        listener.groupDismissed(group);
        listener.joinedGroupDeleted(group);
        try {
          await _localDB.deleteGroup(groupID);
          await _localDB.deleteGroupMembers(groupID);
        } catch (_) {}
      case MessageType.groupMemberMutedNotification:
      case MessageType.groupMemberCancelMutedNotification:
      case MessageType.groupMemberInfoChangedNotification:
      case MessageType.groupMemberSetToAdminNotification:
      case MessageType.groupMemberSetToOrdinaryUserNotification:
        final uid = '${detail['userID'] ?? ''}';
        if (uid.isNotEmpty) {
          listener
              .groupMemberInfoChanged(await _fetchGroupMember(groupID, uid));
        }
    }
  }

  GroupApplicationInfo _groupApplication(
    Map<String, dynamic> detail,
    Message msg, {
    required String groupID,
    required String userID,
    required int handleResult,
  }) {
    final reqMsg = detail['reqMsg']?.toString();
    return GroupApplicationInfo(
      groupID: groupID,
      userID: userID.isEmpty ? null : userID,
      // Older payloads use `applicantUserID`; expose it on both fields so the
      // Flutter UI can render the applicant without extra lookups.
      nickname: detail['nickname']?.toString(),
      groupName: detail['groupName']?.toString(),
      groupFaceURL: detail['groupFaceURL']?.toString(),
      ownerUserID: detail['ownerUserID']?.toString(),
      handleResult: handleResult,
      reqMsg: reqMsg,
      reqTime: msg.sendTime,
      createTime: msg.sendTime,
      handleUserID: msg.sendID,
      handledTime: msg.sendTime,
      inviterUserID: detail['inviterUserID']?.toString(),
      joinSource: _asInt(detail['joinSource']),
    );
  }

  /// Re-pulls the joined-group list after an application was accepted so the
  /// sidebar/group cache reflects the new membership even when the 1509
  /// member-invited tip is missed.
  Future<void> _refreshJoinedGroups() async {
    final userID = _userID;
    if (userID == null) return;
    try {
      await _sync.incrementalJoinGroups(userID);
    } catch (_) {}
  }

  FriendApplicationInfo _friendApplication(
    Map<String, dynamic> detail,
    Message msg, {
    int? handleResult,
  }) {
    final from = '${detail['fromUserID'] ?? msg.sendID ?? ''}';
    final to = '${detail['toUserID'] ?? msg.recvID ?? ''}';
    return FriendApplicationInfo(
      fromUserID: from.isEmpty ? null : from,
      toUserID: to.isEmpty ? null : to,
      reqMsg: detail['reqMsg']?.toString(),
      handleResult: handleResult ?? _asInt(detail['handleResult']) ?? 0,
      createTime: msg.sendTime,
      handleTime: msg.sendTime,
    );
  }

  BlacklistInfo _blackInfo(String userID) =>
      BlacklistInfo(ownerUserID: _userID, blockUserID: userID, userID: userID);

  String _otherUserID(Map<String, dynamic> detail, Message msg) {
    final from = '${detail['fromUserID'] ?? ''}';
    final to = '${detail['toUserID'] ?? ''}';
    final owner = '${detail['ownerUserID'] ?? ''}';
    final friend = '${detail['friendUserID'] ?? ''}';
    for (final candidate in [from, to, friend, owner]) {
      if (candidate.isNotEmpty && candidate != _userID) return candidate;
    }
    final sender = msg.sendID ?? '';
    if (sender.isNotEmpty && sender != _userID) return sender;
    return msg.recvID ?? '';
  }

  Future<FriendInfo?> _fetchFriendInfo(String userID) async {
    if (userID.isEmpty) return null;
    try {
      final resp = await _post('/friend/get_designated_friends', {
        'ownerUserID': _userID,
        'friendUserIDs': [userID],
      });
      final list = resp?['friendsInfo'] as List<dynamic>? ?? [];
      if (list.isNotEmpty) {
        final friend = FriendInfo.fromJson(list.first as Map<String, dynamic>);
        await _localDB.insertFriend(friend.toJson());
        return friend;
      }
    } catch (_) {}
    try {
      final local = await _localDB.getFriends();
      for (final row in local) {
        final friend = FriendInfo.fromJson(ZimLocalDB.camelizeRow(row));
        if ((friend.friendUserID ?? friend.userID) == userID) return friend;
      }
    } catch (_) {}
    return FriendInfo(friendUserID: userID, userID: userID);
  }

  Future<GroupInfo> _fetchGroupInfo(String groupID) async {
    try {
      final resp = await _post('/group/get_groups_info', {
        'groupIDs': [groupID],
      });
      final list = resp?['groupInfos'] as List<dynamic>? ??
          resp?['groupsInfo'] as List<dynamic>? ??
          [];
      if (list.isNotEmpty) {
        final group = GroupInfo.fromJson(list.first as Map<String, dynamic>);
        await _localDB.insertGroup(group.toJson());
        return group;
      }
    } catch (_) {}
    try {
      final local = await _localDB.getGroup(groupID);
      if (local != null) {
        return GroupInfo.fromJson(ZimLocalDB.camelizeRow(local));
      }
    } catch (_) {}
    return GroupInfo(groupID: groupID);
  }

  Future<GroupMembersInfo> _fetchGroupMember(
      String groupID, String userID) async {
    try {
      final resp = await _post('/group/get_group_members_info', {
        'groupID': groupID,
        'userIDs': [userID],
      });
      final list = resp?['members'] as List<dynamic>? ?? [];
      if (list.isNotEmpty) {
        final member =
            GroupMembersInfo.fromJson(list.first as Map<String, dynamic>);
        await _localDB.insertGroupMember(member.toJson());
        return member;
      }
    } catch (_) {}
    return GroupMembersInfo(groupID: groupID, userID: userID);
  }

  Future<Set<String>> _localConversationIDs() async {
    try {
      final rows = await _localDB.getConversations();
      return rows
          .map((row) => '${row['conversation_id'] ?? ''}')
          .where((id) => id.isNotEmpty)
          .toSet();
    } catch (_) {
      return <String>{};
    }
  }

  Future<void> _notifyConversationChanged({Set<String>? previousIds}) async {
    final listener = _conversationListener;
    final known = previousIds ?? await _localConversationIDs();
    List<ConversationInfo> convs;
    try {
      convs = await _fetchConversations();
    } catch (_) {
      convs = await _localConversations();
    }
    if (listener == null) return;
    final newOnes =
        convs.where((c) => !known.contains(c.conversationID)).toList();
    try {
      if (newOnes.isNotEmpty) listener.newConversation(newOnes);
      listener.conversationChanged(convs);
      var total = 0;
      for (final c in convs) {
        total += c.unreadCount;
      }
      listener.totalUnreadMessageCountChanged(total);
    } catch (e) {
      log('conversation listener failed: $e');
    }
  }

  Future<List<ConversationInfo>> _fetchConversations() async {
    final resp = await _post('/conversation/get_sorted_conversation_list', {
      'userID': _userID,
    });
    final full = resp?['conversations'] as List<dynamic>? ?? [];
    final elems = resp?['conversationElems'] as List<dynamic>? ?? [];
    final list = full.isNotEmpty ? full : elems;
    final convs = <ConversationInfo>[];
    for (final entry in list) {
      try {
        final item = Map<String, dynamic>.from(entry as Map);
        // Full rows are flat; the SDK contract also accepts nested objects.
        final nested = item['conversation'];
        final raw = nested is Map ? Map<String, dynamic>.from(nested) : item;
        final conv = ConversationInfo.fromJson(raw);
        if (conv.conversationID.isNotEmpty) convs.add(conv);
      } catch (_) {}
    }
    if (convs.isNotEmpty) {
      try {
        await _localDB
            .insertConversations(convs.map((c) => c.toJson()).toList());
      } catch (_) {}
    }
    return convs;
  }

  Future<List<ConversationInfo>> _localConversations() async {
    try {
      final rows = await _localDB.getConversations();
      return rows
          .map((row) => ConversationInfo.fromJson(ZimLocalDB.camelizeRow(row)))
          .where((c) => c.conversationID.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Merges a pushed message into the local conversation preview. The server
  /// list is still fetched afterwards; this keeps the list working when the
  /// follow-up HTTP refresh fails.
  Future<void> _touchLocalConversation(
    Message msg, {
    bool countUnread = true,
  }) async {
    final conversationID = msg.conversationID ?? _conversationIDForMessage(msg);
    if (conversationID.isEmpty) return;
    try {
      final existing = await _localDB.getConversation(conversationID);
      final isNotification = msg.sessionType == 3;
      final isGroup = (msg.groupID ?? '').isNotEmpty;
      final now = DateTime.now().millisecondsSinceEpoch;
      final row = existing ??
          <String, dynamic>{
            'conversation_id': conversationID,
            'conversation_type': isNotification
                ? ConversationType.notification
                : (isGroup ? ConversationType.group : ConversationType.single),
            'user_id': isGroup ? '' : _peerUserID(msg),
            'group_id': msg.groupID ?? '',
            'recv_msg_opt': 0,
            'unread_count': 0,
            'is_pinned': 0,
            'max_seq': 0,
            'min_seq': 0,
            'has_read_seq': 0,
            'create_time': msg.sendTime ?? now,
          };
      row['latest_msg'] = jsonEncode(msg.toJson());
      row['latest_msg_send_time'] = msg.sendTime ?? now;
      row['update_time'] = now;
      row['max_seq'] = max(_asInt(row['max_seq']) ?? 0, msg.seq ?? 0);
      if (countUnread &&
          !isNotification &&
          msg.sendID != null &&
          msg.sendID != _userID) {
        row['unread_count'] = (_asInt(row['unread_count']) ?? 0) + 1;
      }
      await _localDB.insertConversation(row);
    } catch (_) {}
  }

  String _peerUserID(Message msg) {
    if (msg.sendID != null && msg.sendID != _userID) return msg.sendID!;
    return msg.recvID ?? '';
  }

  String _conversationIDForMessage(Message msg) {
    final isNotification = msg.sessionType == 3;
    final prefix = isNotification ? 'n' : null;
    if ((msg.groupID ?? '').isNotEmpty) {
      return '${prefix ?? 'sg'}_${msg.groupID}';
    }
    final sender = msg.sendID ?? '';
    final receiver = msg.recvID ?? _userID ?? '';
    final ids = <String>[sender, receiver]..sort();
    return '${prefix ?? 'si'}_${ids[0]}_${ids[1]}';
  }

  Map<String, dynamic> _decodeDetail(Message msg) {
    final raw = msg.notificationElem?.detail;
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  static int? _asInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  static List<String> _stringList(dynamic raw) {
    if (raw is! List) return const [];
    return raw.map((e) => '$e').where((e) => e.isNotEmpty).toList();
  }

  // ─── Login sync + history paging ───

  Future<void> _syncAfterLogin() async {
    if (_userID == null) return;
    var reinstall = false;
    try {
      reinstall = (await _localDB.getConversations()).isEmpty;
    } catch (_) {}
    _conversationListener?.syncServerStart(reinstall);
    var lastProgress = -1;
    try {
      final result = await _sync.syncAll(_userID!, onProgress: (progress) {
        if (progress != lastProgress) {
          lastProgress = progress;
          _conversationListener?.syncServerProgress(progress);
        }
      });
      reinstall = reinstall || result.full;
      if (!result.isClean) {
        log('login sync completed with errors: ${result.errors.join('; ')}');
      }
      _conversationListener?.syncServerFinish(reinstall);
    } catch (e) {
      log('login sync failed: $e');
      _conversationListener?.syncServerFailed(reinstall);
    }
  }

  Future<AdvancedMessage> _historyPage({
    required String conversationID,
    int? startSeq,
    required int count,
    required bool newest,
  }) async {
    final size = count <= 0 ? 40 : min(count, 500);
    if (conversationID.isEmpty) {
      return AdvancedMessage(messageList: const [], isEnd: true);
    }

    ConversationInfo? conv;
    try {
      final local = await _localDB.getConversation(conversationID);
      if (local != null) {
        conv = ConversationInfo.fromJson(ZimLocalDB.camelizeRow(local));
      }
    } catch (_) {}
    if (conv?.maxSeq == null || (conv?.maxSeq ?? 0) <= 0) {
      try {
        final resp = await _post('/conversation/get_conversation', {
          'ownerUserID': _userID,
          'conversationID': conversationID,
        });
        final data = resp?['conversation'] as Map<String, dynamic>? ?? resp;
        if (data != null && data['conversationID'] != null) {
          conv = ConversationInfo.fromJson(data);
        }
      } catch (_) {}
    }

    var maxSeq = conv?.maxSeq ?? 0;
    if (maxSeq <= 0) {
      try {
        final rows = await _localDB.getMessages(
            conversationID: conversationID, limit: 1);
        if (rows.isNotEmpty) maxSeq = _asInt(rows.first['seq']) ?? 0;
      } catch (_) {}
    }
    if (maxSeq <= 0) {
      return AdvancedMessage(messageList: const [], isEnd: true);
    }

    late int beginSeq;
    late int endSeq;
    if (newest) {
      if (startSeq == null) {
        endSeq = maxSeq;
        beginSeq = max(1, endSeq - size + 1);
      } else {
        beginSeq = startSeq + 1;
        endSeq = min(maxSeq, beginSeq + size - 1);
      }
    } else {
      if (startSeq == null) {
        endSeq = maxSeq;
      } else {
        endSeq = startSeq - 1;
      }
      beginSeq = max(1, endSeq - size + 1);
    }

    if (beginSeq > endSeq) {
      return AdvancedMessage(messageList: const [], isEnd: true);
    }
    final messages = await _sync.pullMessagesBySeqRange(
      conversationID,
      beginSeq,
      endSeq,
    );
    final minSeq = conv?.minSeq ?? 1;
    final isEnd = newest
        ? endSeq >= maxSeq
        : (beginSeq <= max(1, minSeq) || messages.isEmpty);
    final lastMinSeq =
        messages.isEmpty ? beginSeq : (messages.last.seq ?? beginSeq);
    return AdvancedMessage(
      messageList: messages,
      isEnd: isEnd,
      lastMinSeq: lastMinSeq,
    );
  }

  // ─── Helpers ───

  /// Builds a local media message placeholder (no upload yet).
  Message _newMediaMessage({
    required int contentType,
    PictureElem? pictureElem,
    SoundElem? soundElem,
    VideoElem? videoElem,
    FileElem? fileElem,
  }) =>
      Message(
        clientMsgID: const Uuid().v4(),
        contentType: contentType,
        pictureElem: pictureElem,
        soundElem: soundElem,
        videoElem: videoElem,
        fileElem: fileElem,
        sendID: _userID,
        createTime: DateTime.now().millisecondsSinceEpoch,
        status: MessageStatus.sending,
      );

  /// `create*MessageByURL` arguments wrap the element under its key
  /// (`{"videoElem": {...}}`), while the older API passes flat fields.
  static Map<String, dynamic> _unwrapElem(
      Map<String, dynamic> args, String key) {
    final nested = args[key];
    if (nested is Map) return Map<String, dynamic>.from(nested);
    return args;
  }

  /// POSTs a message to `/msg/send_msg` and mirrors it into the local cache.
  Future<Message> _sendMessage(
    Message message, {
    required String recvID,
    required String groupID,
  }) async {
    final req = {
      'sendID': _userID,
      'recvID': recvID,
      if (groupID.isNotEmpty) 'groupID': groupID,
      'contentType': message.contentType ?? MessageType.text,
      // The official wire format stores the payload in a single JSON
      // `content` string (text: {"content":"..."}, media: element JSON).
      'content': MessageContent.encode(message),
      'clientMsgID': message.clientMsgID ?? const Uuid().v4(),
      'senderPlatformID': _platformID ?? 1,
      'sessionType': groupID.isNotEmpty ? 2 : 1,
    };

    try {
      final resp = await _post('/msg/send_msg', req);
      final data = resp?['message'] as Map<String, dynamic>? ?? resp ?? {};
      final result = Message.fromJson(data);
      result.conversationID ??=
          groupID.isNotEmpty ? 'sg_$groupID' : _conversationID(recvID, 1);
      await _cacheMessage(result);
      return result;
    } catch (_) {
      // Keep the failed message locally so the UI can offer a retry.
      message.status = MessageStatus.sending;
      message.conversationID ??=
          groupID.isNotEmpty ? 'sg_$groupID' : _conversationID(recvID, 1);
      await _cacheMessage(message);
      rethrow;
    }
  }

  /// Best-effort local cache write: a closed/uninitialised DB (or a test
  /// without sqflite) must never fail an otherwise successful send/upload.
  Future<void> _cacheMessage(Message message) async {
    try {
      await _localDB.insertMessage(message.toJson());
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> _post(
      String path, Map<String, dynamic> data) async {
    final resp = await _http.postRaw(path, data: data);
    return resp['data'] as Map<String, dynamic>?;
  }

  String _conversationID(String sourceID, int sessionType) {
    if (sessionType == 1) {
      // C2C
      final ids = <String>[_userID ?? '', sourceID]..sort();
      return 'si_${ids[0]}_${ids[1]}';
    } else if (sessionType == 2) {
      return 'sg_$sourceID';
    }
    return sourceID;
  }

  void dispose() {
    _wsClient.dispose();
    _wsSub?.cancel();
  }
}
