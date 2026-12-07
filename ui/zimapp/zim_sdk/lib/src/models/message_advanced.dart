part of 'message.dart';

class AdvancedTextElem {
  String? text;
  List<MessageEntity>? messageEntityList;

  AdvancedTextElem({this.text, this.messageEntityList});

  AdvancedTextElem.fromJson(Map<String, dynamic> json) {
    text = json['text'];
    messageEntityList = json['messageEntityList'] == null
        ? null
        : (json['messageEntityList'] as List)
            .map((e) => MessageEntity.fromJson(e))
            .toList();
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['text'] = text;
    data['messageEntityList'] =
        messageEntityList?.map((e) => e.toJson()).toList();
    return data;
  }
}

class MessageEntity {
  String? type;
  int? offset;
  int? length;
  String? url;
  String? ex;

  MessageEntity({this.type, this.offset, this.length, this.url, this.ex});

  MessageEntity.fromJson(Map<String, dynamic> json) {
    type = json['type'];
    offset = json['offset'];
    length = json['length'];
    url = json['url'];
    ex = json['ex'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['type'] = type;
    data['offset'] = offset;
    data['length'] = length;
    data['url'] = url;
    data['ex'] = ex;
    return data;
  }
}

/// Group message read information
class GroupHasReadInfo {
  /// Total number of reads
  int? hasReadCount;

  int? unreadCount;

  GroupHasReadInfo.fromJson(Map<String, dynamic> json) {
    hasReadCount = json['hasReadCount'] ?? 0;
    unreadCount = json['unreadCount'] ?? 0;
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['hasReadCount'] = hasReadCount;
    data['unreadCount'] = unreadCount;
    return data;
  }
}

/// Message read receipt information
class ReadReceiptInfo {
  /// Sender ID
  String? userID;

  /// Group ID
  String? groupID;

  /// List of clientMsgIDs for read messages
  List<String>? msgIDList;

  /// Read time
  int? readTime;

  /// Message source
  int? msgFrom;

  /// Message type [MessageType]
  int? contentType;

  /// Conversation type [ConversationType]
  int? sessionType;

  ReadReceiptInfo(
      {this.userID,
      this.groupID,
      this.msgIDList,
      this.readTime,
      this.msgFrom,
      this.contentType,
      this.sessionType});

  ReadReceiptInfo.fromJson(Map<String, dynamic> json) {
    userID = json['uid'] ?? json['userID'];
    groupID = json['groupID'];
    if (json['msgIDList'] is List) {
      msgIDList = (json['msgIDList'] as List).map((e) => '$e').toList();
    }
    readTime = json['readTime'];
    msgFrom = json['msgFrom'];
    contentType = json['contentType'];
    sessionType = json['sessionType'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['userID'] = userID;
    data['msgIDList'] = msgIDList;
    data['readTime'] = readTime;
    data['msgFrom'] = msgFrom;
    data['contentType'] = contentType;
    data['sessionType'] = sessionType;
    return data;
  }
}

/// 群消息已读信息
class GroupMessageReceipt {
  late String conversationID;

  List<GroupMessageReadInfo> groupMessageReadInfo = [];

  GroupMessageReceipt.fromJson(Map<String, dynamic> json) {
    if (json['groupMessageReadInfo'] == null) {
      groupMessageReadInfo = [];
    } else {
      groupMessageReadInfo = (json['groupMessageReadInfo'] as List)
          .map((e) => GroupMessageReadInfo.fromJson(e))
          .toList();
    }
    conversationID = json['conversationID'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['groupMessageReadInfo'] = groupMessageReadInfo;
    data['conversationID'] = conversationID;
    return data;
  }
}

/// 群消息已读信息
class GroupMessageReadInfo {
  /// 已读的用户列表
  List<GroupMembersInfo>? readMembers;

  /// 已读总数
  int hasReadCount = 0;

  /// 发送此条消息时的群人数
  int unreadCount = 0;

  late String clientMsgID;

