import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:get/get.dart';
import '../../core/controller/im_controller.dart';
import '../../core/im_callback.dart';
import 'package:openim_common/openim_common.dart';
import 'package:pull_to_refresh_new/pull_to_refresh.dart';
import 'package:scroll_to_index/scroll_to_index.dart';
import 'package:sprintf/sprintf.dart';
import 'package:zim_sdk/zim_sdk.dart';

import '../../routes/route_observer.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/app_conversation_tile.dart';
import '../../widgets/app_empty_state.dart';
import '../../widgets/app_skeleton.dart';
import '../../widgets/app_text_field.dart';
import 'conversation_logic.dart';

class ConversationPage extends StatefulWidget {
  const ConversationPage({super.key});

  @override
  State<ConversationPage> createState() => _ConversationPageState();
}

class _ConversationPageState extends State<ConversationPage> with RouteAware {
  final logic = Get.find<ConversationLogic>();
  final im = Get.find<IMController>();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribe to route changes
    routeObserver.subscribe(this, ModalRoute.of(context) as PageRoute<dynamic>);
  }

  @override
  void dispose() {
    // Unsubscribe from route changes
    routeObserver.unsubscribe(this);
    super.dispose();
  }

  @override
  void didPush() {
    // Page was pushed onto the navigator
    logic.onPageVisible();
  }

  @override
  void didPopNext() {
    // Page became visible because the page on top was popped
    logic.onPageVisible();
  }

  @override
  void didPushNext() {
    // Another page was pushed on top of this page
    logic.onPageInvisible();
  }

  @override
  void didPop() {
    // This page was popped
    logic.onPageInvisible();
  }

  bool get _isSyncing {
    final status = logic.imStatus.value;
    return status == IMSdkStatus.syncStart ||
        status == IMSdkStatus.synchronizing ||
        status == IMSdkStatus.syncProgress;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textScale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: Obx(() => TitleBar.conversation(
              statusStr: logic.imSdkStatus,
              isFailed: logic.isFailedSdkStatus,
              popCtrl: logic.popCtrl,
              onScan: logic.scan,
              onAddFriend: logic.addFriend,
              onAddGroup: logic.addGroup,
              onCreateGroup: logic.createGroup,
              onVideoMeeting: logic.videoMeeting,
              left: Expanded(
                flex: 2,
                child: Row(
                  mainAxisSize: MainAxisSize.max,
                  children: [
                    AppAvatar(
                      size: 42,
                      imageUrl: im.userInfo.value.faceURL,
                      name: im.userInfo.value.nickname,
                      semanticsLabel: im.userInfo.value.nickname ?? 'My avatar',
                    ),
                    10.horizontalSpace,
                    if (null != im.userInfo.value.nickname)
                      Flexible(
                        child: im.userInfo.value.nickname!.toText
                          ..style = Styles.ts_0C1C33_17sp
                          ..maxLines = 1
                          ..overflow = TextOverflow.ellipsis,
                      ),
                    10.horizontalSpace,
                    if (null != logic.imSdkStatus &&
                        (!logic.reInstall || logic.isFailedSdkStatus))
                      Flexible(
                          child: SyncStatusView(
                        isFailed: logic.isFailedSdkStatus,
                        statusStr: logic.imSdkStatus!,
                      )),
                  ],
                ),
              ),
            )),
      ),
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16.w, 4.h, 16.w, 8.h),
            child: AppSearchField(
              hintText: StrRes.search,
              readOnly: true,
              onTap: logic.globalSearch,
            ),
          ),
          Expanded(
            child: Obx(() => SlidableAutoCloseBehavior(
                  child: SmartRefresher(
                    key: logic.globalKey,
                    controller: logic.refreshController,
                    header: IMViews.buildHeader(),
                    footer: IMViews.buildFooter(),
                    enablePullUp: true,
                    enablePullDown: true,
                    onRefresh: logic.onRefresh,
                    onLoading: logic.onLoadMore,
                    child: logic.list.isEmpty
                        ? (_isSyncing
                            ? const AppSkeletonList()
                            : _buildEmptyListView())
                        : ListView.builder(
                            itemExtent: 78 * textScale,
                            // Rows are rebuilt from ConversationInfo, so keeping
                            // them alive off-screen is pure memory overhead.
                            addAutomaticKeepAlives: false,
                            cacheExtent: 400,
                            itemCount: logic.list.length,
                            controller: logic.scrollController,
                            itemBuilder: (_, index) => AutoScrollTag(
                              key: ValueKey(index),
                              controller: logic.scrollController,
                              index: index,
                              child: _buildConversationItemView(
                                logic.list.elementAt(index),
                                index,
                              ),
                            ),
                          ),
                  ),
                )),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyListView() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 80),
        AppEmptyState(
          icon: Icons.forum_outlined,
          title: StrRes.noConversationsYet,
          message: StrRes.noConversationsHint,
        ),
      ],
    );
  }

  Widget _buildConversationItemView(ConversationInfo info, int index) {
    final showName = logic.getShowName(info);
    final muted = logic.isNotDisturb(info);
    final unread = logic.getUnreadCount(info);

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 2.h),
      child: Slidable(
        key: ValueKey(info.conversationID),
        endActionPane: ActionPane(
          motion: const ScrollMotion(),
          extentRatio: logic.existUnreadMsg(info)
              ? 0.78
              : (logic.isPinned(info) ? 0.56 : 0.46),
          children: [
            _buildAction(
              icon: logic.isPinned(info)
                  ? Icons.push_pin_outlined
                  : Icons.push_pin_rounded,
              label: logic.isPinned(info) ? StrRes.cancelTop : StrRes.top,
              color: AppColors.brand,
              onPressed: () => logic.pinConversation(info),
            ),
            if (logic.existUnreadMsg(info))
              _buildAction(
                icon: Icons.done_all_rounded,
                label: StrRes.markHasRead,
                color: AppColors.success,
                onPressed: () => logic.markMessageHasRead(info),
              ),
            _buildAction(
              icon: Icons.delete_outline_rounded,
              label: StrRes.delete,
              color: AppColors.danger,
              onPressed: () => logic.deleteConversation(info),
            ),
          ],
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color:
                  Theme.of(context).colorScheme.outline.withValues(alpha: 0.45),
            ),
          ),
          child: AppConversationTile(
            title: showName,
            avatarUrl: info.faceURL,
            avatarName: showName,
            isGroup: logic.isGroupChat(info),
            time: logic.getTime(info),
            unreadCount: unread,
            muted: muted,
            pinned: logic.isPinned(info),
            statusIcon: _getMessageStatus(info),
            previewWidget: _buildPreview(context, info),
            entranceIndex: index < 8 ? index : -1,
            onTap: () => logic.toChat(conversationInfo: info),
          ),
        ),
      ),
    );
  }

  Widget _buildPreview(BuildContext context, ConversationInfo info) {
    final scheme = Theme.of(context).colorScheme;
    final textStyle = AppTypography.bodySmall.copyWith(
      color: scheme.onSurfaceVariant,
      fontSize: 13.5,
    );
    final accentText = scheme.brightness == Brightness.dark
        ? AppColors.brandSoft
        : AppColors.brandStrong;
    return MatchTextView(
      text: logic.getContent(info),
      textStyle: textStyle,
      allAtMap: logic.getAtUserMap(info),
      prefixSpan: TextSpan(
        text: '',
        children: [
          if (logic.isNotDisturb(info) && logic.getUnreadCount(info) > 0)
            TextSpan(
              text:
                  '[${sprintf(StrRes.nPieces, [logic.getUnreadCount(info)])}] ',
              style: textStyle,
            ),
          TextSpan(
            text: logic.getPrefixTag(info),
            style: textStyle.copyWith(
              color: accentText,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      patterns: <MatchPattern>[
        MatchPattern(
          type: PatternType.at,
          style: textStyle.copyWith(color: accentText),
        ),
      ],
    );
  }

  Widget _buildAction({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return CustomSlidableAction(
      onPressed: (_) {
        AppMotion.haptic(HapticFeedbackType.selection);
        onPressed();
      },
      backgroundColor: color,
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: Colors.white, size: 22),
          4.verticalSpace,
          Text(
            label,
            style: Styles.ts_FFFFFF_12sp,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget? _getMessageStatus(ConversationInfo info) {
    try {
      if (info.latestMsg == null ||
          info.latestMsg!.sendID != OpenIM.iMManager.userID ||
          !info.latestMsg!.isNormalMessage) {
        return null;
      }

      final status = info.latestMsg?.status;

      switch (status) {
        case MessageStatus.sending:
          return SizedBox(
            width: 12.w,
            height: 12.h,
            child: const CircularProgressIndicator(strokeWidth: 1.6),
          );
        case MessageStatus.failed:
          return Icon(Icons.error_rounded, color: Styles.c_FF381F, size: 13.w);
        case MessageStatus.succeeded:
          if (info.isGroupChat) {
            return null;
          }

          if (info.latestMsg?.isRead == true) {
            return Icon(
              Icons.done_all_rounded,
              size: 14.w,
              color: Theme.of(context).colorScheme.primary,
            );
          } else {
            return Icon(
              Icons.done_rounded,
              size: 14.w,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            );
          }
        default:
          return null;
      }
    } catch (e, s) {
      Logger.print('------e:$e s:$s');
      return null;
    }
  }
}
