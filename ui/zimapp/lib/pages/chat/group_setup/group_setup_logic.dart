import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:zim_sdk/zim_sdk.dart';
import 'package:get/get.dart';
import 'package:openim/pages/chat/group_setup/edit_name/edit_name_logic.dart';
import 'package:openim_common/openim_common.dart';
import 'package:sprintf/sprintf.dart';
import 'package:synchronized/synchronized.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

import '../../../core/controller/app_controller.dart';
import '../../../core/controller/im_controller.dart';
import '../../../routes/app_navigator.dart';
import '../../contacts/select_contacts/select_contacts_logic.dart';
import '../../conversation/conversation_logic.dart';
import '../chat_logic.dart';
import '../chat_setup/search_chat_history/multimedia/multimedia_logic.dart';
import 'group_member_list/group_member_list_logic.dart';

class GroupSetupLogic extends GetxController {
  final imLogic = Get.find<IMController>();

  // final chatLogic = Get.find<ChatLogic>();
  final chatLogic = Get.find<ChatLogic>(tag: GetTags.chat);
  final appLogic = Get.find<AppController>();
  final conversationLogic = Get.find<ConversationLogic>();
  final memberList = <GroupMembersInfo>[].obs;
  late Rx<ConversationInfo> conversationInfo;
  late Rx<GroupInfo> groupInfo;
  late Rx<GroupMembersInfo> myGroupMembersInfo;
  late StreamSubscription _guSub;
  late StreamSubscription _mASub;
  late StreamSubscription _mISub;
  late StreamSubscription _mDSub;
  late StreamSubscription _ccSub;
  late StreamSubscription _jasSub;
  late StreamSubscription _jdsSub;
  final lock = Lock();
  final isJoinedGroup = false.obs;
  final avatar = Rx<File?>(null);

  @override
  void onInit() async {
    if (Get.arguments['conversationInfo'] != null) {
      conversationInfo = Rx(Get.arguments['conversationInfo']);
    } else {
      final temp = await OpenIM.iMManager.conversationManager
          .getOneConversation(
              sourceID: chatLogic.conversationInfo.isGroupChat
                  ? chatLogic.conversationInfo.groupID!
                  : chatLogic.conversationInfo.userID!,
              sessionType: chatLogic.conversationInfo.conversationType!);
      conversationInfo = Rx(temp);
    }
    groupInfo = Rx(_defaultGroupInfo);
    myGroupMembersInfo = Rx(_defaultMemberInfo);

    _ccSub = imLogic.conversationChangedSubject.listen((newList) {
      final newValue = newList.firstWhereOrNull((element) =>
          element.conversationID == conversationInfo.value.conversationID);
      if (newValue != null) {
        conversationInfo.update((val) {
          val?.isPinned = newValue.isPinned;
          // 免打扰 0：正常；1：不接受消息；2：接受在线消息不接受离线消息；
          val?.recvMsgOpt = newValue.recvMsgOpt;
          val?.isMsgDestruct = newValue.isMsgDestruct;
          val?.msgDestructTime = newValue.msgDestructTime;
        });
      }
    });

    _guSub = imLogic.groupInfoUpdatedSubject.listen((value) {
      if (value.groupID == groupInfo.value.groupID) {
        _updateGroupInfo(value);
      }
    });

    _jasSub = imLogic.joinedGroupAddedSubject.listen((value) {
      if (value.groupID == groupInfo.value.groupID) {
        isJoinedGroup.value = true;
        _queryAllInfo();
      }
    });

    _jdsSub = imLogic.joinedGroupDeletedSubject.listen((value) {
      if (value.groupID == groupInfo.value.groupID) {
        isJoinedGroup.value = false;
      }
    });

    _mISub = imLogic.memberInfoChangedSubject.listen((e) {
      if (e.groupID == groupInfo.value.groupID &&
          e.userID == myGroupMembersInfo.value.userID) {
        myGroupMembersInfo.update((val) {
          val?.nickname = e.nickname;
          val?.roleLevel = e.roleLevel;
        });
      }

      if (e.groupID == groupInfo.value.groupID) {
        final index =
            memberList.indexWhere((element) => element.userID == e.userID);
        if (index != -1) {
          memberList[index] = e;
        }
      }

      if (e.groupID == groupInfo.value.groupID &&
          e.userID == groupInfo.value.ownerUserID) {
        var index = memberList.indexWhere(
            (element) => element.userID == groupInfo.value.ownerUserID);
        if (index == -1) {
          memberList.insert(0, e);
        } else if (index != 0) {
          memberList.insert(0, memberList.removeAt(index));
        }
      }
      memberList.sort((a, b) {
        if (b.roleLevel != a.roleLevel) {
          return b.roleLevel!.compareTo(a.roleLevel!);
        } else {
          return b.joinTime!.compareTo(a.joinTime!);
        }
      });
    });
    _mASub = imLogic.memberAddedSubject.listen((e) async {
      if (e.groupID == groupInfo.value.groupID) {
        if (e.userID == OpenIM.iMManager.userID) {
          isJoinedGroup.value = true;
          _queryAllInfo();
        } else {
          memberList.add(e);
        }
      }
    });
    _mDSub = imLogic.memberDeletedSubject.listen((e) {
      if (e.groupID == groupInfo.value.groupID) {
        if (e.userID == OpenIM.iMManager.userID) {
          isJoinedGroup.value = false;
        } else {
          memberList.removeWhere((element) => element.userID == e.userID);
          // memberList.refresh();
        }
      }
    });
    super.onInit();
  }

