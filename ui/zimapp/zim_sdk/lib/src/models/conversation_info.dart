import 'dart:convert';

import 'package:zim_sdk/zim_sdk.dart';

class ConversationInfo {
  // Unique identifier for the conversation
  String conversationID;

  // Type of the conversation (e.g., single, group, super group)
  int? conversationType;

  // User ID in case of a single chat
  String? userID;

  // Group ID in case of a group chat
  String? groupID;

  // Display name or nickname
  String? showName;

  // URL of the user's or group's profile picture
  String? faceURL;

  // Message reception option (0: normal, 1: do not accept messages, 2: accept online messages but not offline messages)
  int? recvMsgOpt;

  // Number of unread messages in the conversation
  int unreadCount = 0;

  // Latest message in the conversation
  Message? latestMsg;

  // Timestamp of the latest message
  int? latestMsgSendTime;

  // Draft text for the conversation
  String? draftText;

  // Timestamp when the draft text was created
  int? draftTextTime;

  // Indicates whether the conversation is pinned
  bool? isPinned;

  // Indicates whether the conversation is a private chat with features like self-destructing messages
  bool? isPrivateChat;

  // Duration for which messages are readable (in seconds)
  int? burnDuration;

  // Indicates whether the conversation has self-destructing messages enabled
  bool? isMsgDestruct;

  // Timestamp for self-destructing messages (in seconds)
  int? msgDestructTime;

  // Additional data or metadata
  String? ex;

  // Indicates whether the user is no longer in the group (if applicable)
  bool? isNotInGroup;

  // Group @ type, which includes @ all, @ individual, and announcement prompts
  int? groupAtType;

  // Highest message sequence in the conversation (used for history paging).
  int? maxSeq;

  // Lowest message sequence still available on the server.
  int? minSeq;

  // Sequence the owner has read up to.
  int? hasReadSeq;

  // Constructor to create a ConversationInfo object
  ConversationInfo({
    required this.conversationID,
    this.conversationType,
    this.userID,
    this.groupID,
    this.showName,
    this.faceURL,
    this.recvMsgOpt,
    this.unreadCount = 0,
    this.latestMsg,
    this.latestMsgSendTime,
    this.draftText,
    this.draftTextTime,
    this.isPrivateChat,
    this.burnDuration,
    this.isPinned,
    this.isNotInGroup,
    this.ex,
    this.groupAtType,
    this.isMsgDestruct,
    this.msgDestructTime,
    this.maxSeq,
    this.minSeq,
    this.hasReadSeq,
  });

  ConversationInfo.fromJson(Map<String, dynamic> json)
      : conversationID =
            json['conversationID'] ?? json['conversation_id'] ?? '' {
    conversationType = json['conversationType'] ?? json['conversation_type'];
    userID = json['userID'] ?? json['user_id'];
    groupID = json['groupID'] ?? json['group_id'];
    showName = json['showName'] ?? json['show_name'];
    faceURL = json['faceURL'] ?? json['face_url'];
    recvMsgOpt = json['recvMsgOpt'] ?? json['recv_msg_opt'];
    unreadCount = json['unreadCount'] ?? json['unread_count'] ?? 0;
    final rawLatestMsg = json['latestMsg'] ?? json['latest_msg'];
    try {
      if (rawLatestMsg is String && rawLatestMsg.isNotEmpty) {
        latestMsg = Message.fromJson(jsonDecode(rawLatestMsg));
      } else if (rawLatestMsg is Map) {
        latestMsg = Message.fromJson(Map<String, dynamic>.from(rawLatestMsg));
      }
    } catch (e) {}
    latestMsgSendTime =
        json['latestMsgSendTime'] ?? json['latest_msg_send_time'];
    draftText = json['draftText'] ?? json['draft_text'];
    draftTextTime = json['draftTextTime'] ?? json['draft_text_time'];
    isPinned = _asBool(json['isPinned'] ?? json['is_pinned']);
    isPrivateChat = _asBool(json['isPrivateChat'] ?? json['is_private_chat']);
    burnDuration = json['burnDuration'] ?? json['burn_duration'];
    isNotInGroup = _asBool(json['isNotInGroup'] ?? json['is_not_in_group']);
    groupAtType = json['groupAtType'] ?? json['group_at_type'];
    ex = json['ex'];
    isMsgDestruct = _asBool(json['isMsgDestruct'] ?? json['is_msg_destruct']);
    msgDestructTime = json['msgDestructTime'] ?? json['msg_destruct_time'];
    maxSeq = json['maxSeq'] ?? json['max_seq'];
    minSeq = json['minSeq'] ?? json['min_seq'];
    hasReadSeq = json['hasReadSeq'] ?? json['has_read_seq'];
  }

  static bool? _asBool(dynamic value) {
    if (value == null) return null;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final text = '$value'.toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0') return false;
    return null;
  }

  // Method to convert the ConversationInfo object to a JSON map
  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['conversationID'] = conversationID;
    data['conversationType'] = conversationType;
    data['userID'] = userID;
    data['groupID'] = groupID;
    data['showName'] = showName;
    data['faceURL'] = faceURL;
    data['recvMsgOpt'] = recvMsgOpt;
    data['unreadCount'] = unreadCount;
    data['latestMsg'] = latestMsg?.toJson();
    data['latestMsgSendTime'] = latestMsgSendTime;
    data['draftText'] = draftText;
    data['draftTextTime'] = draftTextTime;
    data['isPinned'] = isPinned;
    data['isPrivateChat'] = isPrivateChat;
    data['burnDuration'] = burnDuration;
    data['isNotInGroup'] = isNotInGroup;
    data['groupAtType'] = groupAtType;
    data['ex'] = ex;
    data['isMsgDestruct'] = isMsgDestruct;
    data['msgDestructTime'] = msgDestructTime;
    data['maxSeq'] = maxSeq;
    data['minSeq'] = minSeq;
    data['hasReadSeq'] = hasReadSeq;
    return data;
  }

  // Check if it's a single chat
  bool get isSingleChat => conversationType == ConversationType.single;

  // Check if it's a group chat
  bool get isGroupChat =>
      conversationType == ConversationType.group ||
      conversationType == ConversationType.superGroup;

  // Check if it's a valid conversation (not in a group if isNotInGroup is true)
  bool get isValid => isSingleChat || (isGroupChat && !isNotInGroup!);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ConversationInfo &&
          runtimeType == other.runtimeType &&
          conversationID == other.conversationID;

  @override
  int get hashCode => conversationID.hashCode;
}