  GroupMessageReadInfo.fromJson(Map<String, dynamic> json) {
    if (json['readMembers'] == null) {
      readMembers = [];
    } else {
      readMembers = (json['readMembers'] as List)
          .map((e) => GroupMembersInfo.fromJson(e))
          .toList();
    }
    hasReadCount = json['hasReadCount'];
    unreadCount = json['unreadCount'];
    clientMsgID = json['clientMsgID'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['readMembers'] = readMembers;
    data['hasReadCount'] = hasReadCount;
    data['unreadCount'] = unreadCount;
    data['clientMsgID'] = clientMsgID;
    return data;
  }
}

/// One reader row of a group message (`/msg/get_group_message_read_members`).
class GroupMessageReadMember {
  String userID;
  String nickname;
  String faceURL;

  /// Read timestamp in milliseconds since the Unix epoch.
  int readTime;

  GroupMessageReadMember({
    this.userID = '',
    this.nickname = '',
    this.faceURL = '',
    this.readTime = 0,
  });

  GroupMessageReadMember.fromJson(Map<String, dynamic> json)
      : userID = '${json['userID'] ?? ''}',
        nickname = '${json['nickname'] ?? ''}',
        faceURL = '${json['faceURL'] ?? ''}',
        readTime = _asIntOrZero(json['readTime']);

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['userID'] = userID;
    data['nickname'] = nickname;
    data['faceURL'] = faceURL;
    data['readTime'] = readTime;
    return data;
  }

  static int _asIntOrZero(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }
}

/// Reader page + receipt counters for one group message.
///
/// Wire shape (`POST /msg/get_group_message_read_members`):
/// `{total, hasReadCount, unreadCount, readMembers:[{userID, nickname,
/// faceURL, readTime}]}`.
class GroupMessageReadMembers {
  String groupID;
  String clientMsgID;

  /// Total readers of the message (not limited by the page size).
  int total;
  int hasReadCount;
  int unreadCount;
  List<GroupMessageReadMember> readMembers;

  GroupMessageReadMembers({
    this.groupID = '',
    this.clientMsgID = '',
    this.total = 0,
    this.hasReadCount = 0,
    this.unreadCount = 0,
    List<GroupMessageReadMember>? readMembers,
  }) : readMembers = readMembers ?? [];

  GroupMessageReadMembers.fromJson(Map<String, dynamic> json)
      : groupID = '${json['groupID'] ?? ''}',
        clientMsgID = '${json['clientMsgID'] ?? ''}',
        total = GroupMessageReadMember._asIntOrZero(json['total']),
        hasReadCount =
            GroupMessageReadMember._asIntOrZero(json['hasReadCount']),
        unreadCount = GroupMessageReadMember._asIntOrZero(json['unreadCount']),
        readMembers = (json['readMembers'] is List)
            ? (json['readMembers'] as List)
                .whereType<Map>()
                .map((e) => GroupMessageReadMember.fromJson(
                    Map<String, dynamic>.from(e)))
                .toList()
            : <GroupMessageReadMember>[];

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['groupID'] = groupID;
    data['clientMsgID'] = clientMsgID;
    data['total'] = total;
    data['hasReadCount'] = hasReadCount;
    data['unreadCount'] = unreadCount;
    data['readMembers'] = readMembers.map((e) => e.toJson()).toList();
    return data;
  }
}

/// Offline push information
class OfflinePushInfo {
  /// Notification title
  String? title;

  /// Notification description
  String? desc;

  /// Extended content
  String? ex;

  /// iOS-specific
  String? iOSPushSound;

  /// iOS-specific
  bool? iOSBadgeCount;

  OfflinePushInfo(
      {this.title, this.desc, this.ex, this.iOSPushSound, this.iOSBadgeCount});

  OfflinePushInfo.fromJson(Map<String, dynamic> json) {
    title = json['title'];
    desc = json['desc'];
    ex = json['ex'];
    iOSPushSound = json['iOSPushSound'];
    iOSBadgeCount = json['iOSBadgeCount'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['title'] = title;
    data['desc'] = desc;
    data['ex'] = ex;
    data['iOSPushSound'] = iOSPushSound;
    data['iOSBadgeCount'] = iOSBadgeCount;
    return data;
  }
}

/// @ message user ID and nickname relationship object
class AtUserInfo {
  /// User ID who was @ mentioned
  String? atUserID;

