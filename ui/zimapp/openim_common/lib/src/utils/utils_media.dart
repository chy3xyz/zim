part of 'utils.dart';

class _MediaUtils {
  static Future<void> saveMediaToGallery(
      String mimeType, String cachePath) async {
    if (mimeType.contains('video') || mimeType.contains('image')) {
      await ImageGallerySaverPlus.saveFile(cachePath);
    }
  }

  static String? emptyStrToNull(String? str) =>
      (null != str && str.trim().isEmpty) ? null : str;

  static bool isNotNullEmptyStr(String? str) => null != str && "" != str.trim();

  static bool isChinaMobile(String mobile) {
    RegExp exp = RegExp(
        r'^((13[0-9])|(14[0-9])|(15[0-9])|(16[0-9])|(17[0-9])|(18[0-9])|(19[0-9]))\d{8}$');
    return exp.hasMatch(mobile);
  }

  static bool isMobile(String areaCode, String mobile) =>
      (areaCode == '+86' || areaCode == '86') ? isChinaMobile(mobile) : true;

  static Future<MediaInfo> getMediaInfo(String path) {
    final mediaInfo = VideoCompress.getMediaInfo(path);

    return mediaInfo;
  }

  /// Extracts a thumbnail (PNG image) from the first frame of a video file.
  ///
  /// Returns the generated thumbnail file. If extraction fails, throws an exception.
  static Future<File> getVideoThumbnail(File file) async {
    final path = file.path;
    final fileName = path
        .split('/')
        .last
        .split('.')
        .first; // Get base name without extension
    final tempDir = await createTempDir(dir: 'video');
    final targetPath = '$tempDir/$fileName.png';

    final targetFile = await VideoCompress.getFileThumbnail(path, quality: 80);
    final thumbnail = await targetFile.copy(targetPath);

    // Verify the thumbnail file exists
    if (!thumbnail.existsSync()) {
      Logger().printError(info: 'Thumbnail file not found at $targetPath');
      throw Exception('Thumbnail file was not created');
    }

    return thumbnail;
  }

  ///  compress video
  /// Compresses a video file and returns the resulting file.
  /// Aims for speed priority, moderate quality, and minimal file size while keeping resolution unchanged.
  static Future<File?> compressVideoAndGetFile(File file) async {
    final path = file.path;
    final fileName = path.split('/').last;
    final tempDir = await createTempDir(dir: 'video');
    final targetPath = '$tempDir/$fileName';
    final videoInfo = await getMediaInfo(path);
    final fileSize = videoInfo.filesize ?? 0;
    final mimeType = lookupMimeType(path);
    Logger.print(
        'Original video path: ${file.path} size: ${fileSize / 1024 / 1024} MB, mimeType: $mimeType');

    const sizeThreshold = 100 * 1024 * 1024; // 100MB threshold

    if (fileSize > sizeThreshold || !IMUtils.allowVideoType(mimeType)) {
      // Compress video if size exceeds threshold
      final compressed = await VideoCompress.compressVideo(
        path,
        quality: VideoQuality
            .Res960x540Quality, // Moderate quality for smaller file size
      );

      final compressedLength = compressed?.file?.lengthSync() ?? 0;
      Logger.print(
          'Compressed video path: ${compressed?.file?.path} size: ${compressedLength / 1024 / 1024} MB');

      return compressed?.file ??
          file; // Return compressed file or original on failure
    } else {
      // Copy file directly if below threshold
      file.copySync(targetPath);

      return File(targetPath);
    }
  }

