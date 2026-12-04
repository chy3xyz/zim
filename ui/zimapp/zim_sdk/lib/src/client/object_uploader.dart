import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../enum/sdk_error_code.dart';
import 'http_client.dart';
import 'image_size.dart';
import 'media_file.dart';

/// Result of a client-side object storage upload.
class ZimUploadResult {
  const ZimUploadResult({
    required this.url,
    required this.objectKey,
    required this.contentType,
    required this.size,
    this.width,
    this.height,
  });

  /// URL stored in the message `content` so receivers can render the media.
  ///
  /// The zim backend only exposes presigned URLs (`/object/access_url`), so
  /// this is a time limited GET URL (7 days by default). Refresh it through
  /// [objectKey] if a message outlives the signature.
  final String url;

  /// Key inside the bucket (`msg/<yyyy-MM-dd>/<uuid>.<ext>`).
  final String objectKey;

  final String contentType;
  final int size;

  /// Pixel size, only set for image payloads the SDK could parse.
  final int? width;
  final int? height;
}

/// HTTP surface used by [ZimObjectUploader].
///
/// Abstracted so the upload protocol (sign → PUT → access URL) can be unit
/// tested with a fake transport when a real S3/RustFS instance is unavailable.
abstract class ZimUploadTransport {
  /// `POST /object/auth_sign` — returns the presigned URL.
  Future<String> authSign({
    required String objectKey,
    required String method,
    required int expirySeconds,
    String? name,
    String? contentType,
  });

  /// HTTP PUT of the raw bytes to [url] (the presigned URL).
  Future<void> put({
    required String url,
    required Uint8List bytes,
    required String contentType,
    void Function(int sent, int total)? onProgress,
  });

  /// `POST /object/access_url` — returns a presigned GET URL.
  Future<String> accessUrl({
    required String objectKey,
    required int expirySeconds,
  });
}

/// Talks to the zim gateway for signing and to the object storage for PUT.
///
/// Signing uses the shared [ZimHttpClient] (it must carry the logged-in IM
/// token); the PUT uses a private [Dio] so the IM token is never leaked to the
/// storage host and the JSON interceptors/retries do not apply.
class ZimHttpUploadTransport implements ZimUploadTransport {
  ZimHttpUploadTransport({Dio? putClient}) : _putClient = putClient ?? Dio();

  final Dio _putClient;

  static const _connectTimeout = Duration(seconds: 15);
  static const _putTimeout = Duration(minutes: 5);

  @override
  Future<String> authSign({
    required String objectKey,
    required String method,
    required int expirySeconds,
    String? name,
    String? contentType,
  }) async {
    final resp = await httpClient.postRaw('/object/auth_sign', data: {
      'objectKey': objectKey,
      'method': method,
      'expirySeconds': expirySeconds,
      // The zig gateway ignores unknown fields today; sending them keeps the
      // request compatible with OpenIM's chat API (`name`/`contentType`).
      if (name != null) 'name': name,
      if (contentType != null) 'contentType': contentType,
    });
    final url = _extractUrl(resp);
    if (url == null || url.isEmpty) {
      throw ZimSdkException(
          SDKErrorCode.serverInternalError, 'auth_sign returned no url');
    }
    return url;
  }

  @override
  Future<void> put({
    required String url,
    required Uint8List bytes,
    required String contentType,
    void Function(int sent, int total)? onProgress,
  }) async {
    await _putClient.put<void>(
      url,
      data: bytes, // Uint8List is sent raw (no transformer, no JSON encoding).
      options: Options(
        contentType: contentType,
        headers: {'Content-Length': bytes.length},
        connectTimeout: _connectTimeout,
        receiveTimeout: _putTimeout,
        sendTimeout: _putTimeout,
      ),
      onSendProgress: onProgress,
    );
  }

  @override
  Future<String> accessUrl({
    required String objectKey,
    required int expirySeconds,
  }) async {
    final resp = await httpClient.postRaw('/object/access_url', data: {
      'objectKey': objectKey,
      'expirySeconds': expirySeconds,
    });
    final url = _extractUrl(resp);
    if (url == null || url.isEmpty) {
      throw ZimSdkException(
          SDKErrorCode.serverInternalError, 'access_url returned no url');
    }
    return url;
  }

  String? _extractUrl(Map<String, dynamic> envelope) {
    final data = envelope['data'];
    if (data is Map) {
      final url = data['url'];
      if (url is String) return url;
    }
    final url = envelope['url'];
    return url is String ? url : null;
  }
}

/// Uploads local files to the object storage backing the zim server.
///
/// Protocol (mirrors the Go OpenIM SDK `uploadFile`):
/// 1. `POST /object/auth_sign` with the object key → presigned **PUT** URL;
/// 2. HTTP PUT the raw bytes to that URL;
/// 3. `POST /object/access_url` → presigned **GET** URL stored in the message.
class ZimObjectUploader {
  ZimObjectUploader({
    ZimUploadTransport? transport,
    DateTime Function()? clock,
    String Function()? uuidGenerator,
  })  : _transport = transport ?? ZimHttpUploadTransport(),
        _clock = clock ?? DateTime.now,
        _uuid = uuidGenerator ?? const Uuid().v4;

  final ZimUploadTransport _transport;
  final DateTime Function() _clock;
  final String Function() _uuid;

  /// How long the presigned PUT URL stays valid.
  static const int defaultSignExpirySeconds = 3600;

  /// How long the stored GET URL stays valid (7 days, the SigV4 maximum).
  static const int defaultAccessExpirySeconds = 7 * 24 * 3600;