  @override
  void onReady() {
    // getGroupInfo();
    // getGroupMembers();
    // getMyGroupMemberInfo();
    _checkIsJoinedGroup();
    super.onReady();
  }

  @override
  void onClose() {
    _guSub.cancel();
    _mASub.cancel();
    _mDSub.cancel();
    _ccSub.cancel();
    _mISub.cancel();
    _jdsSub.cancel();
    _jasSub.cancel();
    super.onClose();
  }

  GroupInfo get _defaultGroupInfo => GroupInfo(
        groupID: conversationInfo.value.groupID!,
        groupName: conversationInfo.value.showName,
        faceURL: conversationInfo.value.faceURL,
        memberCount: 0,
      );

  GroupMembersInfo get _defaultMemberInfo => GroupMembersInfo(
        userID: OpenIM.iMManager.userID,
        nickname: OpenIM.iMManager.userInfo.nickname,
      );

  bool get isOwnerOrAdmin => isOwner || isAdmin;

  bool get isAdmin =>
      myGroupMembersInfo.value.roleLevel == GroupRoleLevel.admin;

  bool get isOwner => groupInfo.value.ownerUserID == OpenIM.iMManager.userID;

  bool get isPinned => conversationInfo.value.isPinned == true;

  bool get isNotDisturb => conversationInfo.value.recvMsgOpt != 0;

  String get conversationID => conversationInfo.value.conversationID;

  bool get isMsgDestruct => conversationInfo.value.isMsgDestruct == true;

  int get destructDuration =>
      conversationInfo.value.msgDestructTime ?? 7 * 24 * 60 * 60;

  bool get canLookMembersInfo =>
      groupInfo.value.lookMemberInfo != 1 ||
      myGroupMembersInfo.value.roleLevel != GroupRoleLevel.member;

  void _checkIsJoinedGroup() async {
    isJoinedGroup.value = await OpenIM.iMManager.groupManager.isJoinedGroup(
      groupID: groupInfo.value.groupID,
    );
    _queryAllInfo();
  }

  void _queryAllInfo() {
    if (isJoinedGroup.value) {
      getGroupInfo();
      getGroupMembers();
      getMyGroupMemberInfo();
    }
  }

  Future<void> getGroupMembers() async {
    var list = await OpenIM.iMManager.groupManager.getGroupMemberList(
      groupID: groupInfo.value.groupID,
      count: 10,
    );
    memberList.assignAll(list);
  }

  Future<void> getGroupInfo() async {
    var list = await OpenIM.iMManager.groupManager.getGroupsInfo(
      groupIDList: [groupInfo.value.groupID],
    );
    var value = list.firstOrNull;
    if (null != value) {
      _updateGroupInfo(value);
    }
  }

  Future<void> getMyGroupMemberInfo() async {
    final list = await OpenIM.iMManager.groupManager.getGroupMembersInfo(
      groupID: groupInfo.value.groupID,
      userIDList: [OpenIM.iMManager.userID],
    );
    final info = list.firstOrNull;
    if (null != info) {
      myGroupMembersInfo.update((val) {
        val?.nickname = info.nickname;
        val?.roleLevel = info.roleLevel;
      });
    }
  }

