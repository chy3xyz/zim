import 'package:flutter/material.dart';
import 'package:zim_sdk/zim_sdk.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';

import '../../../routes/app_navigator.dart';

class ChangePwdLogic extends GetxController {
  final oldPwdCtrl = TextEditingController();
  final newPwdCtrl = TextEditingController();
  final againPwdCtrl = TextEditingController();
  final pushController = Get.find<PushController>();

  @override
  void onClose() {
    oldPwdCtrl.dispose();
    newPwdCtrl.dispose();
    againPwdCtrl.dispose();
    super.onClose();
  }

  void confirm() async {
    if (oldPwdCtrl.text.isEmpty) {
      IMViews.showToast(StrRes.plsEnterOldPwd);
      return;
    }
    if (!IMUtils.isValidPassword(newPwdCtrl.text)) {
      IMViews.showToast(
          '${StrRes.wrongPasswordFormat}(${StrRes.loginPwdFormat})');
      return;
    }
    if (newPwdCtrl.text.isEmpty) {
      IMViews.showToast(StrRes.plsEnterNewPwd);
      return;
    }
    if (againPwdCtrl.text.isEmpty) {
      IMViews.showToast(StrRes.plsEnterConfirmPwd);
      return;
    }
    if (newPwdCtrl.text != againPwdCtrl.text) {
      IMViews.showToast(StrRes.twicePwdNoSame);
      return;
    }

    if (oldPwdCtrl.text == newPwdCtrl.text) {
      IMViews.showToast(StrRes.oldAndNewPwdSame);
      return;
    }

    final result = await LoadingView.singleton.wrap(
      asyncFunction: () => Apis.changePassword(
        userID: OpenIM.iMManager.userID,
        newPassword: newPwdCtrl.text,
        currentPassword: oldPwdCtrl.text,
      ),
    );
    if (result) {
      IMViews.showToast(StrRes.changedSuccessfully);
      await LoadingView.singleton.wrap(asyncFunction: () async {
        await DataSp.removeLoginCertificate();
        pushController.logout();
      });
      AppNavigator.startLogin();
    }
  }
}
