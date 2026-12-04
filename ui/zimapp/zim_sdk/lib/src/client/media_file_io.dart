import 'dart:io';
import 'dart:typed_data';

/// Native / VM implementation backed by `dart:io`.
Future<Uint8List> readMediaFileBytes(String path) async {
  final file = File(path);
  if (!await file.exists()) {
    throw FileSystemException('file not found', path);
  }
  return file.readAsBytes();
}

Future<bool> mediaFileExists(String path) async => File(path).exists();
