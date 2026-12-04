import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:openim_common/openim_common.dart';
import 'package:vibration/vibration.dart';

/// Plays the incoming-call ringtone and drives the vibration pattern.
///
/// Abstracted so widget/unit tests can inject a fake and never touch platform
/// channels. Production uses [SystemRtcCallRinger].
abstract class RtcCallRinger {
  Future<void> start({required bool video});
  Future<void> stop();
}

/// Loops `openim_common/assets/audio/live_ring.wav` and vibrates while the
/// call is ringing. Failures are non-fatal: a silent device still shows the
/// overlay and can accept/reject.
class SystemRtcCallRinger implements RtcCallRinger {
  SystemRtcCallRinger({AudioPlayer? player})
      : _player = player ?? AudioPlayer();

  final AudioPlayer _player;
  AudioSession? _session;
  bool _running = false;

  @override
  Future<void> start({required bool video}) async {
    if (_running) return;
    _running = true;

    try {
      _session ??= await AudioSession.instance;
      await _session!.configure(const AudioSessionConfiguration.speech());
      await _session!.setActive(true);
    } catch (e) {
      Logger.print('RTC ringtone audio session failed: $e');
    }

    try {
      await _player.setAsset('assets/audio/live_ring.wav',
          package: 'openim_common');
      await _player.setLoopMode(LoopMode.one);
      await _player.setVolume(1.0);
      unawaited(_player.play());
    } catch (e) {
      Logger.print('RTC ringtone playback failed: $e');
    }

    try {
      if (await Vibration.hasVibrator()) {
        // Wait, vibrate, pause, repeat until stop().
        Vibration.vibrate(pattern: const [0, 800, 600], repeat: 0);
      }
    } catch (e) {
      Logger.print('RTC ringtone vibration failed: $e');
    }
  }

  @override
  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    try {
      await _player.stop();
    } catch (e) {
      Logger.print('RTC ringtone stop failed: $e');
    }
    try {
      await Vibration.cancel();
    } catch (e) {
      Logger.print('RTC ringtone vibration cancel failed: $e');
    }
    try {
      await _session?.setActive(false);
    } catch (e) {
      Logger.print('RTC ringtone audio session deactivate failed: $e');
    }
  }
}

/// Test/no-op implementation that records calls.
class SilentRtcCallRinger implements RtcCallRinger {
  int startCalls = 0;
  int stopCalls = 0;
  bool? lastVideo;

  @override
  Future<void> start({required bool video}) async {
    startCalls++;
    lastVideo = video;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }
}
