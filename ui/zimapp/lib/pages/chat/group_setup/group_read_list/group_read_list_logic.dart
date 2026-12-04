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

  /// Server-reported counters (the page size only bounds [hasReadMemberList]).
  int? hasReadTotal;
  int? unreadTotal;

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
    groupID = conversationID.startsWith('sg_')
        ? conversationID.substring(3)
        : conversationID;
    queryHasReadMembersList();
    queryUnreadMemberList();
    recvGroupReadReceiptSubject = imLogic.recvGroupReadReceiptSubject
        .listen((GroupMessageReceipt receipt) {
      if (receipt.conversationID == conversationID) {
        final msg = receipt.groupMessageReadInfo
            .firstWhereOrNull((element) => element.clientMsgID == clientMsgID);
        if (msg != null) {
          hasReadTotal = msg.hasReadCount;
          unreadTotal = msg.unreadCount;
          final readMembers = msg.readMembers;
          if (readMembers != null && readMembers.isNotEmpty) {
            hasReadMemberList.assignAll(readMembers);
            unreadMemberList.removeWhere((element) {
              return readMembers
                      .firstWhereOrNull((e) => e.userID == element.userID) !=
                  null;
            });
          } else {
            // The 2155 push stays small (no reader breakdown), so refresh the
            // detail lists from the backend on receipt.
            queryHasReadMembersList();
            queryUnreadMemberList();
          }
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
    final members = <GroupMembersInfo>[];
    var page = 1;
    var total = 0;
    // The backend caps a page at 200 rows; walk pages so large groups still
    // render the complete read list (bounded to avoid unbounded requests).
    while (page <= 10) {
      final GroupMessageReadMembers result = await OpenIM.iMManager
          .messageManager
          .getGroupMessageReadMembers(groupID, clientMsgID,
              page: page, size: 200);
      total = result.total;
      hasReadTotal = result.hasReadCount;
      unreadTotal = result.unreadCount;
      members.addAll([
        for (final m in result.readMembers)
          GroupMembersInfo(
            groupID: groupID,
            userID: m.userID,
            nickname: m.nickname,
            faceURL: m.faceURL,
          ),
      ]);
      if (result.readMembers.isEmpty || members.length >= total) break;
      page += 1;
    }
    hasReadMemberList.assignAll(members);

    if (members.length >= total) {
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

  int get unreadCount => unreadTotal ?? unreadMemberList.length;

  int get hasReadCount => hasReadTotal ?? hasReadMemberList.length;
}
