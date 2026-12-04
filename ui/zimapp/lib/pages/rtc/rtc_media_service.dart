import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

/// Thin media-plane abstraction used by the RTC page.
///
/// The rest of the app (controller + widgets) only talks to this interface so
/// the UI can be exercised with a fake service in widget/unit tests and the
/// SFU client can be swapped without touching the meeting lifecycle code.
///
/// The production implementation is [LiveKitRtcMediaService] (LiveKit is the
/// SFU the zim backend mints tokens for, see `docs/rtc-media-plan.md`).
enum RtcConnectionState {
  idle,
  connecting,
  connected,
  reconnecting,
  disconnected,
  failed,
}

/// Opaque handle to a video track (camera or screen share).
///
/// Kept intentionally free of LiveKit types so widgets/tests never depend on
/// the SFU package. Rendering goes through [RtcMediaService.buildVideoView].
abstract class RtcTrackRef {
  const RtcTrackRef();

  String get id;
}

class RtcParticipantMedia {
  final String identity;
  final String name;
  final RtcTrackRef? cameraTrack;
  final RtcTrackRef? screenTrack;
  final bool micEnabled;
  final bool cameraEnabled;
  final bool isSpeaking;
  final bool isLocal;

  const RtcParticipantMedia({
    required this.identity,
    required this.name,
    this.cameraTrack,
    this.screenTrack,
    this.micEnabled = true,
    this.cameraEnabled = false,
    this.isSpeaking = false,
    this.isLocal = false,
  });

  bool get isScreenSharing => screenTrack != null;

  RtcParticipantMedia copyWith({
    String? name,
    RtcTrackRef? cameraTrack,
    RtcTrackRef? screenTrack,
    bool? micEnabled,
    bool? cameraEnabled,
    bool? isSpeaking,
    bool clearCameraTrack = false,
    bool clearScreenTrack = false,
  }) =>
      RtcParticipantMedia(
        identity: identity,
        name: name ?? this.name,
        cameraTrack:
            clearCameraTrack ? null : (cameraTrack ?? this.cameraTrack),
        screenTrack:
            clearScreenTrack ? null : (screenTrack ?? this.screenTrack),
        micEnabled: micEnabled ?? this.micEnabled,
        cameraEnabled: cameraEnabled ?? this.cameraEnabled,
        isSpeaking: isSpeaking ?? this.isSpeaking,
        isLocal: isLocal,
      );
}

class RtcMediaException implements Exception {
  final String message;

  const RtcMediaException(this.message);

  @override
  String toString() => message;
}

abstract class RtcMediaService {
  ValueListenable<RtcConnectionState> get connectionState;

  /// Remote participants only (the local participant has its own notifier).
  ValueListenable<List<RtcParticipantMedia>> get participants;

  ValueListenable<RtcParticipantMedia?> get localParticipant;

  /// Renders a track returned by this service. Returns a placeholder when the
  /// track is null or not renderable by the active implementation.
  Widget buildVideoView(
    RtcTrackRef? track, {
    bool mirror = false,
    BoxFit fit = BoxFit.cover,
  });

  Future<void> connect({
    required String url,
    required String token,
    required bool audio,
    required bool video,
  });

  Future<void> disconnect();

  Future<void> setMicrophoneEnabled(bool enabled);

  Future<void> setCameraEnabled(bool enabled);

  Future<void> switchCamera();

  Future<void> setScreenShareEnabled(bool enabled);

  Future<void> dispose();
}

/// Production implementation backed by `livekit_client`.
class LiveKitRtcMediaService implements RtcMediaService {
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _listener;

  final _connection = ValueNotifier<RtcConnectionState>(
    RtcConnectionState.idle,
  );
  final _participants = ValueNotifier<List<RtcParticipantMedia>>(const []);
  final _local = ValueNotifier<RtcParticipantMedia?>(null);

  bool _micEnabled = false;
  bool _cameraEnabled = false;
  lk.CameraPosition _cameraPosition = lk.CameraPosition.front;

