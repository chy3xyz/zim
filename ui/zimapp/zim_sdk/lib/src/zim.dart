import 'package:zim_sdk/src/client/method_channel.dart';
import 'package:zim_sdk/src/manager/im_manager.dart';

/// Entry point of the zim Flutter SDK.
///
/// ```dart
/// await Zim.iMManager.initSDK(...);
/// ```
class Zim {
  static const version = 'zim_sdk-0.1.0';

  static final _channel = ZimSdkMethodChannel();
  static final iMManager = IMManager(_channel);

  Zim._();
}
