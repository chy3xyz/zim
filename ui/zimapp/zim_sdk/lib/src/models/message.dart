import 'dart:convert';
import 'dart:io';

import 'package:zim_sdk/zim_sdk.dart';

part 'message_elements.dart';
part 'message_advanced.dart';
part 'message_kv.dart';
part 'message_content.dart';

class Message {
  /// Message ID, a unique identifier.
  String? clientMsgID;

  /// Server-generated ID.
  String? serverMsgID;

  /// Conversation the message belongs to (REST rows and 2001 pushes).
  String? conversationID;

  /// Creation time.
  int? createTime;

  /// Sending time.
  int? sendTime;

  /// Conversation type [ConversationType].
  int? sessionType;

  /// Sender's ID.
  String? sendID;

  /// Receiver's ID.
  String? recvID;

  /// Source.
  int? msgFrom;

  /// Message type [MessageType].
  int? contentType;

  /// Platform [Platform].
  int? senderPlatformID;

  /// Sender's nickname.
  String? senderNickname;

  /// Sender's avatar.
  String? senderFaceUrl;

  /// Group ID.
  String? groupID;

  /// Message localEx.
  String? localEx;

  /// Message sequence number.
  int? seq;

  /// Whether it's read.
  bool? isRead;

  /// Read time.
  int? hasReadTime;

  /// Message sending status [MessageStatus].
  int? status;

  /// Is it a reaction.
  bool? isReact;

  /// Is it an external extension.
  bool? isExternalExtensions;

  /// Offline display content.
  OfflinePushInfo? offlinePush;

  /// Additional information.
  String? attachedInfo;

  /// Extended information.
  String? ex;

  /// Custom extended information, currently used for message time segmentation on the client side.
  Map<String, dynamic> exMap = {};

  /// Image.
  PictureElem? pictureElem;

  /// Voice.
  SoundElem? soundElem;

  /// Video.
  VideoElem? videoElem;

  /// File.
  FileElem? fileElem;

  /// @ Information.
  AtTextElem? atTextElem;

  /// Location.
  LocationElem? locationElem;

  /// Custom.
  CustomElem? customElem;

  /// Quote.
  QuoteElem? quoteElem;

  /// Merge.
  MergeElem? mergeElem;

  /// Notification.
  NotificationElem? notificationElem;

  /// Custom emoji.
  FaceElem? faceElem;

  /// Additional information.
  AttachedInfoElem? attachedInfoElem;

  /// Text content.
  TextElem? textElem;

  /// Business card.
  CardElem? cardElem;

  ///
  AdvancedTextElem? advancedTextElem;

  ///
  TypingElem? typingElem;

  StreamElem? streamElem;

  MarkdownTextElem? markdownTextElem;

  List<String>? dstUserIDs;

  Message({
    this.clientMsgID,
    this.serverMsgID,
    this.conversationID,
    this.createTime,
    this.sendTime,
    this.sessionType,
    this.sendID,
    this.recvID,
    this.msgFrom,
    this.contentType,
    this.senderPlatformID,
    this.senderNickname,
    this.senderFaceUrl,
    this.groupID,
    this.localEx,
    this.seq,
    this.isRead,
    this.hasReadTime,
    this.status,
    this.offlinePush,
    this.attachedInfo,
    this.ex,
    this.exMap = const <String, dynamic>{},
    this.pictureElem,
    this.soundElem,
    this.videoElem,
    this.fileElem,
    this.atTextElem,
    this.locationElem,
    this.customElem,
    this.quoteElem,
    this.mergeElem,
    this.notificationElem,
    this.faceElem,
    this.attachedInfoElem,
    this.isExternalExtensions,
    this.isReact,
    this.textElem,
    this.cardElem,
    this.advancedTextElem,
    this.typingElem,
    this.streamElem,
    this.markdownTextElem,
    this.dstUserIDs,
  });