  @override
  ValueListenable<RtcConnectionState> get connectionState => _connection;

  @override
  ValueListenable<List<RtcParticipantMedia>> get participants => _participants;

  @override
  ValueListenable<RtcParticipantMedia?> get localParticipant => _local;

  @override
  Widget buildVideoView(
    RtcTrackRef? track, {
    bool mirror = false,
    BoxFit fit = BoxFit.cover,
  }) {
    if (track is! LiveKitTrackRef) return const SizedBox.shrink();
    return lk.VideoTrackRenderer(
      track.track,
      fit:
          fit == BoxFit.cover ? lk.VideoViewFit.cover : lk.VideoViewFit.contain,
      mirrorMode:
          mirror ? lk.VideoViewMirrorMode.mirror : lk.VideoViewMirrorMode.off,
    );
  }

  @override
  Future<void> connect({
    required String url,
    required String token,
    required bool audio,
    required bool video,
  }) async {
    await _teardownRoom();
    _connection.value = RtcConnectionState.connecting;

    final room = lk.Room(
      roomOptions: const lk.RoomOptions(
        adaptiveStream: true,
        dynacast: true,
      ),
    );
    _room = room;
    _listener = room.createListener()..listen((_) => _rebuild());

    try {
      await room.connect(url, token);
    } catch (e) {
      _connection.value = RtcConnectionState.failed;
      await _teardownRoom();
      throw RtcMediaException('无法连接媒体服务器：$e');
    }

    try {
      if (audio) {
        await room.localParticipant?.setMicrophoneEnabled(true);
        _micEnabled = true;
      }
      if (video) {
        await room.localParticipant?.setCameraEnabled(true);
        _cameraEnabled = true;
      }
    } catch (e) {
      // Keep the room connected: a denied/busy device must not tear down the
      // call, receiving audio/video still works.
      _connection.value = RtcConnectionState.connected;
      _rebuild();
      throw RtcMediaException('无法启用摄像头或麦克风：$e');
    }

    _connection.value = RtcConnectionState.connected;
    _rebuild();

    _listener
      ?..on<lk.RoomReconnectingEvent>(
        (_) => _connection.value = RtcConnectionState.reconnecting,
      )
      ..on<lk.RoomReconnectedEvent>(
        (_) => _connection.value = RtcConnectionState.connected,
      )
      ..on<lk.RoomDisconnectedEvent>((_) {
        _connection.value = RtcConnectionState.disconnected;
      });
  }

  @override
  Future<void> disconnect() async {
    await _teardownRoom();
    _connection.value = RtcConnectionState.disconnected;
  }

  @override
  Future<void> setMicrophoneEnabled(bool enabled) async {
    final participant = _room?.localParticipant;
    if (participant == null) return;
    try {
      await participant.setMicrophoneEnabled(enabled);
      _micEnabled = enabled;
      _rebuild();
    } catch (e) {
      throw RtcMediaException('切换麦克风失败：$e');
    }
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    final participant = _room?.localParticipant;
    if (participant == null) return;
    try {
      await participant.setCameraEnabled(enabled);
      _cameraEnabled = enabled;
      _rebuild();
    } catch (e) {
      throw RtcMediaException('切换摄像头失败：$e');
    }
  }

  @override
  Future<void> switchCamera() async {
    final participant = _room?.localParticipant;
    final publication =
        participant?.getTrackPublicationBySource(lk.TrackSource.camera);
    final track = publication?.track;
    if (track is! lk.LocalVideoTrack) {
      throw const RtcMediaException('摄像头未开启，无法切换');
    }
    _cameraPosition = _cameraPosition == lk.CameraPosition.front
        ? lk.CameraPosition.back
        : lk.CameraPosition.front;
    try {
      await track.setCameraPosition(_cameraPosition);
      _rebuild();
    } catch (e) {
      throw RtcMediaException('切换摄像头失败：$e');
    }
  }

