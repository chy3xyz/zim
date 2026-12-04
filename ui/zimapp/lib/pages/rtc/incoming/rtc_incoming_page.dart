import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';

import 'rtc_incoming_call.dart';
import 'rtc_incoming_service.dart';

/// Full-screen incoming call ring overlay.
///
/// The global [RtcIncomingCallService] navigates here when an `rtc_invite`
/// signal arrives; the page renders the service's [current] invite so the
/// same route can be reused for every call.
class RtcIncomingPage extends StatelessWidget {
  RtcIncomingPage({super.key, RtcIncomingCallService? service})
      : service = service ?? Get.find<RtcIncomingCallService>();

  final RtcIncomingCallService service;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(service.reject());
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0B1524),
        body: Obx(() {
          final call = service.current.value;
          if (call == null) {
            return const SizedBox.shrink();
          }
          return _IncomingCallBody(
            call: call,
            busy: service.busy.value,
            onAccept: service.accept,
            onReject: service.reject,
          );
        }),
      ),
    );
  }
}

class _IncomingCallBody extends StatelessWidget {
  const _IncomingCallBody({
    required this.call,
    required this.busy,
    required this.onAccept,
    required this.onReject,
  });

  final RtcIncomingCall call;
  final bool busy;
  final Future<void> Function() onAccept;
  final Future<void> Function() onReject;

  @override
  Widget build(BuildContext context) {
    final kind = call.isVideo ? '视频通话' : '语音通话';
    final subtitle = call.meetingName.trim().isNotEmpty &&
            call.meetingName.trim() != call.displayName
        ? call.meetingName
        : '邀请你加入$kind';

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF0B1524),
            Color(0xFF13263D),
            Color(0xFF0B1524),
          ],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            // Caller identity
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: 14.w,
                      vertical: 6.h,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(20.r),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          call.isVideo
                              ? Icons.videocam_rounded
                              : Icons.call_rounded,
                          color: const Color(0xFF6EE7B7),
                          size: 16.sp,
                        ),
                        SizedBox(width: 6.w),
                        '$kind邀请'.toText
                          ..style = const TextStyle(
                            color: Color(0xFF9FB3C8),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                      ],
                    ),
                  ),
                  SizedBox(height: 34.h),
                  Container(
                    padding: EdgeInsets.all(5.w),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFF6EE7B7).withValues(alpha: 0.55),
                        width: 2,
                      ),
                    ),
                    child: AvatarView(
                      key: const ValueKey('rtc-incoming-avatar'),
                      url: call.callerFaceURL,
                      text: call.displayName,
                      width: 112.w,
                      height: 112.w,
                      isCircle: true,
                    ),
                  ),
                  SizedBox(height: 26.h),
                  call.displayName.toText
                    ..style = const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w600,
                    )
                    ..maxLines = 1
                    ..overflow = TextOverflow.ellipsis,
                  SizedBox(height: 10.h),
                  subtitle.toText
                    ..style = const TextStyle(
                      color: Color(0xFF9FB3C8),
                      fontSize: 15,
                    )
                    ..maxLines = 2
                    ..textAlign = TextAlign.center,
                  if (call.callerUserID.isNotEmpty) ...[
                    SizedBox(height: 8.h),
                    'ID: ${call.callerUserID}'.toText
                      ..style = const TextStyle(
                        color: Color(0xFF6B7E93),
                        fontSize: 12,
                      ),
                  ],
                ],
              ),
            ),

            // Accept / reject
            Padding(
              padding: EdgeInsets.only(bottom: 48.h),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _CallAction(
                    key: const ValueKey('rtc-incoming-reject'),
                    icon: Icons.call_end_rounded,
                    label: '拒绝',
                    color: const Color(0xFFEF4444),
                    onTap: busy ? null : () => unawaited(onReject()),
                  ),
                  _CallAction(
                    key: const ValueKey('rtc-incoming-accept'),
                    icon: call.isVideo
                        ? Icons.videocam_rounded
                        : Icons.call_rounded,
                    label: '接听',
                    color: const Color(0xFF22C55E),
                    busy: busy,
                    onTap: busy ? null : () => unawaited(onAccept()),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.only(bottom: 18.h),
              child: '超时将自动拒绝'.toText
                ..style = const TextStyle(
                  color: Color(0xFF5B6B7D),
                  fontSize: 12,
                ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CallAction extends StatelessWidget {
  const _CallAction({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: color,
          shape: const CircleBorder(),
          elevation: onTap == null ? 0 : 8,
          shadowColor: color.withValues(alpha: 0.45),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 72.w,
              height: 72.w,
              child: busy
                  ? Padding(
                      padding: EdgeInsets.all(20.w),
                      child: const CircularProgressIndicator(
                        strokeWidth: 2.5,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    )
                  : Icon(icon, color: Colors.white, size: 30.sp),
            ),
          ),
        ),
        SizedBox(height: 10.h),
        label.toText
          ..style = const TextStyle(
            color: Color(0xFFD7E1EC),
            fontSize: 14,
          ),
      ],
    );
  }
}
