import 'package:flutter/material.dart';
import 'package:zim_sdk/zim_sdk.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';
import 'package:pull_to_refresh_new/pull_to_refresh.dart';

import 'friend_requests_logic.dart';

class FriendRequestsPage extends StatelessWidget {
  final logic = Get.find<FriendRequestsLogic>();

  FriendRequestsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: TitleBar.back(title: StrRes.newFriend),
      backgroundColor: Styles.c_F8F9FA,
      body: SmartRefresher(
        controller: logic.refreshController,
        onRefresh: logic.onRefresh,
        onLoading: logic.onLoadMore,
        enablePullDown: true,
        enablePullUp: true,
        child: Obx(
          () => ListView.builder(
            padding: EdgeInsets.only(top: 10.h),
            itemCount: logic.applicationList.length,
            itemBuilder: (_, index) => Slidable(
              endActionPane: ActionPane(
                motion: const ScrollMotion(),
                extentRatio: .3,
                children: [
                  CustomSlidableAction(
                    onPressed: (_) => logic
                        .deleteFriendApplication(logic.applicationList[index]),
                    backgroundColor: Styles.c_FF381F,
                    child: StrRes.delete.toText..style = Styles.ts_FFFFFF_16sp,
                  ),
                ],
              ),
              child: _buildItemView(logic.applicationList[index]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildItemView(FriendApplicationInfo info) {
    final isISendRequest = info.fromUserID == OpenIM.iMManager.userID;
    String? name = isISendRequest ? info.toNickname : info.fromNickname;
    String? faceURL = isISendRequest ? info.toFaceURL : info.fromFaceURL;
    String? reason = info.reqMsg;

    return Container(
      height: 68.h,
      padding: EdgeInsets.symmetric(horizontal: 16.w),
      decoration: BoxDecoration(
        color: Styles.c_FFFFFF,
        border: BorderDirectional(
          bottom: BorderSide(
            color: Styles.c_F8F9FA,
            width: 1,
          ),
        ),
      ),
      child: Row(
        children: [
          AvatarView(
            url: faceURL,
            text: name,
            onTap: () {
              if (info.isAgreed) {
                logic
                    .toChat(isISendRequest ? info.toUserID! : info.fromUserID!);
              }
            },
          ),
          10.horizontalSpace,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                (name ?? '').toText
                  ..style = Styles.ts_0C1C33_17sp
                  ..maxLines = 1
                  ..overflow = TextOverflow.ellipsis,
                4.verticalSpace,
                if (IMUtils.isNotNullEmptyStr(reason))
                  (reason ?? '').toText
                    ..style = Styles.ts_8E9AB0_14sp
                    ..maxLines = 1
                    ..overflow = TextOverflow.ellipsis,
              ],
            ),
          ),
          if (/*info.isWaitingHandle && */ isISendRequest)
            ImageRes.sendRequests.toImage
              ..width = 20.w
              ..height = 20.h,
          if (info.isWaitingHandle && !isISendRequest)
            Button(
              text: StrRes.lookOver,
              textStyle: Styles.ts_FFFFFF_14sp,
              onTap: () => logic.acceptFriendApplication(info),
              height: 28.h,
              padding: EdgeInsets.symmetric(horizontal: 13.w),
            ),
          if (info.isWaitingHandle && isISendRequest)
            StrRes.waitingForVerification.toText..style = Styles.ts_8E9AB0_14sp,
          if (info.isRejected)
            StrRes.rejected.toText..style = Styles.ts_8E9AB0_14sp,
          if (info.isAgreed)
            StrRes.approved.toText..style = Styles.ts_8E9AB0_14sp,
        ],
      ),
    );
  }
}
