import 'package:zim_sdk/zim_sdk.dart';
import 'package:get/get.dart';
import 'package:zim_common/zim_common.dart';

class VisibleUsersListLogic extends GetxController {
  late WorkMoments workMoments;
  final listUserInfo = <UserInfo>[].obs;

  @override
  void onInit() {
    workMoments = Get.arguments['workMoments'];
    super.onInit();
  }

  @override
  void onReady() {
    _queryUserInfo();
    super.onReady();
  }

  String get title => workMoments.permission == 2
      ? StrRes.whoCanWatch
      : StrRes.partiallyInvisible;

  void _queryUserInfo() async {
    final list = await LoadingView.singleton.wrap(
      asyncFunction: () => Zim.iMManager.userManager.getUsersInfo(
        userIDList: workMoments.permissionUsers!.map((e) => e.userID!).toList(),
      ),
    );
    listUserInfo.addAll(list.map((e) => e.simpleUserInfo));
  }

  void viewUserInfo() {}
}
