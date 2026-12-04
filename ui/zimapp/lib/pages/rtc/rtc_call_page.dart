import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';

import 'rtc_call_logic.dart';
import 'rtc_media_service.dart';
import 'widgets/invite_sheet.dart';
import 'widgets/participant_tile.dart';
import 'widgets/rtc_controls.dart';

/// Full-screen call/meeting UI.
///
/// Renders one of: loading, error, signalling-only, or the connected media
/// stage (remote grid + local PiP + controls).
class RtcCallPage extends StatefulWidget {
  RtcCallPage({super.key, RtcCallLogic? logic})
      : logic = logic ?? Get.find<RtcCallLogic>();

  final RtcCallLogic logic;

  @override
  State<RtcCallPage> createState() => _RtcCallPageState();
}

class _RtcCallPageState extends State<RtcCallPage> {
  static const _background = Color(0xFF101114);
  static const _panel = Color(0xFF1B1D23);

  RtcCallLogic get logic => widget.logic;

  late final Worker _dismissWorker;

  @override
  void initState() {
    super.initState();
    // Peer reject (1004 signalType=3) / cancel (5) ends the outgoing call and
    // asks the page to close itself (the logic already showed the toast).
    _dismissWorker = ever<bool>(logic.dismissRequested, (dismiss) {
      if (!dismiss || !mounted) return;
      final navigator = Navigator.of(context);
      if (navigator.canPop()) navigator.pop();
    });
  }