  /// User nickname who was @ mentioned
  String? groupNickname;

  AtUserInfo({this.atUserID, this.groupNickname});

  AtUserInfo.fromJson(Map<String, dynamic> json) {
    atUserID = json['atUserID'];
    groupNickname = json['groupNickname'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['atUserID'] = atUserID;
    data['groupNickname'] = groupNickname;
    return data;
  }
}

/// Message revocation details
class RevokedInfo {
  /// Revoker's ID
  String? revokerID;

  /// Revoker's group role [GroupRoleLevel]
  int? revokerRole;

  /// Revoker's nickname
  String? revokerNickname;

  /// Message ID
  String? clientMsgID;

  /// Revocation time
  int? revokeTime;

  /// Message sending time
  int? sourceMessageSendTime;

  /// Message sender
  String? sourceMessageSendID;

  /// Message sender's nickname
  String? sourceMessageSenderNickname;

  /// Conversation type [ConversationType]
  int? sessionType;

  RevokedInfo({
    this.revokerID,
    this.revokerRole,
    this.revokerNickname,
    this.clientMsgID,
    this.revokeTime,
    this.sourceMessageSendTime,
    this.sourceMessageSendID,
    this.sourceMessageSenderNickname,
    this.sessionType,
  });

  RevokedInfo.fromJson(Map<String, dynamic> json) {
    revokerID = json['revokerID'];
    revokerRole = json['revokerRole'];
    revokerNickname = json['revokerNickname'];
    clientMsgID = json['clientMsgID'];
    revokeTime = json['revokeTime'];
    sourceMessageSendTime = json['sourceMessageSendTime'];
    sourceMessageSendID = json['sourceMessageSendID'];
    sourceMessageSenderNickname = json['sourceMessageSenderNickname'];
    sessionType = json['sessionType'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['revokerID'] = revokerID;
    data['revokerRole'] = revokerRole;
    data['revokerNickname'] = revokerNickname;
    data['clientMsgID'] = clientMsgID;
    data['revokeTime'] = revokeTime;
    data['sourceMessageSendTime'] = sourceMessageSendTime;
    data['sourceMessageSendID'] = sourceMessageSendID;
    data['sourceMessageSenderNickname'] = sourceMessageSenderNickname;
    data['sessionType'] = sessionType;
    return data;
  }
}

class AdvancedMessage {
  List<Message>? messageList;
  bool? isEnd;
  int? errCode;
  String? errMsg;
  int? lastMinSeq;

  AdvancedMessage({
    this.messageList,
    this.isEnd,
    this.errCode,
    this.errMsg,
    this.lastMinSeq,
  });

  AdvancedMessage.fromJson(Map<String, dynamic> json) {
    messageList = json['messageList'] == null
        ? null
        : (json['messageList'] as List)
            .map((e) => Message.fromJson(e))
            .toList();
    isEnd = json['isEnd'];
    errCode = json['errCode'];
    errMsg = json['errMsg'];
    lastMinSeq = json['lastMinSeq'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['messageList'] = messageList?.map((e) => e.toJson()).toList();
    data['isEnd'] = isEnd;
    data['errCode'] = errCode;
    data['errMsg'] = errMsg;
    data['lastMinSeq'] = lastMinSeq;
    return data;
  }
}

class RichMessageInfo {
  String? type;
  int? offset;
  int? length;
  String? url;
  String? info;

  RichMessageInfo({
    this.type,
    this.offset,
    this.length,
    this.url,
    this.info,
  });

  RichMessageInfo.fromJson(Map<String, dynamic> json) {
    type = json['type'];
    offset = json['offset'];
    length = json['length'];
    url = json['url'];
    info = json['info'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['type'] = type;
    data['offset'] = offset;
    data['length'] = length;
    data['url'] = url;
    data['info'] = info;
    return data;
  }
}

///////////////////// 消息修改相关/////////////////////
////////////////////////////////////////////////////