  void _updateGroupInfo(GroupInfo value) {
    groupInfo.update((val) {
      val?.groupName = value.groupName;
      val?.faceURL = value.faceURL;
      val?.notification = value.notification;
      val?.introduction = value.introduction;
      val?.memberCount = value.memberCount;
      val?.ownerUserID = value.ownerUserID;
      val?.status = value.status;
      val?.needVerification = value.needVerification;
      val?.groupType = value.groupType;
      val?.lookMemberInfo = value.lookMemberInfo;
      val?.applyMemberFriend = value.applyMemberFriend;
      val?.notificationUserID = value.notificationUserID;
      val?.notificationUpdateTime = value.notificationUpdateTime;
      val?.ex = value.ex;
    });
  }

  void modifyGroupAvatar() async {
    final List<AssetEntity>? assets = await AssetPicker.pickAssets(
      Get.context!,
      pickerConfig:
          const AssetPickerConfig(maxAssets: 1, requestType: RequestType.image),
    );
    if (assets != null) {
      final file = await assets.first.file;
      final result = await IMViews.uCropPic(file!.path);

      final path = result['path'];
      final url = result['url'];

      if (url != null) {
        avatar.value = File(path);
        await _modifyGroupInfo(faceUrl: url);
        groupInfo.update((val) {
          val?.faceURL = url;
        });
      }
    }
  }

  void modifyGroupName(String? faceUrl) => AppNavigator.startEditGroupName(
        type: EditNameType.groupNickname,
        faceUrl: faceUrl,
      );

  Future _modifyGroupInfo({
    String? groupName,
    String? notification,
    String? introduction,
    String? faceUrl,
  }) =>
      OpenIM.iMManager.groupManager.setGroupInfo(GroupInfo(
        groupID: groupInfo.value.groupID,
        groupName: groupName,
        notification: notification,
        introduction: introduction,
        faceURL: faceUrl,
      ));

  void modifyMyGroupNickname() => AppNavigator.startEditGroupName(
        type: EditNameType.myGroupMemberNickname,
      );

  void viewGroupQrcode() => AppNavigator.startGroupQrcode();

  void viewGroupMembers() => AppNavigator.startGroupMemberList(
        groupInfo: groupInfo.value,
      );

  void editGroupAnnouncement() => AppNavigator.startEditGroupAnnouncement(
        groupID: groupInfo.value.groupID,
      );

  void groupManage() => AppNavigator.startGroupManage(
        groupInfo: groupInfo.value,
      );

  /// Starts a group meeting and invites the current member list.
  void startGroupMeeting() {
    final groupID =
        groupInfo.value.groupID.isNotEmpty ? groupInfo.value.groupID : null;
    if (groupID == null || groupID.isEmpty) return;
    final invitees = memberList
        .map((e) => e.userID)
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toList(growable: false);
    AppNavigator.startGroupRtcMeeting(
      groupID: groupID,
      title: (groupInfo.value.groupName?.isNotEmpty == true)
          ? '${groupInfo.value.groupName} 会议'
          : '群会议',
      inviteeIDs: invitees.isEmpty ? null : invitees,
    );
  }

  void searchChatHistory() => AppNavigator.startSearchChatHistory(
        conversationInfo: conversationInfo.value,
      );

  void searchChatHistoryPicture() =>
      AppNavigator.startSearchChatHistoryMultimedia(
        conversationInfo: conversationInfo.value,
      );

  void searchChatHistoryVideo() =>
      AppNavigator.startSearchChatHistoryMultimedia(
        conversationInfo: conversationInfo.value,
        multimediaType: MultimediaType.video,
      );

  void searchChatHistoryFile() => AppNavigator.startSearchChatHistoryFile(
        conversationInfo: conversationInfo.value,
      );

  void _removeConversation() async {
    // 删除群会话
    await OpenIM.iMManager.conversationManager
        .deleteConversationAndDeleteAllMsg(
      conversationID: conversationInfo.value.conversationID,
    );

    conversationLogic.removeConversation(conversationInfo.value.conversationID);
  }

