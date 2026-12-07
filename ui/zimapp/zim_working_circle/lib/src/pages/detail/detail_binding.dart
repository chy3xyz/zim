import 'package:get/get.dart';
import 'package:zim_common/zim_common.dart';

import 'detail_logic.dart';

class WorkMomentsDetailBinding extends Bindings {
  @override
  void dependencies() {
    Get.lazyPut(() => WorkMomentsDetailLogic(), tag: GetTags.momentsDetail);
  }
}