  @override
  void dispose() {
    _dismissWorker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onLeavePressed(context);
      },
      child: Scaffold(
        backgroundColor: _background,
        body: SafeArea(
          child: Obx(() {
            final status = logic.status.value;
            return Stack(
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.only(top: 62.h, bottom: 108.h),
                    child: _buildBody(context, status),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _buildTopBar(context, status),
                ),
                if (logic.rejectedTip.value.isNotEmpty &&
                    status != RtcCallStatus.ended)
                  Positioned(
                    left: 12.w,
                    right: 12.w,
                    bottom: 118.h,
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: 10.w,
                        vertical: 7.h,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFB020).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(8.r),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.info_outline_rounded,
                            color: Color(0xFFFFB020),
                            size: 16,
                          ),
                          SizedBox(width: 6.w),
                          Expanded(
                            child: Text(
                              logic.rejectedTip.value,
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 11.sp,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: RtcControls(
                    micOn: logic.micOn.value,
                    cameraOn: logic.cameraOn.value,
                    screenSharing: logic.screenSharing.value,
                    recording: logic.recording.value,
                    isHost: logic.isHost.value,
                    mediaEnabled: logic.hasMediaPlane,
                    participantCount: logic.participantCount,
                    onMic: () => logic.toggleMicrophone(),
                    onCamera: () => logic.toggleCamera(),
                    onSwitchCamera: () => logic.switchCamera(),
                    onScreenShare: () => logic.toggleScreenShare(),
                    onInvite: () => _showInvite(context),
                    onParticipants: () => _showParticipantSheet(context),
                    onLayout: () => _showLayoutSheet(context),
                    onRecord: () => logic.toggleRecording(),
                    onLeave: () => _onLeavePressed(context),
                  ),
                ),
                if (status == RtcCallStatus.connected &&
                    logic.localScreenTrack.value == null)
                  Positioned(
                    top: 70.h,
                    right: 10.w,
                    child: _buildLocalPreview(context),
                  ),
              ],
            );
          }),
        ),
      ),
    );
  }

  // ─── Chrome ───

  Widget _buildTopBar(BuildContext context, RtcCallStatus status) {
    return Container(
      padding: EdgeInsets.fromLTRB(2.w, 2.h, 8.w, 8.h),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0x00101114), Color(0xE6101114)],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => _onLeavePressed(context),
            icon: Icon(
              Icons.keyboard_arrow_down_rounded,
              color: Colors.white,
              size: 30.sp,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        logic.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16.sp,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (logic.recording.value) ...[
                      SizedBox(width: 6.w),
                      Container(
                        width: 7.w,
                        height: 7.w,
                        decoration: const BoxDecoration(
                          color: Color(0xFFFF5A5F),
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: 3.w),
                      Text(
                        '录制中',
                        style: TextStyle(
                          color: const Color(0xFFFF8A8D),
                          fontSize: 10.sp,
                        ),
                      ),
                    ],
                  ],
                ),
                SizedBox(height: 2.h),
                Row(
                  children: [
                    Text(
                      _statusLine(status),
                      style: TextStyle(color: Colors.white60, fontSize: 11.sp),
                    ),
                    if (logic.isHost.value) ...[
                      SizedBox(width: 6.w),
                      _badge('主持人', const Color(0xFFFFB020)),
                    ],
                    if (logic.isSignallingOnly) ...[
                      SizedBox(width: 6.w),
                      _badge('纯信令', const Color(0xFF8E9AB0)),
                    ],
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => _showParticipantSheet(context),
            icon: Icon(
              Icons.people_alt_rounded,
              color: Colors.white,
              size: 22.sp,
            ),
          ),
        ],
      ),
    );
  }

  Widget _badge(String text, Color color) => Container(
        padding: EdgeInsets.symmetric(horizontal: 5.w, vertical: 1.h),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(3.r),
        ),
        child: Text(
          text,
          style: TextStyle(color: color, fontSize: 9.sp),
        ),
      );

  String _statusLine(RtcCallStatus status) {
    switch (status) {
      case RtcCallStatus.preparing:
      case RtcCallStatus.connecting:
        return logic.connectingMessage.value;
      case RtcCallStatus.reconnecting:
        return '正在重新连接…';
      case RtcCallStatus.signallingOnly:
        return '纯信令模式 · ${logic.participantCount}人';
      case RtcCallStatus.error:
        return '连接失败';
      case RtcCallStatus.ended:
        return '会议已结束';
      case RtcCallStatus.connected:
      case RtcCallStatus.idle:
        return '${logic.durationText} · ${logic.participantCount}人';
    }
  }

  // ─── Body states ───

  Widget _buildBody(BuildContext context, RtcCallStatus status) {
    switch (status) {
      case RtcCallStatus.idle:
      case RtcCallStatus.preparing:
      case RtcCallStatus.connecting:
      case RtcCallStatus.reconnecting:
        return _buildLoading(context);
      case RtcCallStatus.error:
        return _buildError(context);
      case RtcCallStatus.signallingOnly:
        return _buildSignallingOnly(context);
      case RtcCallStatus.ended:
        return _buildEnded(context);
      case RtcCallStatus.connected:
        return _buildConnected(context);
    }
  }

  Widget _buildConnected(BuildContext context) {
    final warning = logic.permissionWarning.value;
    if (warning.isEmpty) return _buildStage(context);
    return Column(
      children: [
        Container(
          margin: EdgeInsets.fromLTRB(8.w, 4.h, 8.w, 4.h),
          padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 6.h),
          decoration: BoxDecoration(
            color: const Color(0xFFFFB020).withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(8.r),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.info_outline_rounded,
                color: Color(0xFFFFB020),
                size: 16,
              ),
              SizedBox(width: 6.w),
              Expanded(
                child: Text(
                  warning,
                  style: TextStyle(color: Colors.white70, fontSize: 11.sp),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: _buildStage(context)),
      ],
    );
  }

  Widget _buildLoading(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 34,
            height: 34,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: Colors.white70,
            ),
          ),
          SizedBox(height: 18.h),
          Text(
            logic.connectingMessage.value,
            style: TextStyle(color: Colors.white, fontSize: 15.sp),
          ),
          if (logic.roomID.value.isNotEmpty) ...[
            SizedBox(height: 8.h),
            Text(
              '房间号 ${logic.roomID.value}',
              style: TextStyle(color: Colors.white38, fontSize: 11.sp),
            ),
          ],
          SizedBox(height: 22.h),
          TextButton(
            onPressed: () => _leaveAndClose(context),
            child: Text(
              '取消',
              style: TextStyle(color: Colors.white54, fontSize: 14.sp),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(BuildContext context) {
    final isSfu = logic.errorMessage.value.contains('媒体服务');
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: 28.w),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.video_call_rounded,
              color: const Color(0xFFFF5A5F),
              size: 54.sp,
            ),
            SizedBox(height: 16.h),
            Text(
              '无法加入会议',
              style: TextStyle(
                color: Colors.white,
                fontSize: 18.sp,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: 10.h),
            Text(
              logic.errorMessage.value,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white70,
                fontSize: 13.sp,
                height: 1.5,
              ),
            ),
            if (isSfu) ...[
              SizedBox(height: 12.h),
              Container(
                padding: EdgeInsets.all(10.w),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(8.r),
                ),
                child: Text(
                  '请让管理员在服务端 config.yaml 的 [rtc] 段配置 '
                  'sfu_url / api_key / api_secret 后重试。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white54,
                    fontSize: 11.sp,
                    height: 1.5,
                  ),
                ),
              ),
            ],
            if (logic.roomID.value.isNotEmpty) ...[
              SizedBox(height: 12.h),
              SelectableText(
                '房间号 ${logic.roomID.value}',
                style: TextStyle(color: Colors.white38, fontSize: 11.sp),
              ),
            ],
            SizedBox(height: 24.h),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: () => logic.retry(),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white30),
                  ),
                  child: const Text('重试'),
                ),
                SizedBox(width: 14.w),
                FilledButton(
                  onPressed: () => _leaveAndClose(context),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFE5484D),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('退出'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSignallingOnly(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: 28.w),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.phonelink_off_rounded,
              color: const Color(0xFFFFB020),
              size: 54.sp,
            ),
            SizedBox(height: 16.h),
            Text(
              '纯信令会议',
              style: TextStyle(
                color: Colors.white,
                fontSize: 18.sp,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: 10.h),
            Text(
              '服务端未配置 SFU 媒体服务器，当前仅同步会议成员和信令，'
              '无法进行音视频通话。',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white70,
                fontSize: 13.sp,
                height: 1.5,
              ),
            ),
            SizedBox(height: 12.h),
            Container(
              padding: EdgeInsets.all(10.w),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8.r),
              ),
              child: Text(
                '管理员可在 config.yaml 的 [rtc] 段配置 sfu_url / api_key / '
                'api_secret，重启后可启用音视频。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white54,
                  fontSize: 11.sp,
                  height: 1.5,
                ),
              ),
            ),
            if (logic.roomID.value.isNotEmpty) ...[
              SizedBox(height: 12.h),
              SelectableText(
                '房间号 ${logic.roomID.value}',
                style: TextStyle(color: Colors.white38, fontSize: 11.sp),
              ),
            ],
            SizedBox(height: 22.h),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: () => _showParticipantSheet(context),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white30),
                  ),
                  child: const Text('查看成员'),
                ),
                SizedBox(width: 14.w),
                OutlinedButton(
                  onPressed: () => logic.reconnect(),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white30),
                  ),
                  child: const Text('重试'),
                ),
                SizedBox(width: 14.w),
                FilledButton(
                  onPressed: () => _leaveAndClose(context),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFE5484D),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('离开'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEnded(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.call_end_rounded, color: Colors.white38, size: 48.sp),
          SizedBox(height: 14.h),
          Text(
            '会议已结束',
            style: TextStyle(color: Colors.white70, fontSize: 15.sp),
          ),
          SizedBox(height: 18.h),
          TextButton(
            onPressed: () => _leaveAndClose(context),
            child: const Text('返回'),
          ),
        ],
      ),
    );
  }

  // ─── Connected stage ───

  Widget _buildStage(BuildContext context) {
    final screenTrack =
        logic.remoteScreenTrack.value ?? logic.localScreenTrack.value;
    if (screenTrack != null) {
      return _buildScreenShareStage(context, screenTrack);
    }

    final remote = logic.remoteParticipants;
    if (remote.isEmpty) {
      return _buildWaitingForParticipants();
    }

    final columns = _columnsFor(logic.layout.value, remote.length);
    return GridView.builder(
      padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 6.h,
        crossAxisSpacing: 6.w,
        childAspectRatio: columns == 1 ? 16 / 10 : 3 / 4,
      ),
      itemCount: remote.length,
      itemBuilder: (context, index) {
        final participant = remote[index];
        return ParticipantTile(
          name: participant.name,
          video: logic.buildVideoView(participant.cameraTrack),
          isCameraOn: participant.isCameraOn && participant.cameraTrack != null,
          isMicOn: participant.isMicOn,
          isSpeaking: participant.isSpeaking,
          isHost: participant.isHost,
          onTap: () => _showParticipantSheet(context),
        );
      },
    );
  }

  Widget _buildScreenShareStage(BuildContext context, RtcTrackRef track) {
    final isRemote = logic.remoteScreenTrack.value != null;
    final sharer = _screenSharerName(isRemote);
    return Column(
      children: [
        Expanded(
          child: Container(
            margin: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(10.r),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                logic.buildVideoView(
                  track,
                  fit: BoxFit.contain,
                ),
                Positioned(
                  top: 8.h,
                  left: 8.w,
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: 8.w,
                      vertical: 3.h,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(4.r),
                    ),
                    child: Text(
                      '$sharer 正在共享屏幕',
                      style: TextStyle(color: Colors.white, fontSize: 10.sp),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        SizedBox(
          height: 88.h,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: 8.w),
            itemCount: logic.participants.length,
            separatorBuilder: (_, __) => SizedBox(width: 6.w),
            itemBuilder: (context, index) {
              final participant = logic.participants[index];
              return SizedBox(
                width: 100.w,
                child: ParticipantTile(
                  name: participant.name,
                  video: logic.buildVideoView(participant.cameraTrack),
                  isCameraOn:
                      participant.isCameraOn && participant.cameraTrack != null,
                  isMicOn: participant.isMicOn,
                  isSpeaking: participant.isSpeaking,
                  isHost: participant.isHost,
                  isLocal: participant.isLocal,
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  String _screenSharerName(bool isRemote) {
    if (!isRemote) {
      return logic.localParticipant?.name ?? '我';
    }
    for (final participant in logic.remoteParticipants) {
      if (participant.screenTrack != null) return participant.name;
    }
    return '成员';
  }

  Widget _buildWaitingForParticipants() {
    final local = logic.localParticipant;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 42.r,
            backgroundColor: const Color(0xFF3D5AFE),
            child: Text(
              (local?.name.isNotEmpty ?? false)
                  ? local!.name.substring(0, 1)
                  : '?',
              style: TextStyle(color: Colors.white, fontSize: 30.sp),
            ),
          ),
          SizedBox(height: 18.h),
          Text(
            '等待其他成员加入…',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15.sp,
              fontWeight: FontWeight.w500,
            ),
          ),
          SizedBox(height: 8.h),
          Text(
            logic.args.groupID == null
                ? '可以把会议号发给好友，或在下方点击「邀请」'
                : '点击下方「邀请」通知群成员加入',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white38, fontSize: 11.sp),
          ),
          if (logic.roomID.value.isNotEmpty) ...[
            SizedBox(height: 10.h),
            SelectableText(
              '房间号 ${logic.roomID.value}',
              style: TextStyle(color: Colors.white30, fontSize: 10.sp),
            ),
          ],
        ],
      ),
    );
  }

  int _columnsFor(int layout, int count) {
    if (count <= 1) return 1;
    switch (layout) {
      case 1:
        return 1;
      case 2:
        return 2;
      case 4:
        return 2;
      case 9:
        return 3;
      default:
        return count <= 4 ? 2 : 3;
    }
  }

  Widget _buildLocalPreview(BuildContext context) {
    return GestureDetector(
      onTap: () => _showParticipantSheet(context),
      child: Container(
        width: 96.w,
        height: 132.h,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10.r),
          border: Border.all(color: Colors.white24),
          boxShadow: const [
            BoxShadow(color: Colors.black45, blurRadius: 12),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: ParticipantTile(
          name: '我',
          video: logic.buildVideoView(
            logic.localVideoTrack.value,
            mirror: true,
          ),
          isCameraOn: logic.localVideoTrack.value != null,
          isMicOn: logic.micOn.value,
          isLocal: true,
          isHost: logic.isHost.value,
          showName: false,
        ),
      ),
    );
  }

  // ─── Sheets / actions ───

  void _showInvite(BuildContext context) {
    showInviteSheet(
      context: context,
      groupID: logic.args.groupID,
      excludedUserIDs: {logic.myUserID},
      onInvite: logic.inviteUsers,
    );
  }

  void _showLayoutSheet(BuildContext context) {
    final options = <(int, String, IconData)>[
      (1, '单列', Icons.crop_portrait_rounded),
      (2, '双列', Icons.view_agenda_rounded),
      (4, '四宫格', Icons.grid_view_rounded),
      (9, '九宫格', Icons.apps_rounded),
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16.r)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.all(14.h),
              child: Text(
                '画面布局',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15.sp,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (final option in options)
              ListTile(
                leading: Icon(
                  option.$3,
                  color: logic.layout.value == option.$1
                      ? const Color(0xFF18E875)
                      : Colors.white54,
                ),
                title: Text(
                  option.$2,
                  style: TextStyle(color: Colors.white, fontSize: 14.sp),
                ),
                trailing: logic.layout.value == option.$1
                    ? const Icon(
                        Icons.check_circle_rounded,
                        color: Color(0xFF18E875),
                      )
                    : null,
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  logic.setLayout(option.$1);
                },
              ),
            SizedBox(height: 8.h),
          ],
        ),
      ),
    );
  }

  void _showParticipantSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ParticipantSheet(logic: logic),
    );
  }

  Future<void> _onLeavePressed(BuildContext context) async {
    if (logic.status.value == RtcCallStatus.ended) {
      if (context.mounted) Navigator.of(context).pop();
      return;
    }
    // Outgoing call still ringing: leaving is a cancel, no "end meeting"
    // choice is meaningful before anyone answered.
    if (logic.isRinging) {
      await logic.leave();
      if (context.mounted) Navigator.of(context).pop();
      return;
    }
    if (logic.isHost.value) {
      final end = await showModalBottomSheet<bool>(
        context: context,
        backgroundColor: _panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16.r)),
        ),
        builder: (sheetContext) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.all(14.h),
                child: Text(
                  '结束会议？',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15.sp,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.logout_rounded, color: Colors.white),
                title: Text(
                  '离开会议（会议继续）',
                  style: TextStyle(color: Colors.white, fontSize: 14.sp),
                ),
                onTap: () => Navigator.of(sheetContext).pop(false),
              ),
              ListTile(
                leading: const Icon(
                  Icons.call_end_rounded,
                  color: Color(0xFFE5484D),
                ),
                title: Text(
                  '结束会议（所有人退出）',
                  style: TextStyle(
                    color: const Color(0xFFE5484D),
                    fontSize: 14.sp,
                  ),
                ),
                onTap: () => Navigator.of(sheetContext).pop(true),
              ),
              SizedBox(height: 8.h),
            ],
          ),
        ),
      );
      if (end == null) return;
      if (end) {
        await logic.endMeetingForAll();
      } else {
        await logic.leave();
      }
    } else {
      final leave = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('离开会议'),
          content: const Text('确定要离开当前会议吗？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('离开'),
            ),
          ],
        ),
      );
      if (leave != true) return;
      await logic.leave();
    }
    if (context.mounted) Navigator.of(context).pop();
  }

  Future<void> _leaveAndClose(BuildContext context) async {
    await logic.leave();
    if (context.mounted) Navigator.of(context).pop();
  }
}

