import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zim_sdk/src/client/image_size.dart';
import 'package:zim_sdk/src/client/media_message_uploader.dart';
import 'package:zim_sdk/src/client/method_channel.dart';
import 'package:zim_sdk/zim_sdk.dart';

/// Unit tests for the client-side object storage upload path.
///
/// A real S3/RustFS instance is not required: [FakeUploadTransport] replaces
/// the HTTP layer and records the exact sign/PUT/access requests, so the
/// protocol (object key, content type, signed URL usage, fallback) is pinned
/// without network access. The final group spins up a loopback [HttpServer] to
/// exercise `sendMessageNotOss` (upload → POST /msg/send_msg) end to end.
void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('zim_media_test_');
  });

  tearDown(() async {
    httpClient.setToken(null);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('readImageSize', () {
    test('parses PNG width/height', () {
      final size = readImageSize(_pngBytes(96, 72));
      expect(size?.width, 96);
      expect(size?.height, 72);
    });

    test('parses GIF width/height', () {
      final bytes = BytesBuilder()
        ..add('GIF89a'.codeUnits)
        ..add([0x40, 0x01, 0x2C, 0x01]); // 320 x 300 little endian
      final size = readImageSize(bytes.toBytes());
      expect(size?.width, 320);
      expect(size?.height, 300);
    });

    test('parses JPEG SOF0 dimensions', () {
      final bytes = BytesBuilder()
        ..add([0xFF, 0xD8]) // SOI
        ..add([0xFF, 0xE0, 0x00, 0x10]) // APP0, length 16
        ..add(List<int>.filled(14, 0))
        ..add([0xFF, 0xC0, 0x00, 0x11, 0x08]) // SOF0, length 17, precision 8
        ..add([0x00, 0x48]) // height 72
        ..add([0x00, 0x60]) // width 96
        ..add(List<int>.filled(7, 0));
      final size = readImageSize(bytes.toBytes());
      expect(size?.width, 96);
      expect(size?.height, 72);
    });

    test('parses WebP VP8X canvas size', () {
      final bytes = BytesBuilder()
        ..add('RIFF'.codeUnits)
        ..add([0, 0, 0, 0])
        ..add('WEBP'.codeUnits)
        ..add('VP8X'.codeUnits)
        ..add([10, 0, 0, 0])
        ..add([0, 0, 0, 0]) // flags + reserved
        ..add([0x5F, 0x00, 0x00]) // width - 1 = 95
        ..add([0x47, 0x00, 0x00]) // height - 1 = 71
        ..add([0, 0, 0, 0]);
      final size = readImageSize(bytes.toBytes());
      expect(size?.width, 96);
      expect(size?.height, 72);
    });

    test('returns null for unknown/truncated data', () {
      expect(readImageSize(Uint8List.fromList([1, 2, 3])), isNull);
      expect(
          readImageSize(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47])), isNull);
    });
  });

  group('ZimObjectUploader object keys', () {
    test('builds msg/<date>/<uuid><ext> with a sanitized extension', () {
      final key = ZimObjectUploader.buildObjectKey(
        fileName: '../../Evil Name.PNG',
        now: DateTime(2026, 12, 3),
        uuid: '11111111-2222-3333-4444-555555555555',
      );
      expect(key, 'msg/2026-12-03/11111111-2222-3333-4444-555555555555.png');
      expect(key.contains('..'), isFalse);
      expect(key.contains(' '), isFalse);
    });

    test('drops unusable extensions but keeps safe ones', () {
      expect(ZimObjectUploader.sanitizedExtension('noext'), '');
      expect(ZimObjectUploader.sanitizedExtension('a.'), '');
      expect(ZimObjectUploader.sanitizedExtension('a.JpEg'), '.jpeg');
      expect(ZimObjectUploader.sanitizedExtension('a.verylongextension'),
          '.verylong');
      expect(ZimObjectUploader.sanitizedExtension('a.pn g'), '.png');
    });

    test('maps common media types and falls back to octet-stream', () {
      expect(ZimObjectUploader.contentTypeForFileName('a.png'), 'image/png');
      expect(ZimObjectUploader.contentTypeForFileName('a.MP4'), 'video/mp4');
      expect(ZimObjectUploader.contentTypeForFileName('a.bin'),
          'application/octet-stream');
    });
  });

  group('ZimObjectUploader.uploadFile', () {
    test('signs a PUT, uploads the bytes and returns the access URL', () async {
      final file = File('${tempDir.path}/photo.png');
      final bytes = _pngBytes(120, 80);
      await file.writeAsBytes(bytes);

      final transport = FakeUploadTransport();
      final uploader = ZimObjectUploader(
        transport: transport,
        clock: () => DateTime(2026, 12, 3),
        uuidGenerator: () => 'uuid-1',
      );

      final result = await uploader.uploadFile(filePath: file.path);

      expect(transport.signs, hasLength(1));
      expect(transport.signs.single.method, 'PUT');
      expect(transport.signs.single.objectKey, 'msg/2026-12-03/uuid-1.png');
      expect(transport.signs.single.expirySeconds, 3600);
      expect(transport.signs.single.name, 'photo.png');
      expect(transport.signs.single.contentType, 'image/png');

      expect(transport.puts, hasLength(1));
      expect(transport.puts.single.url, transport.signedUrl);
      expect(transport.puts.single.contentType, 'image/png');
      expect(transport.puts.single.bytes, bytes);

      expect(transport.accessCalls,
          [('msg/2026-12-03/uuid-1.png', 7 * 24 * 3600)]);
      expect(result.url, transport.accessUrlValue);
      expect(result.objectKey, 'msg/2026-12-03/uuid-1.png');
      expect(result.contentType, 'image/png');
      expect(result.size, bytes.length);
      expect(result.width, 120);
      expect(result.height, 80);
    });

    test('large file uses multipart: part_size → initiate → parts → complete',
      () async {
    final total = 5 * 1024 * 1024 + 12345;
    final file = File('${tempDir.path}/big.bin');
    final bytes = Uint8List.fromList(List<int>.filled(total, 7));
    await file.writeAsBytes(bytes);

    final transport = FakeUploadTransport();
    final uploader = ZimObjectUploader(
      transport: transport,
      clock: () => DateTime(2026, 12, 3),
      uuidGenerator: () => 'uuid-big',
    );

    final result = await uploader.uploadFile(filePath: file.path);

    expect(transport.partSizeCalls, [total]);
    expect(transport.initiates, ['msg/2026-12-03/uuid-big.bin']);
    expect(transport.partSigns.map((s) => s.partNumber), [1, 2]);
    expect(transport.partSigns.every((s) => s.uploadID == 'upload-123'), isTrue);
    expect(transport.puts.map((p) => p.bytes.length),
        [5 * 1024 * 1024, 12345]);
    expect(transport.puts.first.bytes, bytes.sublist(0, 5 * 1024 * 1024));
    expect(transport.completes, hasLength(1));
    expect(transport.completes.single.uploadID, 'upload-123');
    expect(
      transport.completes.single.parts.map((p) => (p.partNumber, p.eTag)),
      [(1, '"fake-etag-1"'), (2, '"fake-etag-2"')],
    );
    expect(transport.aborts, isEmpty);
    // No single-PUT signing on the multipart path.
    expect(transport.signs, isEmpty);
    expect(result.size, total);
    expect(result.url, transport.accessUrlValue);
    expect(result.objectKey, 'msg/2026-12-03/uuid-big.bin');
  });

  test('part PUT failure aborts the multipart upload and rethrows', () async {
    final file = File('${tempDir.path}/big.bin');
    await file.writeAsBytes(List<int>.filled(5 * 1024 * 1024 + 10, 3));

    final transport = FakeUploadTransport()..failOnPartNumber = 2;
    final uploader = ZimObjectUploader(transport: transport);

    await expectLater(
      uploader.uploadFile(filePath: file.path),
      throwsA(predicate((e) => e.toString().contains('part put failed'))),
    );
    expect(transport.aborts, ['upload-123']);
    expect(transport.completes, isEmpty);
  });

  test('small file stays on the single PUT path (no multipart calls)',
      () async {
    final file = File('${tempDir.path}/small.txt');
    await file.writeAsBytes(List<int>.filled(1024, 1));
    final transport = FakeUploadTransport();
    final uploader = ZimObjectUploader(transport: transport);

    await uploader.uploadFile(filePath: file.path);

    expect(transport.partSizeCalls, isEmpty);
    expect(transport.initiates, isEmpty);
    expect(transport.partSigns, isEmpty);
    expect(transport.puts, hasLength(1));
    expect(transport.signs, hasLength(1));
  });

  test('localPartSize mirrors the server rule (5MiB floor, 10000 cap)', () {
    const mib = 1024 * 1024;
    expect(ZimObjectUploader.localPartSize(0), 5 * mib);
    expect(ZimObjectUploader.localPartSize(3 * mib), 5 * mib);
    expect(ZimObjectUploader.localPartSize(60 * 1024 * 1024 * 1024), 6442451);
  });

  test('honours an explicit content type and file name', () async {
      final file = File('${tempDir.path}/voice.dat');
      await file.writeAsBytes([1, 2, 3]);
      final transport = FakeUploadTransport();
      final uploader = ZimObjectUploader(transport: transport);

      await uploader.uploadFile(
        filePath: file.path,
        fileName: 'voice.amr',
        contentType: 'audio/amr',
      );

      expect(transport.signs.single.name, 'voice.amr');
      expect(transport.signs.single.contentType, 'audio/amr');
      expect(transport.puts.single.contentType, 'audio/amr');
    });

    test('falls back to the public object URL when access_url fails', () async {
      final file = File('${tempDir.path}/a.png');
      await file.writeAsBytes(_pngBytes(10, 10));
      final transport = FakeUploadTransport()..accessFails = true;
      final uploader = ZimObjectUploader(transport: transport);

      final result = await uploader.uploadFile(filePath: file.path);

      expect(result.url, 'http://storage.local/zim-files/msg/x.png');
      expect(result.url.contains('X-Amz-Signature'), isFalse);
    });

    test('throws uploadFileNotExist when the local file is gone', () async {
      final uploader = ZimObjectUploader(transport: FakeUploadTransport());
      await expectLater(
        uploader.uploadFile(filePath: '${tempDir.path}/missing.png'),
        throwsA(isA<ZimSdkException>()
            .having((e) => e.code, 'code', SDKErrorCode.uploadFileNotExist)),
      );
    });
  });

  group('MediaMessageUploader', () {
    test('image: fills source/big/snapshot URLs and dimensions', () async {
      final file = File('${tempDir.path}/pic.png');
      await file.writeAsBytes(_pngBytes(640, 480));
      final transport = FakeUploadTransport();
      final uploader = MediaMessageUploader(
          uploader: ZimObjectUploader(transport: transport));

      final message = Message(
        clientMsgID: 'c1',
        contentType: MessageType.picture,
        pictureElem: PictureElem(sourcePath: file.path),
      );
      await uploader.hydrate(message);

      final element = message.pictureElem!;
      expect(element.sourcePath, file.path);
      expect(element.sourcePicture?.url, transport.accessUrlValue);
      expect(element.bigPicture?.url, transport.accessUrlValue);
      expect(element.snapshotPicture?.url, transport.accessUrlValue);
      expect(element.sourcePicture?.width, 640);
      expect(element.sourcePicture?.height, 480);
      expect(element.sourcePicture?.type, 'image/png');
      expect(element.sourcePicture?.size, greaterThan(0));

      // The wire payload must carry the remote URL, not just the local path.
      final content = jsonDecode(MessageContent.encode(message)) as Map;
      expect(
          (content['sourcePicture'] as Map)['url'], transport.accessUrlValue);
    });

    test('image: hydration is idempotent (uploads once)', () async {
      final file = File('${tempDir.path}/pic.png');
      await file.writeAsBytes(_pngBytes(10, 10));
      final transport = FakeUploadTransport();
      final uploader = MediaMessageUploader(
          uploader: ZimObjectUploader(transport: transport));
      final message = Message(
        clientMsgID: 'c1',
        contentType: MessageType.picture,
        pictureElem: PictureElem(sourcePath: file.path),
      );

      await uploader.hydrate(message);
      await uploader.hydrate(message);

      expect(transport.signs, hasLength(1));
      expect(transport.puts, hasLength(1));
    });

    test('image: a remote URL skips the upload', () async {
      final transport = FakeUploadTransport();
      final uploader = MediaMessageUploader(
          uploader: ZimObjectUploader(transport: transport));
      final message = Message(
        clientMsgID: 'c1',
        contentType: MessageType.picture,
        pictureElem: PictureElem(
          sourcePath: '/tmp/never-read.png',
          sourcePicture: PictureInfo(url: 'https://cdn/x.png'),
        ),
      );

      await uploader.hydrate(message);

      expect(transport.puts, isEmpty);
      expect(message.pictureElem?.sourcePicture?.url, 'https://cdn/x.png');
    });

    test('video: uploads video and snapshot separately', () async {
      final video = File('${tempDir.path}/clip.mp4');
      await video.writeAsBytes(List<int>.filled(64, 7));
      final snapshot = File('${tempDir.path}/clip.png');
      await snapshot.writeAsBytes(_pngBytes(32, 24));

      final transport = FakeUploadTransport();
      final uploader = MediaMessageUploader(
          uploader: ZimObjectUploader(transport: transport));
      final message = Message(
        clientMsgID: 'c1',
        contentType: MessageType.video,
        videoElem: VideoElem(
          videoPath: video.path,
          videoType: 'video/mp4',
          duration: 12,
          snapshotPath: snapshot.path,
        ),
      );

      await uploader.hydrate(message);

      final element = message.videoElem!;
      expect(transport.puts, hasLength(2));
      expect(transport.puts.first.contentType, 'video/mp4');
      expect(element.videoUrl, transport.accessUrlValue);
      expect(element.videoType, 'video/mp4');
      expect(element.videoSize, 64);
      expect(element.duration, 12);
      expect(element.snapshotUrl, transport.accessUrlValue);
      expect(element.snapshotWidth, 32);
      expect(element.snapshotHeight, 24);
    });

    test('video: a missing thumbnail does not block the video', () async {
      final video = File('${tempDir.path}/clip.mp4');
      await video.writeAsBytes(List<int>.filled(8, 1));
      final transport = FakeUploadTransport();
      final uploader = MediaMessageUploader(
          uploader: ZimObjectUploader(transport: transport));
      final message = Message(
        clientMsgID: 'c1',
        contentType: MessageType.video,
        videoElem: VideoElem(
          videoPath: video.path,
          videoType: 'video/mp4',
          snapshotPath: '${tempDir.path}/missing.png',
        ),
      );

      await uploader.hydrate(message);

      expect(message.videoElem?.videoUrl, transport.accessUrlValue);
      expect(message.videoElem?.snapshotUrl, isNull);
    });

    test('file: fills sourceUrl, fileName and fileSize', () async {
      final file = File('${tempDir.path}/report.pdf');
      await file.writeAsBytes(List<int>.filled(33, 1));
      final transport = FakeUploadTransport();
      final uploader = MediaMessageUploader(
          uploader: ZimObjectUploader(transport: transport));
      final message = Message(
        clientMsgID: 'c1',
        contentType: MessageType.file,
        fileElem: FileElem(filePath: file.path, fileName: 'Q4 report.pdf'),
      );

      await uploader.hydrate(message);

      expect(message.fileElem?.sourceUrl, transport.accessUrlValue);
      expect(message.fileElem?.fileName, 'Q4 report.pdf');
      expect(message.fileElem?.fileSize, 33);
      expect(transport.puts.single.contentType, 'application/pdf');
    });

    test('voice: fills sourceUrl and dataSize', () async {
      final file = File('${tempDir.path}/voice.amr');
      await file.writeAsBytes(List<int>.filled(12, 1));
      final transport = FakeUploadTransport();
      final uploader = MediaMessageUploader(
          uploader: ZimObjectUploader(transport: transport));
      final message = Message(
        clientMsgID: 'c1',
        contentType: MessageType.voice,
        soundElem: SoundElem(soundPath: file.path, duration: 3),
      );

      await uploader.hydrate(message);

      expect(message.soundElem?.sourceUrl, transport.accessUrlValue);
      expect(message.soundElem?.dataSize, 12);
      expect(message.soundElem?.duration, 3);
    });
  });

  group('ZimHttpUploadTransport (loopback HTTP)', () {
    test('signs, PUTs raw bytes and resolves the access URL', () async {
      final file = File('${tempDir.path}/raw.png');
      final bytes = _pngBytes(21, 9);
      await file.writeAsBytes(bytes);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      Map<String, dynamic>? signBody;
      var putContentType = '';
      var putTokenHeader = '';
      var putBytes = <int>[];
      final serverDone = server.listen((request) async {
        if (request.uri.path == '/object/auth_sign') {
          signBody = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          final key = signBody!['objectKey'];
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'errCode': 0,
              'errMsg': '',
              'data': {'url': '$base/bucket/$key?X-Amz-Signature=sig'},
            }));
          await request.response.close();
          return;
        }
        if (request.uri.path == '/object/access_url') {
          final body = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'errCode': 0,
              'errMsg': '',
              'data': {
                'url': '$base/get/${body['objectKey']}?X-Amz-Signature=acc'
              },
            }));
          await request.response.close();
          return;
        }
        // Presigned PUT target: no IM auth header, raw body.
        putContentType = request.headers.contentType?.mimeType ?? '<missing>';
        putTokenHeader = request.headers.value('token') ?? '<missing>';
        putBytes = await request
            .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk));
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
      }).asFuture<void>();

      httpClient.init(baseUrl: base, token: 'im-token');
      try {
        final uploader = ZimObjectUploader(
          transport: ZimHttpUploadTransport(),
          clock: () => DateTime(2026, 12, 3),
          uuidGenerator: () => 'loop-1',
        );
        final result = await uploader.uploadFile(filePath: file.path);

        expect(signBody?['objectKey'], 'msg/2026-12-03/loop-1.png');
        expect(signBody?['method'], 'PUT');
        expect(signBody?['expirySeconds'], 3600);
        expect(signBody?['name'], 'raw.png');
        expect(signBody?['contentType'], 'image/png');
        expect(putContentType, 'image/png');
        expect(putTokenHeader, '<missing>',
            reason: 'the IM token must not leak to the storage host');
        expect(putBytes, bytes);
        expect(result.url,
            '$base/get/msg/2026-12-03/loop-1.png?X-Amz-Signature=acc');
        expect(result.width, 21);
        expect(result.height, 9);
      } finally {
        await server.close(force: true);
        await serverDone;
      }
    });

    test('multipart: part_size/initiate/part-sign/complete wire shapes',
        () async {
      final total = 5 * 1024 * 1024 + 100;
      final file = File('${tempDir.path}/big.bin');
      await file.writeAsBytes(List<int>.filled(total, 9));

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      int? partSizeBodySize;
      String? initiateKey;
      final partSigns = <int>[];
      final putLengths = <int>[];
      Map<String, dynamic>? completeBody;
      final serverDone = server.listen((request) async {
        final path = request.uri.path;
        if (path == '/object/part_size') {
          final body = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          partSizeBodySize = body['size'] as int;
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'errCode': 0,
              'errMsg': '',
              'data': {'partSize': 5 * 1024 * 1024},
            }));
          await request.response.close();
          return;
        }
        if (path == '/object/initiate_multipart_upload') {
          final body = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          initiateKey = body['objectKey'] as String;
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'errCode': 0,
              'errMsg': '',
              'data': {'uploadID': 'up-loop-1'},
            }));
          await request.response.close();
          return;
        }
        if (path == '/object/auth_sign') {
          final body = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          final key = body['objectKey'];
          final partNumber = body['partNumber'] as int;
          partSigns.add(partNumber);
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'errCode': 0,
              'errMsg': '',
              'data': {
                'url': '$base/bucket/$key?partNumber=$partNumber'
                    '&uploadId=up-loop-1&X-Amz-Signature=part$partNumber'
              },
            }));
          await request.response.close();
          return;
        }
        if (path == '/object/complete_multipart_upload') {
          completeBody = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'errCode': 0, 'errMsg': '', 'data': {}}));
          await request.response.close();
          return;
        }
        if (path == '/object/access_url') {
          final body = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'errCode': 0,
              'errMsg': '',
              'data': {
                'url': '$base/get/${body['objectKey']}?X-Amz-Signature=acc'
              },
            }));
          await request.response.close();
          return;
        }
        // Presigned part PUT target: collect bytes, answer with ETag.
        final partNo = request.uri.queryParameters['partNumber'] ?? '?';
        final chunk = await request
            .fold<List<int>>(<int>[], (acc, c) => acc..addAll(c));
        putLengths.add(chunk.length);
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.set('etag', '"loop-etag-$partNo"');
        await request.response.close();
      }).asFuture<void>();

      httpClient.init(baseUrl: base, token: 'im-token');
      try {
        final uploader = ZimObjectUploader(
          transport: ZimHttpUploadTransport(),
          clock: () => DateTime(2026, 12, 3),
          uuidGenerator: () => 'loop-big',
        );
        final result = await uploader.uploadFile(filePath: file.path);

        expect(partSizeBodySize, total);
        expect(initiateKey, 'msg/2026-12-03/loop-big.bin');
        expect(partSigns, [1, 2]);
        expect(putLengths, [5 * 1024 * 1024, 100]);
        expect(completeBody?['uploadID'], 'up-loop-1');
        expect(completeBody?['objectKey'], 'msg/2026-12-03/loop-big.bin');
        final parts = completeBody!['parts'] as List;
        expect(parts, hasLength(2));
        expect((parts[0] as Map)['partNumber'], 1);
        expect((parts[0] as Map)['eTag'], '"loop-etag-1"');
        expect((parts[1] as Map)['partNumber'], 2);
        expect((parts[1] as Map)['eTag'], '"loop-etag-2"');
        expect(result.size, total);
        expect(result.url,
            '$base/get/msg/2026-12-03/loop-big.bin?X-Amz-Signature=acc');
      } finally {
        await server.close(force: true);
        await serverDone;
      }
    });
  });

  group('method channel wiring', () {
    late FakeUploadTransport transport;
    late ZimSdkMethodChannel channel;

    setUp(() {
      transport = FakeUploadTransport();
      channel = ZimSdkMethodChannel(
        objectUploader: ZimObjectUploader(
          transport: transport,
          clock: () => DateTime(2026, 12, 3),
          uuidGenerator: () => 'uuid-9',
        ),
      );
    });

    test('uploadFile returns the OpenIM JSON string with the url', () async {
      final file = File('${tempDir.path}/avatar.png');
      await file.writeAsBytes(_pngBytes(8, 8));

      final result = await channel.invokeMethod<String>('uploadFile', {
        'ManagerName': 'imManager',
        'id': 'upload-1',
        'filePath': file.path,
        'name': 'avatar.png',
      });

      final decoded = jsonDecode(result!) as Map<String, dynamic>;
      expect(decoded['url'], transport.accessUrlValue);
      expect(decoded['objectKey'], 'msg/2026-12-03/uuid-9.png');
    });

    test('createImageMessageFromFullPath uploads and stamps the element',
        () async {
      final file = File('${tempDir.path}/pic.png');
      await file.writeAsBytes(_pngBytes(50, 40));

      final message = await channel
          .invokeMethod<Message>('createImageMessageFromFullPath', {
        'ManagerName': 'messageManager',
        'imagePath': file.path,
      });

      expect(message!.contentType, MessageType.picture);
      expect(message.pictureElem?.sourcePicture?.url, transport.accessUrlValue);
      expect(message.pictureElem?.sourcePicture?.width, 50);
      expect(message.pictureElem?.sourcePath, file.path);
    });

    test('createVideoMessageFromFullPath and createFileMessageFromFullPath',
        () async {
      final video = File('${tempDir.path}/v.mp4');
      await video.writeAsBytes(List<int>.filled(5, 1));
      final message = await channel
          .invokeMethod<Message>('createVideoMessageFromFullPath', {
        'ManagerName': 'messageManager',
        'videoPath': video.path,
        'videoType': 'video/mp4',
        'duration': 4,
        'snapshotPath': '',
      });
      expect(message!.videoElem?.videoUrl, transport.accessUrlValue);

      final doc = File('${tempDir.path}/doc.txt');
      await doc.writeAsBytes(List<int>.filled(9, 1));
      final fileMessage =
          await channel.invokeMethod<Message>('createFileMessageFromFullPath', {
        'ManagerName': 'messageManager',
        'filePath': doc.path,
        'fileName': 'notes.txt',
      });
      expect(fileMessage!.fileElem?.sourceUrl, transport.accessUrlValue);
      expect(fileMessage.fileElem?.fileName, 'notes.txt');
    });

    test('sendMessageNotOss uploads first, then POSTs the remote URL',
        () async {
      final file = File('${tempDir.path}/doc.pdf');
      await file.writeAsBytes(List<int>.filled(17, 3));

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      String? capturedBody;
      final serverDone = server.listen((request) async {
        capturedBody = await utf8.decoder.bind(request).join();
        request.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'errCode': 0,
            'errMsg': '',
            'data': {
              'serverMsgID': 'srv-1',
              'clientMsgID': 'c-1',
              'sendTime': 1700000000000,
              'seq': 7,
              'modify': null,
            },
          }));
        await request.response.close();
      }).asFuture<void>();
      httpClient.init(
          baseUrl: 'http://127.0.0.1:${server.port}', token: 'test-token');

      try {
        final message = Message(
          clientMsgID: 'c-1',
          contentType: MessageType.file,
          fileElem: FileElem(filePath: file.path, fileName: 'doc.pdf'),
        );
        final sent = await channel.invokeMethod<Message>('sendMessageNotOss', {
          'ManagerName': 'messageManager',
          'message': message.toJson(),
          'userID': 'peer-1',
          'groupID': '',
        });

        expect(transport.puts, hasLength(1));
        final body = jsonDecode(capturedBody!) as Map<String, dynamic>;
        expect(body['recvID'], 'peer-1');
        expect(body['contentType'], MessageType.file);
        final content = jsonDecode(body['content'] as String) as Map;
        expect(content['sourceUrl'], transport.accessUrlValue);
        expect(content['fileName'], 'doc.pdf');
        expect(sent!.serverMsgID, 'srv-1');
      } finally {
        await server.close(force: true);
        await serverDone;
      }
    });
  });
}

