import '../models/rtc_signal.dart';

/// Receives RTC signals (1004 `SignalResp` frames and `rtc_*` 2001
/// notifications) from the WebSocket.
///
/// Register with `OpenIM.iMManager.setRtcSignalListener(listener)`.
class OnRtcSignalListener {
  Function(RtcSignal signal)? onRtcSignal;

  OnRtcSignalListener({this.onRtcSignal});

  void rtcSignal(RtcSignal signal) {
    onRtcSignal?.call(signal);
  }
}
