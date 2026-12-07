import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:zim_common/zim_common.dart';
import 'package:zim_organization/zim_organization.dart';

import '../select_organization_logic.dart';

class SelectContactsFromSearchOrganizationLogic extends GetxController {
  OrganizationMultiSelBridge get bridge => PackageBridge.organizationBridge!;
  final logic = Get.find<SelectContactsFromOrganizationLogic>();
  final searchCtrl = TextEditingController();
  final focusNode = FocusNode();
  final deptList = <DeptInfo>[].obs;
  final memberList = <MemberUser>[].obs;
  final count = 40;

  @override
  void onInit() {
    searchCtrl.addListener(_clearInput);
    super.onInit();
  }

  @override
  void onClose() {
    focusNode.dispose();
    searchCtrl.dispose();
    super.onClose();
  }

  void _clearInput() {
    final key = searchCtrl.text.trim();
    if (key.isEmpty) {
      memberList.clear();
    }
  }

  bool get isSearchNotResult =>
      searchCtrl.text.trim().isNotEmpty && memberList.isEmpty;

  void search() async {
    if (searchCtrl.text.trim().isEmpty) {
      return;
    }
    var result = await LoadingView.singleton.wrap(
      asyncFunction: () => OApis.searchDeptMember(
        keyword: searchCtrl.text.trim(),
      ),
    );
    logic.updateDefaultChecked(result.members);
    memberList.assignAll(result.members ?? []);
  }
}