// ─── helpers ───

Uint8List _pngBytes(int width, int height) {
  final builder = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add([0x00, 0x00, 0x00, 0x0D]) // IHDR length
    ..add('IHDR'.codeUnits)
    ..add([
      (width >> 24) & 0xFF,
      (width >> 16) & 0xFF,
      (width >> 8) & 0xFF,
      width & 0xFF
    ])
    ..add([
      (height >> 24) & 0xFF,
      (height >> 16) & 0xFF,
      (height >> 8) & 0xFF,
      height & 0xFF
    ])
    ..add([
      8,
      2,
      0,
      0,
      0
    ]) // bit depth / color type / compression / filter / interlace
    ..add(List<int>.filled(4, 0)); // CRC placeholder (parser stops at IHDR)
  return builder.toBytes();
}

class FakeUploadTransport implements ZimUploadTransport {
  String signedUrl = 'http://storage.local/zim-files/msg/x.png'
      '?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Signature=abc';
  String accessUrlValue =
      'http://storage.local/zim-files/msg/x.png?X-Amz-Signature=def';
  bool accessFails = false;

  /// When set, the Nth part PUT (1-based) throws instead of recording.
  int? failOnPartNumber;

  final signs = <FakeSignRequest>[];
  final puts = <FakePutRequest>[];
  final accessCalls = <(String, int)>[];
  final partSizeCalls = <int>[];
  final initiates = <String>[];
  final partSigns = <({String uploadID, int partNumber})>[];
  final completes =
      <({String uploadID, List<ZimPartETag> parts})>[];
  final aborts = <String>[];

