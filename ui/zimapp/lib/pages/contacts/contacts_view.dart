import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';
import 'package:openim_organization/openim_organization.dart';

import '../../theme/app_tokens.dart';
import '../../widgets/app_card.dart';
import 'contacts_logic.dart';

class ContactsPage extends StatelessWidget {
  final logic = Get.find<ContactsLogic>();

  ContactsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: TitleBar.contacts(
        onClickAddContacts: logic.addContacts,
        onClickSearch: logic.searchContacts,
      ),
      backgroundColor: scheme.surface,
      body: Obx(
        () => ListView(
          padding: EdgeInsets.fromLTRB(16.w, 4.h, 16.w, 32.h),
          children: [
            AppSectionHeader(
              title: StrRes.newFriend,
              padding: EdgeInsets.fromLTRB(4.w, 8.h, 4.w, 8.h),
            ),
            _buildGroupCard(
              children: [
                AppListTile(
                  leading: _buildIcon(context, ImageRes.newFriend),
                  title: StrRes.newFriend,
                  badgeCount: logic.friendApplicationCount,
                  showChevron: true,
                  onTap: logic.newFriend,
                ),
                _buildDivider(context),
                AppListTile(
                  leading: _buildIcon(context, ImageRes.newGroup),
                  title: StrRes.newGroupRequest,
                  badgeCount: logic.groupApplicationCount,
                  showChevron: true,
                  onTap: logic.newGroup,
                ),
              ],
            ),
            AppSectionHeader(
              title: StrRes.myFriend,
              padding: EdgeInsets.fromLTRB(4.w, 20.h, 4.w, 8.h),
            ),
            _buildGroupCard(
              children: [
                AppListTile(
                  leading: _buildIcon(context, ImageRes.myFriend),
                  title: StrRes.myFriend,
                  showChevron: true,
                  onTap: logic.myFriend,
                ),
                _buildDivider(context),
                AppListTile(
                  leading: _buildIcon(context, ImageRes.myGroup),
                  title: StrRes.myGroup,
                  showChevron: true,
                  onTap: logic.myGroup,
                ),
              ],
            ),
            Padding(
              padding: EdgeInsets.only(top: 20.h),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadii.lg),
                child: const DeptItemView.contacts(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupCard({required List<Widget> children}) {
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(children: children),
    );
  }

  Widget _buildDivider(BuildContext context) {
    return Divider(
      height: 0.5,
      indent: 66,
      color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.55),
    );
  }

  Widget _buildIcon(BuildContext context, String asset) {
    return Container(
      width: 38,
      height: 38,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        gradient: AppGradients.surfaceGlow,
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Image.asset(
        asset,
        package: 'openim_common',
        fit: BoxFit.contain,
      ),
    );
  }
}