  ///  compress file and get file.
  static Future<File?> compressImageAndGetFile(File file,
      {int quality = 80}) async {
    var path = file.path;
    var name = path.substring(path.lastIndexOf("/") + 1).toLowerCase();

    if (name.endsWith('.gif')) {
      return file;
    }

    CompressFormat format = CompressFormat.jpeg;
    if (name.endsWith(".jpg") || name.endsWith(".jpeg")) {
      format = CompressFormat.jpeg;
    } else if (name.endsWith(".png")) {
      format = CompressFormat.png;
    } else if (name.endsWith(".heic")) {
      format = CompressFormat.heic;
    } else if (name.endsWith(".webp")) {
      format = CompressFormat.webp;
    }

    var targetDirectory = await getTempDirectory(name);

    if (file.path == targetDirectory.path) {
      targetDirectory = await getTempDirectory('compressed-$name');
    }

    final result = await FlutterImageCompress.compressAndGetFile(
      file.absolute.path,
      targetDirectory.path,
      quality: quality,
      minWidth: 1280,
      minHeight: 720,
      format: format,
    );

    return result != null ? File(result.path) : file;
  }

  static Future<String> createTempFile({
    required String dir,
    required String name,
  }) async {
    final storage = await createTempDir(dir: dir);
    File file = File('$storage/$name');
    if (!(await file.exists())) {
      file.create();
    }
    return file.path;
  }

  static Future<String> createTempDir({
    required String dir,
  }) async {
    Directory directory = await getTempDirectory(dir);

    if (!(await directory.exists())) {
      directory.create(recursive: true);
    }
    return directory.path;
  }

  static Future<Directory> getTempDirectory(String dir) async {
    final storage = await getApplicationCacheDirectory();
    Directory directory = Directory('${storage.path}/$dir');

    return directory;
  }

  static int compareVersion(String val1, String val2) {
    var arr1 = val1.split(".");
    var arr2 = val2.split(".");
    int length = arr1.length >= arr2.length ? arr1.length : arr2.length;
    int diff = 0;
    int v1;
    int v2;
    for (int i = 0; i < length; i++) {
      v1 = i < arr1.length ? int.parse(arr1[i]) : 0;
      v2 = i < arr2.length ? int.parse(arr2[i]) : 0;
      diff = v1 - v2;
      if (diff == 0) {
        continue;
      } else {
        return diff > 0 ? 1 : -1;
      }
    }
    return diff;
  }

  static int getPlatform() {
    final context = Get.context!;
    if (kIsWeb) return 5;
    if (PlatformCaps.isAndroid) {
      return context.isTablet ? 8 : 2;
    } else {
      return context.isTablet ? 9 : 1;
    }
  }

  // md5 加密
  static String? generateMD5(String? data) {
    if (null == data) return null;
    var content = const Utf8Encoder().convert(data);
    var digest = md5.convert(content);
    return digest.toString();
  }

  static String buildGroupApplicationID(GroupApplicationInfo info) {
    return '${info.groupID}-${info.creatorUserID}-${info.reqTime}-${info.userID}--${info.inviterUserID}';
  }

  static String buildFriendApplicationID(FriendApplicationInfo info) {
    /// 1686566803245 1686727472913
    return '${info.fromUserID}-${info.toUserID}-${info.createTime}';
  }

  static Future<String> getCacheFileDir() async {
    return (await getTemporaryDirectory()).absolute.path;
  }

  static Future<String> getDownloadFileDir() async {
    if (kIsWeb) return '';
    String? externalStorageDirPath;
    if (PlatformCaps.isAndroid) {
      try {
        externalStorageDirPath =
            await PathProviderPlatform.instance.getDownloadsPath();
      } catch (err, st) {
        Logger.print('failed to get downloads path: $err, $st');
        final directory = await getExternalStorageDirectory();
        externalStorageDirPath = directory?.path;
      }
    } else if (PlatformCaps.isIOS) {
      externalStorageDirPath =
          (await getApplicationDocumentsDirectory()).absolute.path;
    }
    return externalStorageDirPath!;
  }

  static Future<String> toFilePath(String path) async {
    var filePrefix = 'file://';
    var uriPrefix = 'content://';
    if (path.contains(filePrefix)) {
      path = path.substring(filePrefix.length);
    } else if (path.contains(uriPrefix)) {
      // Uri uri = Uri.parse(thumbnailPath); // Parsing uri string to uri
      File file = await toFile(path);
      path = file.path;
    }
    return path;
  }
}
