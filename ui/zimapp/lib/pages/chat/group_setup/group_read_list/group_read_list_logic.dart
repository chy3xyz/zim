import 'dart:async';

import 'package:zim_sdk/zim_sdk.dart';
import 'package:get/get.dart';
import 'package:pull_to_refresh_new/pull_to_refresh.dart';

import '../../../../core/controller/im_controller.dart';

class GroupReadListLogic extends GetxController {
  final imLogic = Get.find<IMController>();
  late StreamSubscription recvGroupReadReceiptSubject;
  late String conversationID;
  late String clientMsgID;
  String groupID = '';
  List<String> hasReadIDList = [];
  int needReadCount = 0;
  final hasReadMemberList = <GroupMembersInfo>[].obs;
  final unreadMemberList = <GroupMembersInfo>[].obs;
  final hasReadRefreshController = RefreshController();
  final unreadRefreshController = RefreshController();
  final index = 0.obs;
  final count = 100000;

  @override
  void onInit() {
    conversationID = Get.arguments['conversationID'];
    clientMsgID = Get.arguments['clientMsgID'];
    queryHasReadMembersList();
    queryUnreadMemberList();
    recvGroupReadReceiptSubject = imLogic.recvGroupReadReceiptSubject
        .listen((GroupMessageReceipt receipt) {
      if (receipt.conversationID == conversationID) {
        final msg = receipt.groupMessageReadInfo
            .firstWhereOrNull((element) => element.clientMsgID == clientMsgID);
        if (msg != null) {
          hasReadMemberList.assignAll((msg.readMembers?.toList() ?? []));
          unreadMemberList.removeWhere((element) {
            return msg.readMembers
                    ?.firstWhereOrNull((e) => e.userID == element.userID) !=
                null;
          });
        }
      }
    });

    super.onInit();
  }

  @override
  void onClose() {
    super.onClose();
    recvGroupReadReceiptSubject.cancel();
  }

  void queryHasReadMembersList() async {
    final list = await OpenIM.iMManager.messageManager
        .getGroupMessageReaderList(conversationID, clientMsgID, count: count);
    hasReadMemberList.assignAll(list);

    if (list.length <= count) {
      hasReadRefreshController.loadNoData();
    } else {
      hasReadRefreshController.loadComplete();
    }
  }

  void queryUnreadMemberList() async {
    final list = await OpenIM.iMManager.messageManager
        .getGroupMessageReaderList(conversationID, clientMsgID,
            filter: 1, count: count);

    unreadMemberList.assignAll(list);
    if (list.length <= count) {
      unreadRefreshController.loadNoData();
    } else {
      unreadRefreshController.loadComplete();
    }
  }

  void switchTab(i) {
    index.value = i;
  }

  int get unreadCount => unreadMemberList.length;

  int get hasReadCount => hasReadMemberList.length;
}
