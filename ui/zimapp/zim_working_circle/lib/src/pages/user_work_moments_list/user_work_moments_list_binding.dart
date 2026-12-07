import 'package:get/get.dart';
import 'package:zim_common/zim_common.dart';

import 'user_work_moments_list_logic.dart';

class UserWorkMomentsListBinding extends Bindings {
  @override
  void dependencies() {
    Get.lazyPut(() => UserWorkMomentsListLogic(), tag: GetTags.userMoments);
  }
}
