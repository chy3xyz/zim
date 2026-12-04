import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

/// One video/avatar tile in the meeting grid.
///
/// The video surface is injected as a [Widget] so the tile stays independent
/// of the media SDK (`livekit_client`) and is reusable in fake-service tests.
class ParticipantTile extends StatelessWidget {
  const ParticipantTile({
    super.key,
    required this.name,
    this.video,
    this.isCameraOn = false,
    this.isMicOn = true,
    this.isSpeaking = false,
    this.isLocal = false,
    this.isHost = false,
    this.screenShare = false,
    this.showName = true,
    this.onTap,
  });

  final String name;
  final Widget? video;
  final bool isCameraOn;
  final bool isMicOn;
  final bool isSpeaking;
  final bool isLocal;
  final bool isHost;
  final bool screenShare;
  final bool showName;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final showVideo = isCameraOn && video != null;
    final borderColor = isSpeaking
        ? const Color(0xFF18E875)
        : (showVideo ? Colors.transparent : const Color(0xFF2A2D34));

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          color: const Color(0xFF1B1D23),
          borderRadius: BorderRadius.circular(10.r),
          border: Border.all(color: borderColor, width: isSpeaking ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (showVideo)
              video!
            else
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircleAvatar(
                      radius: screenShare ? 30.r : 26.r,
                      backgroundColor: _avatarColor(name),
                      child: Text(
                        _initial(name),
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: (screenShare ? 24 : 20).sp,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (screenShare) ...[
                      SizedBox(height: 10.h),
                      Text(
                        '屏幕共享',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12.sp,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            // Bottom label / status overlay.
            if (showName)
              Positioned(
                left: 8.w,
                right: 8.w,
                bottom: 8.h,
                child: Row(
                  children: [
                    if (!isMicOn)
                      Padding(
                        padding: EdgeInsets.only(right: 4.w),
                        child: Icon(
                          Icons.mic_off_rounded,
                          color: const Color(0xFFFF5A5F),
                          size: 15.sp,
                        ),
                      ),
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12.sp,
                          fontWeight: FontWeight.w500,
                          shadows: const [
                            Shadow(color: Colors.black54, blurRadius: 4),
                          ],
                        ),
                      ),
                    ),
                    if (isHost)
                      Container(
                        margin: EdgeInsets.only(left: 4.w),
                        padding: EdgeInsets.symmetric(
                          horizontal: 4.w,
                          vertical: 1.h,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFB020),
                          borderRadius: BorderRadius.circular(3.r),
                        ),
                        child: Text(
                          '主持人',
                          style: TextStyle(
                            color: Colors.black,
                            fontSize: 9.sp,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (isLocal)
                      Padding(
                        padding: EdgeInsets.only(left: 4.w),
                        child: Text(
                          '我',
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 10.sp,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (!showVideo && !screenShare)
              Positioned(
                top: 8.h,
                right: 8.w,
                child: Icon(
                  isMicOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                  color: isMicOn ? Colors.white54 : const Color(0xFFFF5A5F),
                  size: 16.sp,
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _initial(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '?';
    return trimmed.substring(0, 1).toUpperCase();
  }

  static Color _avatarColor(String seed) {
    const colors = [
      Color(0xFF3D5AFE),
      Color(0xFF7B1FA2),
      Color(0xFF00897B),
      Color(0xFFEF6C00),
      Color(0xFF5D4037),
      Color(0xFF0277BD),
      Color(0xFFC2185B),
      Color(0xFF388E3C),
    ];
    if (seed.isEmpty) return colors.first;
    final hash = seed.codeUnits.fold<int>(0, (acc, code) => acc + code);
    return colors[hash % colors.length];
  }
}
