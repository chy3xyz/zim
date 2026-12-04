import 'dart:typed_data';

import 'media_file_stub.dart' if (dart.library.io) 'media_file_io.dart' as impl;

/// Reads a local file into memory for upload.
///
/// Uses a conditional import so the SDK keeps compiling for Web (where there
/// is no filesystem access); the web stub throws [UnsupportedError].
Future<Uint8List> readMediaFileBytes(String path) =>
    impl.readMediaFileBytes(path);

/// Whether a local file exists (always `false` on platforms without `dart:io`).
Future<bool> mediaFileExists(String path) => impl.mediaFileExists(path);
