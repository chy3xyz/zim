import 'package:path/path.dart' as p;

import '../enum/message_type.dart';
import '../models/message.dart';
import 'object_uploader.dart';

/// Uploads the local files referenced by a media [Message] and fills in the
/// remote URL fields of its element.
///
/// The OpenIM message lifecycle is: create a message from a local path, then
/// send it. The server only understands remote URLs, so this helper performs
/// the upload at send time (or right after `create*FromFullPath`) and rewrites
/// the element:
///
/// * picture → `sourcePicture` / `bigPicture` / `snapshotPicture`
/// * video   → `videoUrl` + `snapshotUrl` (+ snapshot dimensions)
/// * file    → `sourceUrl` + `fileName` + `fileSize`
/// * voice   → `sourceUrl` + `dataSize`
///
/// A message that already carries a remote URL is left untouched, which makes
/// the call idempotent (create-then-send uploads only once).
class MediaMessageUploader {
  MediaMessageUploader({ZimObjectUploader? uploader})
      : uploader = uploader ?? ZimObjectUploader();

  final ZimObjectUploader uploader;

  Future<Message> hydrate(Message message) async {
    switch (message.contentType) {
      case MessageType.picture:
        await _fillPicture(message);
      case MessageType.video:
        await _fillVideo(message);
      case MessageType.file:
        await _fillFile(message);
      case MessageType.voice:
        await _fillSound(message);
    }
    return message;
  }

  Future<void> _fillPicture(Message message) async {
    final element = message.pictureElem;
    if (element == null) return;
    // Only `sourcePicture` is authoritative for "already uploaded" — pulled
    // history may only carry the snapshot.
    if (_isRemote(element.sourcePicture?.url)) return;
    final path = element.sourcePath;
    if (!_isLocalPath(path)) return;

    final result = await uploader.uploadFile(
      filePath: path!,
      fileName: p.basename(path),
      contentType: element.sourcePicture?.type,
    );
    final info = PictureInfo(
      uuid: result.objectKey,
      type: result.contentType,
      size: result.size,
      width: result.width,
      height: result.height,
      url: result.url,
    );
    element.sourcePicture = info;
    // No server-side thumbnail pipeline: the same object backs all three
    // variants, which is what the chat views render (bigPicture for the
    // bubble, snapshotPicture for lists / received messages).
    element.bigPicture = PictureInfo(
      uuid: info.uuid,
      type: info.type,
      size: info.size,
      width: info.width,
      height: info.height,
      url: info.url,
    );
    element.snapshotPicture = PictureInfo(
      uuid: info.uuid,
      type: info.type,
      size: info.size,
      width: info.width,
      height: info.height,
      url: info.url,
    );
  }

  Future<void> _fillVideo(Message message) async {
    final element = message.videoElem;
    if (element == null) return;

    final videoPath = element.videoPath;
    if (!_isRemote(element.videoUrl) && _isLocalPath(videoPath)) {
      final result = await uploader.uploadFile(
        filePath: videoPath!,
        fileName: p.basename(videoPath),
        contentType: element.videoType,
      );
      element.videoUUID ??= result.objectKey;
      element.videoUrl = result.url;
      element.videoType ??= result.contentType;
      element.videoSize ??= result.size;
    }

    final snapshotPath = element.snapshotPath;
    if (!_isRemote(element.snapshotUrl) && _isLocalPath(snapshotPath)) {
      try {
        final result = await uploader.uploadFile(
          filePath: snapshotPath!,
          fileName: p.basename(snapshotPath),
        );
        element.snapshotUUID ??= result.objectKey;
        element.snapshotUrl = result.url;
        element.snapshotSize ??= result.size;
        element.snapshotWidth ??= result.width;
        element.snapshotHeight ??= result.height;
      } on Exception {
        // A missing/failed thumbnail must not block the video itself.
      }
    }
  }

  Future<void> _fillFile(Message message) async {
    final element = message.fileElem;
    if (element == null) return;
    if (_isRemote(element.sourceUrl)) return;
    final path = element.filePath;
    if (!_isLocalPath(path)) return;

    final name = (element.fileName == null || element.fileName!.isEmpty)
        ? p.basename(path!)
        : element.fileName!;
    final result = await uploader.uploadFile(
      filePath: path!,
      fileName: name,
      contentType: null,
    );
    element.uuid ??= result.objectKey;
    element.sourceUrl = result.url;
    element.fileName = name;
    element.fileSize ??= result.size;
  }

  Future<void> _fillSound(Message message) async {
    final element = message.soundElem;
    if (element == null) return;
    if (_isRemote(element.sourceUrl)) return;
    final path = element.soundPath;
    if (!_isLocalPath(path)) return;

    final result = await uploader.uploadFile(
      filePath: path!,
      fileName: p.basename(path),
    );
    element.uuid ??= result.objectKey;
    element.sourceUrl = result.url;
    element.dataSize ??= result.size;
  }

  static bool _isRemote(String? value) {
    if (value == null || value.isEmpty) return false;
    return value.startsWith('http://') ||
        value.startsWith('https://') ||
        value.startsWith('data:') ||
        value.startsWith('//');
  }

  static bool _isLocalPath(String? value) =>
      value != null && value.isNotEmpty && !_isRemote(value);
}