  void quitGroup() async {
    if (isJoinedGroup.value) {
      if (isOwner) {
        var confirm = await Get.dialog(CustomDialog(
          title: StrRes.dismissGroupHint,
        ));
        if (confirm == true) {
          // transferGroup();
          await OpenIM.iMManager.groupManager.dismissGroup(
            groupID: groupInfo.value.groupID,
          );
          // 删除群会话
          // _removeConversation();
        } else {
          return;
        }
      } else {
        var confirm = await Get.dialog(CustomDialog(
          title: StrRes.quitGroupHint,
        ));
        if (confirm == true) {
          // 退群
          await OpenIM.iMManager.groupManager.quitGroup(
            groupID: groupInfo.value.groupID,
          );
          // 删除群会话
          // _removeConversation();
        } else {
          return;
        }
      }
    } else {
      // 删除群会话
      _removeConversation();
    }

    AppNavigator.startBackMain();
  }

  void copyGroupID() {
    IMUtils.copy(text: groupInfo.value.groupID);
  }

  int length() {
    int buttons = isOwnerOrAdmin ? 2 : 1;
    return (memberList.length + buttons) > 10
        ? 10
        : (memberList.length + buttons);
  }

  Widget itemBuilder({
    required int index,
    required Widget Function(GroupMembersInfo info) builder,
    required Widget Function() addButton,
    required Widget Function() delButton,
  }) {
    var length = isOwnerOrAdmin ? 8 : 9;
    if (memberList.length > length) {
      if (index < length) {
        var info = memberList.elementAt(index);
        return builder(info);
      } else if (index == length) {
        return addButton();
      } else {
        return delButton();
      }
    } else {
      if (index < memberList.length) {
        var info = memberList.elementAt(index);
        return builder(info);
      } else if (index == memberList.length) {
        return addButton();
      } else {
        return delButton();
      }
    }
  }

  void toggleTopChat() async {
    await LoadingView.singleton.wrap(
      asyncFunction: () => OpenIM.iMManager.conversationManager.pinConversation(
        conversationID: conversationID,
        isPinned: !isPinned,
      ),
    );
  }

  void toggleNotDisturb() {
    LoadingView.singleton.wrap(
        asyncFunction: () =>
            OpenIM.iMManager.conversationManager.setConversationRecvMessageOpt(
              conversationID: conversationID,
              status: !isNotDisturb ? 2 : 0,
            ));
  }

  void clearChatHistory() async {
    var confirm = await Get.dialog(CustomDialog(
      title: StrRes.confirmClearChatHistory,
      rightText: StrRes.clearAll,
    ));
    if (confirm == true) {
      await OpenIM.iMManager.conversationManager
          .clearConversationAndDeleteAllMsg(
        conversationID: conversationID,
      );
      chatLogic.clearAllMessage();
      IMViews.showToast(StrRes.clearSuccessfully);
    }
  }

  Future<void> addMember() async {
    final result = await AppNavigator.startSelectContacts(
      action: SelAction.addMember,
      groupID: groupInfo.value.groupID,
    );

    final list = IMUtils.convertSelectContactsResultToUserID(result);
    if (list is List<String>) {
      try {
        await LoadingView.singleton.wrap(
          asyncFunction: () => OpenIM.iMManager.groupManager.inviteUserToGroup(
            groupID: groupInfo.value.groupID,
            userIDList: list,
            reason: 'Come on baby',
          ),
        );
      } catch (e) {
        Logger.print('Failed to invite members: $e');
      }
      getGroupMembers();
    }
  }

  Future<void> removeMember() async {
    final list = await AppNavigator.startGroupMemberList(
      groupInfo: groupInfo.value,
      opType: GroupMemberOpType.del,
    );
    if (list is List<GroupMembersInfo>) {
      await showRemoveMembersDialog(
          context: Get.context!,
          members: list,
          kickMemberAndDeleteMessages: _kickMemberAndDeleteMessages,
          kickMembers: _kickMembers);
      getGroupMembers();
    }
  }

  Future<void> showRemoveMembersDialog({
    required BuildContext context,
    required List<GroupMembersInfo> members,
    required Future Function(List<String> membersID)
        kickMemberAndDeleteMessages,
    required Future Function(List<String> membersID) kickMembers,
  }) async {
    bool deleteForOther = false;

    final isMultiple = members.length > 1;
    final dynamic result = await Get.dialog<dynamic>(
      CustomDialog(
        title: isMultiple ? StrRes.removeMembersHint : StrRes.removeMemberHint,
        alignment: Alignment.centerLeft,
        showCheckbox: true,
        checkboxText: isMultiple
            ? StrRes.deleteMembersMessageHint
            : StrRes.deleteMemberMessageHint,
        initialCheckboxValue: deleteForOther,
      ),
    );

    final membersID = members
        .map((message) => message.userID)
        .where((id) => id != null)
        .cast<String>()
        .toList();

    if (membersID.isEmpty) {
      IMViews.showToast('No valid members to delete messages');

      return;
    }

    if (result != null) {
      var deleteForOther = false;

      if (result is Map && result['confirmed'] == true) {
        deleteForOther = result['isChecked'] ?? false;
      }
      if (deleteForOther) {
        await kickMemberAndDeleteMessages(
          membersID,
        );
      } else {
        await kickMembers(membersID);
      }
    }
  }

