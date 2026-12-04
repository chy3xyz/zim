import 'dart:typed_data';

/// Web / non-IO fallback: the browser build has no filesystem access.
Future<Uint8List> readMediaFileBytes(String path) async {
  throw UnsupportedError(
      'Local file upload is not supported on this platform: $path');
}

Future<bool> mediaFileExists(String path) async => false;