class _ParticipantSheet extends StatelessWidget {
  const _ParticipantSheet({required this.logic});

  final RtcCallLogic logic;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.58,
      decoration: BoxDecoration(
        color: const Color(0xFF1B1D23),
        borderRadius: BorderRadius.vertical(top: Radius.circular(18.r)),
      ),
      child: SafeArea(
        top: false,
        child: Obx(() {
          final list = logic.participants;
          return Column(
            children: [
              SizedBox(height: 8.h),
              Container(
                width: 36.w,
                height: 4.h,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2.r),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(16.w, 14.h, 16.w, 8.h),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '会议成员 (${list.length})',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16.sp,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (logic.hasMediaPlane)
                      Text(
                        logic.amIHost ? '静音/移除' : '仅主持人可管理',
                        style: TextStyle(
                          color: Colors.white38,
                          fontSize: 11.sp,
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (context, index) {
                    final participant = list[index];
                    return _ParticipantRow(
                      logic: logic,
                      participant: participant,
                    );
                  },
                ),
              ),
            ],
          );
        }),
      ),
    );
  }
}

class _ParticipantRow extends StatelessWidget {
  const _ParticipantRow({required this.logic, required this.participant});

  final RtcCallLogic logic;
  final RtcCallParticipant participant;

  @override
  Widget build(BuildContext context) {
    final isSelf = participant.isLocal;
    final canModerate = logic.canModerateParticipants && !isSelf;
    final micIcon = Icon(
      participant.isMicOn ? Icons.mic_rounded : Icons.mic_off_rounded,
      color: participant.isMicOn ? Colors.white38 : const Color(0xFFFF5A5F),
      size: 18,
    );
    return ListTile(
      contentPadding: EdgeInsets.symmetric(horizontal: 16.w),
      leading: CircleAvatar(
        radius: 18.r,
        backgroundColor: const Color(0xFF3D5AFE),
        child: Text(
          participant.name.isEmpty ? '?' : participant.name.substring(0, 1),
          style: const TextStyle(color: Colors.white, fontSize: 14),
        ),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              participant.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white, fontSize: 14.sp),
            ),
          ),
          if (participant.isHost)
            Padding(
              padding: EdgeInsets.only(left: 6.w),
              child: const Icon(
                Icons.star_rounded,
                color: Color(0xFFFFB020),
                size: 14,
              ),
            ),
        ],
      ),
      subtitle: Text(
        isSelf ? '我' : (participant.isMicOn ? '麦克风已开' : '已静音'),
        style: TextStyle(
          color: participant.isMicOn ? Colors.white38 : const Color(0xFFFF8A8D),
          fontSize: 10.sp,
        ),
      ),
      trailing: canModerate
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: participant.isMicOn ? '静音' : '解除静音',
                  onPressed: () => logic.muteParticipant(
                    participant.userID,
                    participant.isMicOn,
                  ),
                  icon: Icon(
                    participant.isMicOn
                        ? Icons.mic_off_rounded
                        : Icons.mic_rounded,
                    color: Colors.white60,
                  ),
                ),
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_horiz, color: Colors.white60),
                  color: const Color(0xFF2A2D34),
                  onSelected: (value) {
                    if (value == 'kick') {
                      _confirmKick(context);
                    } else if (value == 'host') {
                      logic.transferHost(participant.userID);
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'host',
                      child: Text(
                        '设为主持人',
                        style: TextStyle(color: Colors.white, fontSize: 13.sp),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'kick',
                      child: Text(
                        '移除会议',
                        style: TextStyle(
                          color: const Color(0xFFFF5A5F),
                          fontSize: 13.sp,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            )
          : (isSelf
              ? micIcon
              : Tooltip(
                  message: '仅主持人可以静音或移除成员',
                  child: micIcon,
                )),
    );
  }

  Future<void> _confirmKick(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除成员'),
        content: Text('确定将 ${participant.name} 移出会议吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await logic.kickParticipant(participant.userID);
    }
  }
}