  @override
  Future<String> authSign({
    required String objectKey,
    required String method,
    required int expirySeconds,
    String? name,
    String? contentType,
  }) async {
    signs.add(
        FakeSignRequest(objectKey, method, expirySeconds, name, contentType));
    return signedUrl;
  }

  @override
  Future<int> partSize({required int fileSize}) async {
    partSizeCalls.add(fileSize);
    return 5 * 1024 * 1024;
  }

  @override
  Future<String> initiateMultipart({required String objectKey}) async {
    initiates.add(objectKey);
    return 'upload-123';
  }

  @override
  Future<String> authSignPart({
    required String objectKey,
    required String uploadID,
    required int partNumber,
    required int expirySeconds,
  }) async {
    partSigns.add((uploadID: uploadID, partNumber: partNumber));
    return '$signedUrl&partNumber=$partNumber&uploadId=$uploadID';
  }

  @override
  Future<void> completeMultipart({
    required String objectKey,
    required String uploadID,
    required List<ZimPartETag> parts,
  }) async {
    completes.add((uploadID: uploadID, parts: parts));
  }

  @override
  Future<void> abortMultipart({
    required String objectKey,
    required String uploadID,
  }) async {
    aborts.add(uploadID);
  }

  @override
  Future<String> accessUrl({
    required String objectKey,
    required int expirySeconds,
  }) async {
    accessCalls.add((objectKey, expirySeconds));
    if (accessFails) throw Exception('object storage unavailable');
    return accessUrlValue;
  }

  @override
  Future<String?> put({
    required String url,
    required Uint8List bytes,
    required String contentType,
    void Function(int sent, int total)? onProgress,
  }) async {
    if (failOnPartNumber != null && puts.length + 1 == failOnPartNumber) {
      throw Exception('part put failed');
    }
    puts.add(FakePutRequest(url, bytes, contentType));
    onProgress?.call(bytes.length, bytes.length);
    return '"fake-etag-${puts.length}"';
  }
}

class FakeSignRequest {
  FakeSignRequest(this.objectKey, this.method, this.expirySeconds, this.name,
      this.contentType);

  final String objectKey;
  final String method;
  final int expirySeconds;
  final String? name;
  final String? contentType;
}

class FakePutRequest {
  FakePutRequest(this.url, this.bytes, this.contentType);

  final String url;
  final Uint8List bytes;
  final String contentType;
}