  @override
  Future<void> setScreenShareEnabled(bool enabled) async {
    final participant = _room?.localParticipant;
    if (participant == null) {
      throw const RtcMediaException('尚未连接媒体服务器');
    }
    try {
      await participant.setScreenShareEnabled(enabled);
      _rebuild();
    } catch (e) {
      throw RtcMediaException('切换屏幕共享失败：$e');
    }
  }

  @override
  Future<void> dispose() async {
    await _teardownRoom();
    _connection.dispose();
    _participants.dispose();
    _local.dispose();
  }

  Future<void> _teardownRoom() async {
    final listener = _listener;
    _listener = null;
    if (listener != null) {
      await listener.cancelAll();
      await listener.dispose();
    }
    final room = _room;
    _room = null;
    _micEnabled = false;
    _cameraEnabled = false;
    _participants.value = const [];
    _local.value = null;
    if (room != null) {
      try {
        await room.disconnect();
      } catch (_) {}
      try {
        await room.dispose();
      } catch (_) {}
    }
  }

  void _rebuild() {
    final room = _room;
    if (room == null) {
      _participants.value = const [];
      _local.value = null;
      return;
    }

    final speaking = room.activeSpeakers.map((e) => e.identity).toSet();
    final remote = <RtcParticipantMedia>[];
    for (final participant in room.remoteParticipants.values) {
      RtcTrackRef? camera;
      RtcTrackRef? screen;
      var cameraEnabled = false;
      for (final publication in participant.videoTrackPublications) {
        if (publication.source == lk.TrackSource.camera) {
          cameraEnabled = !publication.muted;
          if (cameraEnabled && publication.track != null) {
            camera = LiveKitTrackRef(publication.track!);
          }
        } else if (publication.source == lk.TrackSource.screenShareVideo) {
          if (!publication.muted && publication.track != null) {
            screen = LiveKitTrackRef(publication.track!);
          }
        }
      }
      remote.add(
        RtcParticipantMedia(
          identity: participant.identity,
          name: participant.name.isNotEmpty
              ? participant.name
              : participant.identity,
          cameraTrack: camera,
          screenTrack: screen,
          micEnabled: !participant.isMuted,
          cameraEnabled: cameraEnabled,
          isSpeaking: speaking.contains(participant.identity),
        ),
      );
    }
    remote.sort((a, b) {
      if (a.isSpeaking != b.isSpeaking) return a.isSpeaking ? -1 : 1;
      return a.identity.compareTo(b.identity);
    });
    _participants.value = remote;

    final local = room.localParticipant;
    if (local != null) {
      RtcTrackRef? camera;
      RtcTrackRef? screen;
      for (final publication in local.videoTrackPublications) {
        if (publication.source == lk.TrackSource.camera &&
            !publication.muted &&
            publication.track != null) {
          camera = LiveKitTrackRef(publication.track!);
        } else if (publication.source == lk.TrackSource.screenShareVideo &&
            !publication.muted &&
            publication.track != null) {
          screen = LiveKitTrackRef(publication.track!);
        }
      }
      _local.value = RtcParticipantMedia(
        identity: local.identity,
        name: local.name.isNotEmpty ? local.name : local.identity,
        cameraTrack: camera,
        screenTrack: screen,
        micEnabled: _micEnabled,
        cameraEnabled: _cameraEnabled,
        isSpeaking: speaking.contains(local.identity),
        isLocal: true,
      );
    } else {
      _local.value = null;
    }
  }
}

class LiveKitTrackRef extends RtcTrackRef {
  final lk.VideoTrack track;

  const LiveKitTrackRef(this.track);

  @override
  String get id => track.sid ?? track.mediaStreamTrack.id ?? '';
}

/// Factory kept separate so a future platform (web/no-SFU) implementation can
/// be selected without changing the controller.
class RtcMediaServiceFactory {
  const RtcMediaServiceFactory._();

  static RtcMediaService create() => LiveKitRtcMediaService();
}
