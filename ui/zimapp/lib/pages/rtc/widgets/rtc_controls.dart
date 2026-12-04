import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

/// Bottom control bar for the call/meeting page.
class RtcControls extends StatelessWidget {
  const RtcControls({
    super.key,
    required this.micOn,
    required this.cameraOn,
    required this.screenSharing,
    required this.recording,
    required this.isHost,
    required this.mediaEnabled,
    required this.participantCount,
    this.onMic,
    this.onCamera,
    this.onSwitchCamera,
    this.onScreenShare,
    this.onInvite,
    this.onParticipants,
    this.onLayout,
    this.onRecord,
    required this.onLeave,
  });

  final bool micOn;
  final bool cameraOn;
  final bool screenSharing;
  final bool recording;
  final bool isHost;
  final bool mediaEnabled;
  final int participantCount;
  final VoidCallback? onMic;
  final VoidCallback? onCamera;
  final VoidCallback? onSwitchCamera;
  final VoidCallback? onScreenShare;
  final VoidCallback? onInvite;
  final VoidCallback? onParticipants;
  final VoidCallback? onLayout;
  final VoidCallback? onRecord;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(12.w, 10.h, 12.w, 12.h),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00101114), Color(0xE6101114)],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _ControlButton(
                      icon: micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                      label: micOn ? '静音' : '取消静音',
                      active: micOn,
                      enabled: mediaEnabled,
                      onTap: onMic,
                    ),
                    _ControlButton(
                      icon: cameraOn
                          ? Icons.videocam_rounded
                          : Icons.videocam_off_rounded,
                      label: cameraOn ? '关闭视频' : '开启视频',
                      active: cameraOn,
                      enabled: mediaEnabled,
                      onTap: onCamera,
                    ),
                    if (cameraOn)
                      _ControlButton(
                        icon: Icons.flip_camera_android_rounded,
                        label: '翻转',
                        enabled: mediaEnabled,
                        onTap: onSwitchCamera,
                      ),
                    _ControlButton(
                      icon: screenSharing
                          ? Icons.stop_screen_share_rounded
                          : Icons.screen_share_rounded,
                      label: screenSharing ? '停止共享' : '共享屏幕',
                      active: screenSharing,
                      enabled: mediaEnabled,
                      onTap: onScreenShare,
                    ),
                    _ControlButton(
                      icon: Icons.person_add_alt_1_rounded,
                      label: '邀请',
                      onTap: onInvite,
                    ),
                    _ControlButton(
                      icon: Icons.people_alt_rounded,
                      label: '成员($participantCount)',
                      onTap: onParticipants,
                    ),
                    _ControlButton(
                      icon: Icons.grid_view_rounded,
                      label: '布局',
                      enabled: mediaEnabled && isHost,
                      disabledHint: isHost ? null : '仅主持人可以切换布局',
                      onTap: onLayout,
                    ),
                    _ControlButton(
                      icon: recording
                          ? Icons.stop_circle_rounded
                          : Icons.fiber_manual_record_rounded,
                      label: recording ? '停止录制' : '录制',
                      active: recording,
                      danger: recording,
                      enabled: mediaEnabled && isHost,
                      disabledHint: isHost ? null : '仅主持人可以控制录制',
                      onTap: onRecord,
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(width: 8.w),
            _ControlButton(
              icon: Icons.call_end_rounded,
              label: '离开',
              danger: true,
              onTap: onLeave,
              compact: false,
            ),
          ],
        ),
      ),
    );
  }
}

class _ControlButton extends StatelessWidget {
  const _ControlButton({
    required this.icon,
    required this.label,
    this.active = false,
    this.danger = false,
    this.enabled = true,
    this.disabledHint,
    this.compact = true,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final bool danger;
  final bool enabled;

  /// Tooltip shown when [enabled] is false (host-only actions explain why).
  final String? disabledHint;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final size = compact ? 46.w : 54.w;
    final background = danger
        ? const Color(0xFFE5484D)
        : (active ? Colors.white : Colors.white.withValues(alpha: 0.14));
    final foreground = danger || !active ? Colors.white : Colors.black87;
    final effectiveOnTap = enabled ? onTap : null;

    final button = Opacity(
      opacity: enabled ? 1 : 0.38,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: effectiveOnTap,
        child: Container(
          width: 62.w,
          margin: EdgeInsets.symmetric(horizontal: 2.w),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  color: background,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  color: foreground,
                  size: compact ? 22.sp : 26.sp,
                ),
              ),
              SizedBox(height: 4.h),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 10.sp,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final hint = disabledHint;
    if (hint == null || enabled) return button;
    return Tooltip(message: hint, child: button);
  }
}