  /// Uploads [filePath] and returns the remote URL plus metadata.
  ///
  /// Throws [ZimSdkException] with [SDKErrorCode.uploadFileNotExist] when the
  /// local file is gone, and rethrows transport errors (Dio/`ZimSdkException`)
  /// so callers can surface a retry.
  Future<ZimUploadResult> uploadFile({
    required String filePath,
    String? fileName,
    String? contentType,
    int signExpirySeconds = defaultSignExpirySeconds,
    int accessExpirySeconds = defaultAccessExpirySeconds,
    void Function(int sent, int total)? onProgress,
  }) async {
    final Uint8List bytes;
    try {
      bytes = await readMediaFileBytes(filePath);
    } on Exception catch (e) {
      throw ZimSdkException(SDKErrorCode.uploadFileNotExist, '$filePath ($e)');
    }
    if (bytes.isEmpty) {
      throw ZimSdkException(
          SDKErrorCode.uploadFileNotExist, '$filePath is empty');
    }

    final name =
        fileName == null || fileName.isEmpty ? p.basename(filePath) : fileName;
    final type = contentType ?? contentTypeForFileName(name);
    final objectKey =
        buildObjectKey(fileName: name, now: _clock(), uuid: _uuid());

    onProgress?.call(0, bytes.length);
    final signedUrl = await _transport.authSign(
      objectKey: objectKey,
      method: 'PUT',
      expirySeconds: signExpirySeconds,
      name: name,
      contentType: type,
    );
    await _transport.put(
      url: signedUrl,
      bytes: bytes,
      contentType: type,
      onProgress: onProgress,
    );

    String url;
    try {
      url = await _transport.accessUrl(
        objectKey: objectKey,
        expirySeconds: accessExpirySeconds,
      );
    } on Exception {
      // The bytes are already stored; fall back to the public object form of
      // the signed URL (works when the bucket grants anonymous read).
      url = publicUrlFromSignedUrl(signedUrl);
    }

    final size = readImageSize(bytes);
    return ZimUploadResult(
      url: url,
      objectKey: objectKey,
      contentType: type,
      size: bytes.length,
      width: size?.width,
      height: size?.height,
    );
  }

  /// Builds the bucket key: `msg/<yyyy-MM-dd>/<uuid><ext>`.
  ///
  /// The original file name is never used verbatim (avoids path traversal and
  /// signature-breaking characters); only a sanitized extension is kept.
  static String buildObjectKey({
    required String fileName,
    required DateTime now,
    required String uuid,
  }) {
    final date = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    return 'msg/$date/$uuid${sanitizedExtension(fileName)}';
  }

  /// Returns `.png`, `.jpeg`, ... or an empty string when there is no usable
  /// extension. Only `[a-z0-9]` characters survive, capped at 8 chars.
  static String sanitizedExtension(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return '';
    final raw = fileName.substring(dot + 1).toLowerCase();
    final buffer = StringBuffer();
    for (final code in raw.codeUnits) {
      final isDigit = code >= 0x30 && code <= 0x39;
      final isLower = code >= 0x61 && code <= 0x7A;
      if (isDigit || isLower) {
        buffer.writeCharCode(code);
        if (buffer.length == 8) break;
      }
    }
    return buffer.isEmpty ? '' : '.$buffer';
  }

  /// Strips the SigV4 query string, yielding the canonical object URL.
  static String publicUrlFromSignedUrl(String signedUrl) {
    final query = signedUrl.indexOf('?');
    return query < 0 ? signedUrl : signedUrl.substring(0, query);
  }

  /// Maps a file name to a MIME type (media types first, generic fallback).
  static String contentTypeForFileName(String fileName) {
    final ext = sanitizedExtension(fileName);
    return _contentTypes[ext] ?? 'application/octet-stream';
  }

  static const _contentTypes = <String, String>{
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.gif': 'image/gif',
    '.webp': 'image/webp',
    '.bmp': 'image/bmp',
    '.heic': 'image/heic',
    '.heif': 'image/heif',
    '.mp4': 'video/mp4',
    '.m4v': 'video/x-m4v',
    '.mov': 'video/quicktime',
    '.webm': 'video/webm',
    '.avi': 'video/x-msvideo',
    '.mkv': 'video/x-matroska',
    '.mp3': 'audio/mpeg',
    '.m4a': 'audio/mp4',
    '.aac': 'audio/aac',
    '.wav': 'audio/wav',
    '.amr': 'audio/amr',
    '.ogg': 'audio/ogg',
    '.opus': 'audio/opus',
    '.pdf': 'application/pdf',
    '.txt': 'text/plain',
    '.json': 'application/json',
    '.zip': 'application/zip',
    '.doc': 'application/msword',
    '.docx':
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    '.xls': 'application/vnd.ms-excel',
    '.xlsx':
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    '.ppt': 'application/vnd.ms-powerpoint',
    '.pptx':
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    '.apk': 'application/vnd.android.package-archive',
  };

  /// Encodes the value returned by `IMManager.uploadFile`.
  ///
  /// The OpenIM Flutter API returns a JSON **string** (`{"url": "..."}`), and
  /// existing app code does `jsonDecode(result)['url']`.
  static String encodeUploadResult(ZimUploadResult result) => jsonEncode({
        'url': result.url,
        'objectKey': result.objectKey,
        'contentType': result.contentType,
        'size': result.size,
        if (result.width != null) 'width': result.width,
        if (result.height != null) 'height': result.height,
      });
}