  Future _kickMemberAndDeleteMessages(List<String> membersID) async {
    try {
      await LoadingView.singleton.wrap(
        asyncFunction: () async {
          await LoadingView.singleton.wrap(
            asyncFunction: () => OpenIM.iMManager.groupManager.kickGroupMember(
              groupID: groupInfo.value.groupID,
              userIDList: membersID,
              reason: '',
            ),
          );

          await Future.wait(membersID.map((memberID) {
            return OpenIM.iMManager.messageManager.deleteUserAllMessagesInConv(
              conversationID: conversationID,
              userID: memberID,
            );
          }));
        },
      );
    } catch (e) {
      Logger.print('Failed to delete messages: $e');
      IMViews.showToast('Failed to delete messages: $e');
    }
  }

  Future _kickMembers(List<String> membersID) async {
    try {
      await LoadingView.singleton.wrap(
        asyncFunction: () => OpenIM.iMManager.groupManager.kickGroupMember(
          groupID: groupInfo.value.groupID,
          userIDList: membersID,
          reason: '',
        ),
      );
    } catch (e) {
      Logger.print('Failed to kick members: $e');
      IMViews.showToast('Failed to kick members: $e');
    }
  }

  void viewMemberInfo(GroupMembersInfo membersInfo) {
    if (!canLookMembersInfo) {
      return;
    }
    AppNavigator.startUserProfilePane(
      userID: membersInfo.userID!,
      nickname: membersInfo.nickname,
      faceURL: membersInfo.faceURL,
      groupID: membersInfo.groupID,
    );
  }

  String get getDestructDurationStr {
    int day = 1 * 24 * 60 * 60;
    int week = 7 * day;
    int month = 1 * 30 * day;
    if (destructDuration % month == 0) {
      return sprintf(StrRes.nMonth, [destructDuration ~/ month]);
    } else if (destructDuration % week == 0) {
      return sprintf(StrRes.nWeek, [destructDuration ~/ week]);
    } else {
      return sprintf(StrRes.nDay, [destructDuration ~/ day]);
    }
  }

  void toggleDestructMessage() {
    LoadingView.singleton.wrap(asyncFunction: () async {
      await OpenIM.iMManager.conversationManager.setConversationIsMsgDestruct(
        conversationID: conversationID,
        isMsgDestruct: !isMsgDestruct,
      );
    });
  }

  void setDestructMessageDuration() async {
    IMViews.showSinglePicker(
      title: StrRes.periodicallyDeleteMessage,
      description: StrRes.periodicallyDeleteMessageDescription,
      pickerData: [
        [1, 2, 3, 4, 5, 6],
        [
          sprintf(StrRes.nDay, ['']).trim(),
          sprintf(StrRes.nWeek, ['']).trim(),
          sprintf(StrRes.nMonth, ['']).trim(),
        ]
      ],
      isArray: true,
      // selected: [2, 2],
      onConfirm: (indexList, valueList) {
        int day = 1 * 24 * 60 * 60;
        int week = 7 * day;
        int month = 1 * 30 * day;
        int valueIndex = indexList.firstOrNull ?? 0;
        int unitIndex = indexList.lastOrNull ?? 0;
        if (unitIndex == 0) {
          setConversationMsgDestructTime((valueIndex + 1) * day);
        } else if (unitIndex == 1) {
          setConversationMsgDestructTime((valueIndex + 1) * week);
        } else if (unitIndex == 2) {
          setConversationMsgDestructTime((valueIndex + 1) * month);
        }
      },
    );
  }

  void setConversationMsgDestructTime(int duration) {
    LoadingView.singleton.wrap(
        asyncFunction: () => OpenIM.iMManager.conversationManager
            .setConversationMsgDestructTime(
                conversationID: conversationID, duration: duration));
  }
}
