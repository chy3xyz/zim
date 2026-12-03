import 'dart:async';

import 'package:flutter_easyloading/flutter_easyloading.dart';
import 'package:get/get.dart';
import 'package:openim/core/im_callback.dart';
import 'package:openim/pages/home/home_logic.dart';
import 'package:openim_common/openim_common.dart';
import 'package:openim_working_circle/openim_working_circle.dart';

import '../../utils/auth/services/oauth_service_factory.dart';
import '../../core/controller/im_controller.dart';
import '../../routes/app_navigator.dart';

class MineLogic extends GetxController {
  final imLogic = Get.find<IMController>();
  final pushController = Get.find<PushController>();
  final homeLogic = Get.find<HomeLogic>();

  late StreamSubscription kickedOfflineSub;

  void workMoments() {
    homeLogic.clearMomentsCount();
    WNavigator.startWorkMomentsList();
  }

  void viewMyQrcode() => AppNavigator.startMyQrcode();

  void viewMyInfo() => AppNavigator.startMyInfo();

  void copyID() {
    IMUtils.copy(text: imLogic.userInfo.value.userID!);
  }

  void accountSetup() => AppNavigator.startAccountSetup();

  void aboutUs() => AppNavigator.startAboutUs();

  Future<void> logout() async {
    final confirm = await Get.dialog(CustomDialog(title: StrRes.logoutHint));
    if (confirm == true) {
      logoutHelper();
    }
  }

  Future<void> kickedOffline({String? tips}) async {
    if (EasyLoading.isShow) {
      EasyLoading.dismiss();
    }

    Get.snackbar(StrRes.accountWarn, tips ?? StrRes.accountException);
    logoutHelper(false);
  }

  Future<void> logoutHelper([bool requireLogout = true]) async {
    DataSp.removeLoginCertificate();
    await OAuthServiceManager().signOutAll();

    try {
      await LoadingView.singleton.wrap(asyncFunction: () async {
        if (requireLogout) {
          await imLogic.logout();
        }
        pushController.logout();
      });
    } catch (e) {
      Logger.print('Logout failed: $e');
    } finally {
      _resetAppState();
    }
  }

  void _resetAppState() {
    // Drop the in-memory token as well as the persisted certificate so the
    // login page never sends a stale token header.
    ApiService().clearToken();
    try {
      Get.find<HomeLogic>().conversationsAtFirstPage.clear();
    } finally {
      AppNavigator.startLogin();
    }
  }

  @override
  void onInit() {
    kickedOfflineSub = imLogic.onKickedOfflineSubject.listen((value) {
      if (value == KickoffType.userTokenInvalid) {
        kickedOffline(tips: StrRes.tokenInvalid);
      } else if (value == KickoffType.userTokenExpired) {
        kickedOffline(tips: StrRes.tokenExpired);
      } else {
        kickedOffline();
      }
    });
    super.onInit();
  }

  @override
  void onClose() {
    kickedOfflineSub.cancel();
    super.onClose();
  }
}