  Message.fromJson(Map<String, dynamic> json) {
    clientMsgID =
        json['clientMsgID'] ?? json['serverMsgID'] ?? json['seq'].toString();
    serverMsgID = json['serverMsgID'];
    conversationID = json['conversationID'];
    createTime = json['createTime'];
    sendTime = json['sendTime'];
    sendID = json['sendID'];
    recvID = json['recvID'];
    msgFrom = json['msgFrom'];
    contentType = json['contentType'];
    senderPlatformID = json['senderPlatformID'];
    senderNickname = json['senderNickname'];
    senderFaceUrl = json['senderFaceUrl'];
    groupID = json['groupID'];
    localEx = json['localEx'];
    seq = json['seq'];
    isRead = _asBool(json['isRead']);
    status = json['status'];
    final rawOfflinePush = json['offlinePush'];
    if (rawOfflinePush is Map) {
      offlinePush =
          OfflinePushInfo.fromJson(Map<String, dynamic>.from(rawOfflinePush));
    } else if (rawOfflinePush is String && rawOfflinePush.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawOfflinePush);
        if (decoded is Map) {
          offlinePush =
              OfflinePushInfo.fromJson(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {
        offlinePush = null;
      }
    }
    attachedInfo = json['attachedInfo'];
    ex = json['ex'];
    exMap = json['exMap'] ?? {};
    sessionType = json['sessionType'];
    pictureElem = json['pictureElem'] != null
        ? PictureElem.fromJson(json['pictureElem'])
        : null;
    soundElem = json['soundElem'] != null
        ? SoundElem.fromJson(json['soundElem'])
        : null;
    videoElem = json['videoElem'] != null
        ? VideoElem.fromJson(json['videoElem'])
        : null;
    fileElem =
        json['fileElem'] != null ? FileElem.fromJson(json['fileElem']) : null;
    atTextElem = json['atTextElem'] != null
        ? AtTextElem.fromJson(json['atTextElem'])
        : null;
    locationElem = json['locationElem'] != null
        ? LocationElem.fromJson(json['locationElem'])
        : null;

    customElem = json['customElem'] != null
        ? CustomElem.fromJson(json['customElem'])
        : null;
    quoteElem = json['quoteElem'] != null
        ? QuoteElem.fromJson(json['quoteElem'])
        : null;
    mergeElem = json['mergeElem'] != null
        ? MergeElem.fromJson(json['mergeElem'])
        : null;
    notificationElem = json['notificationElem'] != null
        ? NotificationElem.fromJson(json['notificationElem'])
        : null;
    faceElem =
        json['faceElem'] != null ? FaceElem.fromJson(json['faceElem']) : null;
    attachedInfoElem = json['attachedInfoElem'] != null
        ? AttachedInfoElem.fromJson(json['attachedInfoElem'])
        : null;
    hasReadTime = json['hasReadTime'] ?? attachedInfoElem?.hasReadTime;
    isExternalExtensions = _asBool(json['isExternalExtensions']);
    isReact = _asBool(json['isReact']);
    textElem =
        json['textElem'] != null ? TextElem.fromJson(json['textElem']) : null;
    cardElem =
        json['cardElem'] != null ? CardElem.fromJson(json['cardElem']) : null;
    advancedTextElem = json['advancedTextElem'] != null
        ? AdvancedTextElem.fromJson(json['advancedTextElem'])
        : null;
    typingElem = json['typingElem'] != null
        ? TypingElem.fromJson(json['typingElem'])
        : null;
    streamElem = json['streamElem'] != null
        ? StreamElem.fromJson(json['streamElem'])
        : null;
    markdownTextElem = json['markdownTextElem'] != null
        ? MarkdownTextElem.fromJson(json['markdownTextElem'])
        : null;
    dstUserIDs = json['dstUserIDs']?.cast<String>();
    final rawContent = json['content'];
    if (rawContent is String && rawContent.isNotEmpty) {
      MessageContent.apply(this, rawContent);
    }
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

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['clientMsgID'] = clientMsgID;
    data['serverMsgID'] = serverMsgID;
    data['conversationID'] = conversationID;
    data['createTime'] = createTime;
    data['sendTime'] = sendTime;
    data['sendID'] = sendID;
    data['recvID'] = recvID;
    data['msgFrom'] = msgFrom;
    data['contentType'] = contentType;
    data['senderPlatformID'] = senderPlatformID;
    data['senderNickname'] = senderNickname;
    data['senderFaceUrl'] = senderFaceUrl;
    data['groupID'] = groupID;
    data['localEx'] = localEx;
    data['seq'] = seq;
    data['isRead'] = isRead;
    data['hasReadTime'] = hasReadTime;
    data['status'] = status;
    data['offlinePush'] = offlinePush?.toJson();
    data['attachedInfo'] = attachedInfo;
    data['ex'] = ex;
    data['exMap'] = exMap;
    data['sessionType'] = sessionType;
    data['pictureElem'] = pictureElem?.toJson();
    data['soundElem'] = soundElem?.toJson();
    data['videoElem'] = videoElem?.toJson();
    data['fileElem'] = fileElem?.toJson();
    data['atTextElem'] = atTextElem?.toJson();
    data['locationElem'] = locationElem?.toJson();
    data['customElem'] = customElem?.toJson();
    data['quoteElem'] = quoteElem?.toJson();
    data['mergeElem'] = mergeElem?.toJson();
    data['notificationElem'] = notificationElem?.toJson();
    data['faceElem'] = faceElem?.toJson();
    data['attachedInfoElem'] = attachedInfoElem?.toJson();
    data['isExternalExtensions'] = isExternalExtensions;
    data['isReact'] = isReact;
    data['textElem'] = textElem?.toJson();
    data['cardElem'] = cardElem?.toJson();
    data['advancedTextElem'] = advancedTextElem?.toJson();
    data['typingElem'] = typingElem?.toJson();
    data['streamElem'] = streamElem?.toJson();
    data['markdownTextElem'] = markdownTextElem?.toJson();
    data['dstUserIDs'] = dstUserIDs;
    data['content'] = MessageContent.encode(this);

    return data;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Message &&
          runtimeType == other.runtimeType &&
          clientMsgID == other.clientMsgID;

  @override
  int get hashCode => clientMsgID.hashCode;

  /// Merge server-side fields into the locally created message.
  ///
  /// SendMsgResp only echoes IDs/seq/status, so a naive field copy would wipe
  /// the local elements (text/picture/...) and the bubble would render empty.
  void update(Message message) {
    if (this != message) return;
    serverMsgID = message.serverMsgID ?? serverMsgID;
    conversationID = message.conversationID ?? conversationID;
    createTime = message.createTime ?? createTime;
    sendTime = message.sendTime ?? sendTime;
    sendID = message.sendID ?? sendID;
    recvID = message.recvID ?? recvID;
    msgFrom = message.msgFrom ?? msgFrom;
    contentType = message.contentType ?? contentType;
    senderPlatformID = message.senderPlatformID ?? senderPlatformID;
    senderNickname = message.senderNickname ?? senderNickname;
    senderFaceUrl = message.senderFaceUrl ?? senderFaceUrl;
    groupID = message.groupID ?? groupID;
    seq = message.seq ?? seq;
    isRead = message.isRead ?? isRead;
    hasReadTime = message.hasReadTime ?? hasReadTime;
    status = message.status ?? status;
    offlinePush = message.offlinePush ?? offlinePush;
    attachedInfo = message.attachedInfo ?? attachedInfo;
    ex = message.ex ?? ex;
    exMap = message.exMap ?? exMap;
    sessionType = message.sessionType ?? sessionType;
    pictureElem = message.pictureElem ?? pictureElem;
    soundElem = message.soundElem ?? soundElem;
    videoElem = message.videoElem ?? videoElem;
    fileElem = message.fileElem ?? fileElem;
    atTextElem = message.atTextElem ?? atTextElem;
    locationElem = message.locationElem ?? locationElem;
    customElem = message.customElem ?? customElem;
    quoteElem = message.quoteElem ?? quoteElem;
    mergeElem = message.mergeElem ?? mergeElem;
    notificationElem = message.notificationElem ?? notificationElem;
    faceElem = message.faceElem ?? faceElem;
    attachedInfoElem = message.attachedInfoElem ?? attachedInfoElem;
    textElem = message.textElem ?? textElem;
    cardElem = message.cardElem ?? cardElem;
    advancedTextElem = message.advancedTextElem ?? advancedTextElem;
    typingElem = message.typingElem ?? typingElem;
    streamElem = message.streamElem ?? streamElem;
    markdownTextElem = message.markdownTextElem ?? markdownTextElem;
    dstUserIDs = message.dstUserIDs ?? dstUserIDs;
  }

  /// Single chat message
  bool get isSingleChat => sessionType == ConversationType.single;

  /// Group chat message
  bool get isGroupChat =>
      sessionType == ConversationType.group ||
      sessionType == ConversationType.superGroup;
}
