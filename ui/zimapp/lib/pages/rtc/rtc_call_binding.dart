import 'package:get/get.dart';

import 'rtc_call_args.dart';
import 'rtc_call_logic.dart';

class RtcCallBinding extends Bindings {
  @override
  void dependencies() {
    Get.lazyPut(
      () => RtcCallLogic(args: RtcCallArgs.fromArguments(Get.arguments)),
    );
  }
}
