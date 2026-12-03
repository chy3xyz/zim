part of 'message.dart';

class KeyValue {
  String? typeKey;
  String? value;
  int? latestUpdateTime;

  KeyValue({this.typeKey, this.value, this.latestUpdateTime});

  KeyValue.fromJson(Map<String, dynamic> json) {
    typeKey = json['typeKey'];
    value = json['value'];
    latestUpdateTime = json['latestUpdateTime'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['typeKey'] = typeKey;
    data['value'] = value;
    data['latestUpdateTime'] = latestUpdateTime;
    return data;
  }
}

class UserExInfo {
  String? userID;
  String? ex;

  UserExInfo({this.userID, this.ex});

  UserExInfo.fromJson(Map<String, dynamic> json) {
    userID = json['userID'];
    ex = json['ex'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['userID'] = userID;
    data['ex'] = ex;
    return data;
  }
}

class SingleTypeKeyInfoSum {
  String? typeKey;
  int? counter;
  List<UserExInfo>? infoList;
  bool? isContainSelf;

  SingleTypeKeyInfoSum({
    this.typeKey,
    this.counter,
    this.infoList,
    this.isContainSelf,
  });

  SingleTypeKeyInfoSum.fromJson(Map<String, dynamic> json) {
    typeKey = json['typeKey'];
    counter = json['counter'];
    infoList = json['infoList'] == null
        ? null
        : (json['infoList'] as List)
            .map((e) => UserExInfo.fromJson(e))
            .toList();
    isContainSelf = json['isContainSelf'];
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['typeKey'] = typeKey;
    data['counter'] = counter;
    data['infoList'] = infoList?.map((e) => e.toJson()).toList();
    data['isContainSelf'] = isContainSelf;
    return data;
  }
}

class MessageKv {
  String? clientMsgID;
  List<SingleTypeKeyInfoSum>? changedKvList;

  MessageKv({this.clientMsgID, this.changedKvList});

  MessageKv.fromJson(Map<String, dynamic> json) {
    clientMsgID = json['clientMsgID'];
    changedKvList = json['changedKvList'] == null
        ? null
        : (json['changedKvList'] as List)
            .map((e) => SingleTypeKeyInfoSum.fromJson(e))
            .toList();
  }

  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{};
    data['clientMsgID'] = clientMsgID;
    data['changedKvList'] = changedKvList?.map((e) => e.toJson()).toList();
    return data;
  }
}

class TypeKeySetResult {
  int? errCode;
  String? errMsg;
  String? typeKey;
  int? latestUpdateTime;
  String? value;

  TypeKeySetResult(
      {this.errCode,
      this.errMsg,
      this.typeKey,
      this.latestUpdateTime,
      this.value});

  TypeKeySetResult.fromJson(Map<String, dynamic> json) {
    errCode = json['errCode'];
    errMsg = json['errMsg'];
    typeKey = json['typeKey'];
    latestUpdateTime = json['latestUpdateTime'];
    value = json['value'];
  }

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    data['errCode'] = errCode;
    data['errMsg'] = errMsg;
    data['typeKey'] = typeKey;
    data['latestUpdateTime'] = latestUpdateTime;
    data['value'] = value;
    return data;
  }
}

class MessageTypeKeyMapping {
  int? errCode;
  String? errMsg;
  Map<String, KeyValue>? reactionExtensionList;
  String? clientMsgID;

  MessageTypeKeyMapping(
      {this.errCode,
      this.errMsg,
      this.reactionExtensionList,
      this.clientMsgID});

  MessageTypeKeyMapping.fromJson(Map<String, dynamic> json) {
    errCode = json['errCode'];
    errMsg = json['errMsg'];
    reactionExtensionList = json['reactionExtensionList'] != null
        ? (json['reactionExtensionList'] as Map)
            .map((key, value) => MapEntry(key, KeyValue.fromJson(value)))
        : null;
    clientMsgID = json['clientMsgID'];
  }

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    data['errCode'] = errCode;
    data['errMsg'] = errMsg;
    if (reactionExtensionList != null) {
      data['reactionExtensionList'] = reactionExtensionList!
          .map((key, value) => MapEntry(key, value.toJson()));
    }
    data['clientMsgID'] = clientMsgID;
    return data;
  }
}

class FetchSurroundingMessagesReq {
  final Message startMessage;
  final int before;
  final int after;
  final FetchSurroundingHistoryViewType viewType;

  FetchSurroundingMessagesReq({
    required this.startMessage,
    required this.before,
    required this.after,
    this.viewType = FetchSurroundingHistoryViewType.search,
  });

  Map<String, dynamic> toJson() {
    return {
      'startMessage': startMessage.toJson(),
      'before': before,
      'after': after,
      'viewType': viewType.index,
    };
  }

  FetchSurroundingMessagesReq.fromJson(Map<String, dynamic> json)
      : startMessage = Message.fromJson(json['startMessage']),
        before = json['before'],
        after = json['after'],
        viewType = FetchSurroundingHistoryViewType.values[json['viewType']];
}

class StreamElem {
  String? type;
  String? content;
  List<String>? packets;
  bool? end;

  StreamElem({this.type, this.content, this.packets, this.end});

  StreamElem.fromJson(Map<String, dynamic> json) {
    type = json['type'];
    content = json['content'];
    packets = json['packets'].cast<String>();
    end = json['end'];
  }

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    data['type'] = type;
    data['content'] = content;
    data['packets'] = packets;
    data['end'] = end;
    return data;
  }
}

class MarkdownTextElem {
  final String content;

  MarkdownTextElem(this.content);

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    data['content'] = content;
    return data;
  }

  static MarkdownTextElem fromJson(Map<String, dynamic> json) {
    return MarkdownTextElem(json['content']);
  }
}

class ConversationPinnedMsg {
  final String userID;
  final int pinnedTime;
  final Message msg;

  ConversationPinnedMsg(this.userID, this.pinnedTime, this.msg);

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    data['userID'] = userID;
    data['pinnedTime'] = pinnedTime;
    data['msg'] = msg.toJson();
    return data;
  }

  static ConversationPinnedMsg fromJson(Map<String, dynamic> json) {
    return ConversationPinnedMsg(
        json['userID'], json['pinnedTime'], Message.fromJson(json['msg']));
  }
}

class ChangedPinnedMsg {
  final String conversationID;
  final List<ConversationPinnedMsg> msgs;

  ChangedPinnedMsg(this.conversationID, this.msgs);

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    data['conversationID'] = conversationID;
    data['msgs'] = msgs.map((e) => e.toJson()).toList();
    return data;
  }

  static ChangedPinnedMsg fromJson(Map<String, dynamic> json) {
    return ChangedPinnedMsg(
        json['conversationID'],
        (json['msgs'] as List)
            .map((e) => ConversationPinnedMsg.fromJson(e))
            .toList());
  }
}

class DeleteUserAllMsgsListenerMsg {
  final String userID;
  final String conversationID;

  DeleteUserAllMsgsListenerMsg(this.userID, this.conversationID);

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    data['userID'] = userID;
    data['conversationID'] = conversationID;
    return data;
  }

  static DeleteUserAllMsgsListenerMsg fromJson(Map<String, dynamic> json) {
    return DeleteUserAllMsgsListenerMsg(json['userID'], json['conversationID']);
  }
}
