part of 'utils.dart';

class _PreviewUtils {
  static void previewUrlPicture(
    List<MediaSource> sources, {
    int currentIndex = 0,
    String? heroTag,
  }) =>
      navigator?.push(TransparentRoute(
        builder: (BuildContext context) => GestureDetector(
          onTap: () => Get.back(),
          child: ChatPicturePreview(
            currentIndex: currentIndex,
            images: sources,
            heroTag: heroTag,
            onLongPress: (url) {
              IMViews.openDownloadSheet(
                url,
                onDownload: () => saveImage(context, url),
              );
            },
          ),
        ),
      ));

  /*Get.to(
        () => ChatPicturePreview(
          currentIndex: currentIndex,
          images: urls,
          // heroTag: message.clientMsgID,
          heroTag: urls.elementAt(currentIndex),
          onLongPress: (url) {
            IMViews.openDownloadSheet(
              url,
              onDownload: () => HttpUtil.saveUrlPicture(url),
            );
          },
        ),
        // opaque: false,
        transition: Transition.cupertino,
        // popGesture: true,
        // fullscreenDialog: true,
      );*/

  static void previewCustomFace(Message message) {
    final face = message.faceElem;
    final map = json.decode(face!.data!);
    final urls = <String>[map['url']];
    // previewUrlPicture(urls);
    Get.to(
      () => ChatFacePreview(url: map['url']),
      popGesture: true,
      transition: Transition.cupertino,
    );
  }

  static void previewPicture(
    Message message, {
    List<Message> allList = const [],
  }) {
    if (allList.isEmpty) {
      // 不在使用，直接在chatview中
      previewUrlPicture(
        [
          MediaSource(
              url: message.pictureElem!.sourcePicture!.url!,
              thumbnail: message.pictureElem!.snapshotPicture!.url!)
        ],
        currentIndex: 0,
      );
    } else {
      final picList = allList
          .where((element) =>
              element.contentType == MessageType.picture ||
              element.contentType == MessageType.video)
          .toList();
      final index = picList.indexOf(message);
      final urls = picList.map((e) {
        if (e.contentType == MessageType.picture) {
          return MediaSource(
              url: e.pictureElem!.sourcePicture!.url!,
              thumbnail: e.pictureElem!.snapshotPicture!.url!);
        } else {
          return MediaSource(
              url: e.videoElem!.videoUrl!,
              thumbnail: e.videoElem!.snapshotUrl!);
        }
      }).toList();
      previewUrlPicture(urls, currentIndex: index == -1 ? 0 : index);
    }
  }

  static void previewVideo(Message message) {
    navigator!.push(PageRouteBuilder(
        pageBuilder: (context, animation, secondaryAnimation) {
          return ChatVideoPlayerView(
            path: message.videoElem?.videoPath,
            url: message.videoElem?.videoUrl,
            coverUrl: message.videoElem?.snapshotUrl,
            heroTag: null,
            onDownload: (url, file) {
              if (file != null) {
                HttpUtil.saveFileToGallery(file);
              } else {
                HttpUtil.saveUrlVideo(url!);
              }
            },
          );
        },
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          const begin = Offset(0.0, 1.0);
          const end = Offset.zero;
          const curve = Curves.easeOut;
          final tween =
              Tween(begin: begin, end: end).chain(CurveTween(curve: curve));
          final offsetAnimation = animation.drive(tween);

          return SlideTransition(
            position: offsetAnimation,
            child: child,
          );
        },
        opaque: false));
  }

// 用于存储 clientMsgID 和 cachePath 的映射关系
  static final Map<String, String> _cachePathMap = {};

  static Future<void> _initCachePathMap() async {
    final prefs = await SharedPreferences.getInstance();
    final cacheMap = prefs.getString('cachePathMap');
    if (cacheMap != null) {
      final decodedMap = Map<String, String>.from(jsonDecode(cacheMap));
      _cachePathMap.addAll(decodedMap);
      Logger.print('Loaded cachePathMap from SP: $_cachePathMap');
    } else {
      Logger.print('No cachePathMap found in SP, starting fresh');
    }
  }

  static Future<void> _saveCachePathMap() async {
    final prefs = await SharedPreferences.getInstance();
    final encodedMap = jsonEncode(_cachePathMap);
    await prefs.setString('cachePathMap', encodedMap);
    Logger.print('Saved cachePathMap to SP: $_cachePathMap');
  }

  static Future<String> _getUniqueCachePath(
      String dir, String? fileName) async {
    if (fileName == null) {
      return '$dir/unnamed_${DateTime.now().millisecondsSinceEpoch}';
    }

    final nameAndExt = fileName.split('.');
    final name = nameAndExt.first;
    final ext = nameAndExt.length > 1 ? nameAndExt.last : '';

    var cachePath = '$dir/$fileName';
    var counter = 0;

    while (await isExitFile(cachePath)) {
      counter++;
      cachePath =
          ext.isEmpty ? '$dir/$name($counter)' : '$dir/$name($counter).$ext';
    }

    return cachePath;
  }

  static Future<void> previewFile(Message message) async {
    if (_cachePathMap.isEmpty) {
      await _initCachePathMap();
    }

    final fileElem = message.fileElem;
    if (fileElem == null) {
      Logger.print('fileElem is null, aborting');
      return;
    }

    final clientMsgID = message.clientMsgID;
    final sourcePath = fileElem.filePath;
    final url = fileElem.sourceUrl;
    final fileName = fileElem.fileName;
    final fileSize = fileElem.fileSize;

    if (clientMsgID == null) {
      Logger.print('clientMsgID is null, aborting');
      return;
    }

    Logger.print(
        'clientMsgID: $clientMsgID, sourcePath: $sourcePath, url: $url, fileName: $fileName, fileSize: $fileSize');

    final dir = await IMUtils.getDownloadFileDir();
    String? cachePath = _cachePathMap[clientMsgID];
    if (cachePath == null && fileName != null) {
      cachePath = '$dir/$fileName';
    }

    // 1. 检查 sourcePath
    if (sourcePath != null && await isExitFile(sourcePath)) {
      final actualSize = await File(sourcePath).length();
      Logger.print(
          'sourcePath exists, actualSize: $actualSize, expectedSize: $fileSize');
      if (fileSize == null || actualSize == fileSize) {
        Logger.print('Using sourcePath: $sourcePath');
        _previewOrOpenFile(sourcePath, fileName, message);
        _cachePathMap[clientMsgID] = sourcePath;
        await _saveCachePathMap();
        return;
      }
    } else {
      Logger.print('sourcePath not available or doesn\'t exist');
    }

    // 2. 检查已映射的 cachePath
    if (cachePath != null && await isExitFile(cachePath)) {
      final actualSize = await File(cachePath).length();
      Logger.print(
          'cachePath exists, actualSize: $actualSize, expectedSize: $fileSize');
      if (fileSize == null || actualSize == fileSize) {
        Logger.print('Using cachePath: $cachePath');
        _previewOrOpenFile(cachePath, fileName, message);
        return;
      }
    } else {
      Logger.print('cachePath not available or doesn\'t exist: $cachePath');
    }

    // 3. 需要下载时生成唯一路径并下载
    if (url != null && IMUtils.isUrlValid(url)) {
      if (Get.isRegistered<DownloadController>()) {
        final uniqueCachePath = await _getUniqueCachePath(dir, fileName);
        Logger.print('Starting download from url: $url to $uniqueCachePath');
        final controller = Get.find<DownloadController>();
        controller.clickFileMessage(
          url,
          uniqueCachePath,
          onCompleted: (sandboxPath, externalPath) async {
            // 下载完成后验证文件是否有效
            if (await isExitFile(uniqueCachePath)) {
              final actualSize = await File(uniqueCachePath).length();
              if (fileSize == null || actualSize == fileSize) {
                _cachePathMap[clientMsgID] = uniqueCachePath;
                await _saveCachePathMap();
                Logger.print(
                    'Download completed, cachePath saved: $uniqueCachePath');
              } else {
                Logger.print(
                    'Downloaded file size mismatch: actual $actualSize, expected $fileSize');
              }
            } else {
              Logger.print(
                  'Download failed, file not found at: $uniqueCachePath');
            }

            if (!PlatformCaps.isIOS) {
              final result = PlatformCaps.isAndroid
                  ? '${StrRes.saveSuccessfully} $externalPath'
                  : StrRes.saveSuccessfully;
              IMViews.showToast(result);
            }
          },
        );
      } else {
        Logger.print('DownloadController not registered');
      }
    } else {
      Logger.print('No valid url for download');
    }
  }

  static void _previewOrOpenFile(
      String path, String? fileName, Message message) {
    final mimeType = lookupMimeType(fileName ?? '');
    Logger.print('Previewing file: $path, mimeType: $mimeType');
    if (mimeType != null &&
        (allowVideoType(mimeType) || mimeType.contains('image'))) {
      previewMediaFile(
        context: Get.context!,
        currentIndex: 0,
        mediaMessages: [message],
      );
    } else {
      openFileByOtherApp(path);
    }
  }

  static Future previewMediaFile(
      {required BuildContext context,
      required int currentIndex,
      required List<Message> mediaMessages,
      bool muted = false,
      bool Function(int)? onAutoPlay,
      ValueChanged<int>? onPageChanged,
      bool onlySave = false,
      ValueChanged<OperateType>? onOperate}) async {
    Logger.print('previewMediaFile', fileName: 'utils.dart');
    void saveVideo(BuildContext ctx, String url, {int? length}) async {
      final cachedVideoControllerService =
          CachedVideoControllerService(DefaultCacheManager());
      final cached = await cachedVideoControllerService.getCacheFile(url);

      if (cached != null) {
        LoadingView.singleton.show();
        await HttpUtil.saveFileToGallery(
          cached,
          name: url.split('/').last,
          isVideo: true,
        );
        LoadingView.singleton.dismiss();
      } else {
        EasyLoading.showProgress(
          0,
          status: '0%',
          dismissOnTap: true,
        );

        final downloader = MultiThreadDownloader(
            url: url, fileName: url.split('/').last, length: length);

        callback(EasyLoadingStatus status) {
          if (status == EasyLoadingStatus.dismiss) {
            downloader.cancel();
            EasyLoading.removeCallback(callback);
            EasyLoading.dismiss();
          }
        }

        EasyLoading.addStatusCallback(callback);

        final filePath = await downloader.start(
          onProgress: (value) {
            EasyLoading.showProgress(
              value,
              status: '${(value * 100).toStringAsFixed(2)}%',
              dismissOnTap: true,
            );
          },
        );

        if (filePath != null) {
          HttpUtil.saveFileToGallery(
            File(filePath),
            name: url.split('/').last,
            showToast: LoadingView.singleton.isProgressVisible,
            isVideo: true,
          );
        }
        EasyLoading.removeCallback(callback);
        EasyLoading.dismiss();
      }
    }

    void showBottomBar(int index) {
      if (onOperate == null && !onlySave) {
        return;
      }

      PhotoBrowserBottomBar.show(
        context,
        onlySave: onlySave,
        onPressedButton: (type) async {
          final msg = mediaMessages[index];
          switch (type) {
            case OperateType.save:
              if (msg.videoElem != null) {
                saveVideo(context, msg.videoElem!.videoUrl!,
                    length: msg.videoElem!.videoSize);
              } else {
                final url = msg.pictureElem?.sourcePicture?.url;
                if (url?.isNotEmpty == true) {
                  saveImage(context, url!);
                }
              }
              break;
            case OperateType.forward:
              onOperate?.call(type);
              break;
          }
        },
      );
    }

    final cacheContents = (await getTemporaryDirectory()).path;

    final sources = mediaMessages.map((e) {
      final isVideo = e.isVideoType;
      String? path;

      if (isVideo) {
        path = e.videoElem?.videoPath;
      } else {
        path = e.pictureElem?.sourcePath;
      }

      if (path != null && !File(path).existsSync()) {
        final subContents = path.split(isVideo ? 'video/' : 'image/').last;
        path = '$cacheContents/${isVideo ? "video" : "image"}/$subContents';
      }

      return MediaSource(
        url:
            isVideo ? e.videoElem?.videoUrl : e.pictureElem?.sourcePicture?.url,
        thumbnail: (isVideo
                    ? e.videoElem?.snapshotUrl
                    : e.pictureElem?.snapshotPicture?.url)
                ?.adjustThumbnailAbsoluteString(960) ??
            '',
        file: path != null ? File(path) : null,
        tag: e.clientMsgID,
        isVideo: isVideo,
      );
    }).toList();

    final mb = MediaBrowser(
      sources: sources,
      initialIndex: currentIndex,
      onAutoPlay: (index) => onAutoPlay != null ? onAutoPlay(index) : false,
      muted: muted,
      onSave: (index) {
        final msg = mediaMessages[index];
        final url = msg.videoElem?.videoUrl;

        if (url != null) {
          saveVideo(context, url, length: msg.videoElem!.videoSize);
        }
      },
      onLongPress: (index) {
        showBottomBar(index);
      },
    );

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive);

    // ignore: use_build_context_synchronously
    return Navigator.of(context)
        .push(
      PageRouteBuilder(
        opaque: false,
        pageBuilder: (context, animation, secondaryAnimation) {
          return mb;
        },
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(opacity: animation, child: child);
        },
      ),
    )
        .then((result) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
      return result;
    });
  }

  static void saveImage(BuildContext ctx, String url) async {
    EasyLoading.show(dismissOnTap: true);
    final imageFile = await getCachedImageFile(url);

    if (imageFile != null) {
      await HttpUtil.saveFileToGallery(
        imageFile as dynamic,
        name: url.split('/').last,
      );

      EasyLoading.dismiss();
    } else {
      HttpUtil.saveUrlPicture(url, onCompletion: () {
        EasyLoading.dismiss();
      });
    }
  }

  static Future<void> openFileByOtherApp(String path) async {
    OpenResult result = await OpenFilex.open(path);
    if (result.type == ResultType.noAppToOpen) {
      IMViews.showToast("没有可支持的应用");
    } else if (result.type == ResultType.permissionDenied) {
      IMViews.showToast("无权限访问");
    } else if (result.type == ResultType.fileNotFound) {
      IMViews.showToast("文件已失效");
    }
  }

  static void previewLocation(Message message) {
    var location = message.locationElem;
    Map detail = json.decode(location!.description!);
    Logger.print('previewLocation ${location.latitude}  ${location.longitude}');
    Get.to(
      () => MapView(
        latitude: location.latitude!,
        longitude: location.longitude!,
        address1: detail['name'],
        address2: detail['addr'],
      ),
      // () => ChatWebViewMap(
      //   mapAppKey: Config.mapKey,
      //   latitude: location?.latitude,
      //   longitude: location?.longitude,
      // ),
      transition: Transition.cupertino,
      popGesture: true,
      // fullscreenDialog: true,
    );
  }

  static void previewMergeMessage(Message message,
          {Function(Message)? meetingItemClick}) =>
      Get.to(
        () => ChatPreviewMergeMsgView(
          title: message.mergeElem!.title!,
          messageList: message.mergeElem!.multiMessage ?? [],
          meetingItemClick: meetingItemClick,
        ),
        preventDuplicates: false,
        transition: Transition.cupertino,
        popGesture: true,
      );

  static void previewCarteMessage(
    Message message,
    Function(UserInfo userInfo)? onViewUserInfo,
  ) =>
      onViewUserInfo?.call(UserInfo.fromJson(message.cardElem!.toJson()));

  /// 处理消息点击事件
  /// [messageList] 预览图片消息的时候，可用左右滑动
  static void parseClickEvent(
    Message message, {
    List<Message> messageList = const [],
    Function(UserInfo userInfo)? onViewUserInfo,
    Function(Message msg)? meetingItemClick,
    VoidCallback? onForward,
    bool onlySave = false,
  }) async {
    if (message.contentType == MessageType.picture ||
        message.contentType == MessageType.video) {
      var mediaMessages = messageList
          .where((element) =>
              element.contentType == MessageType.picture ||
              element.contentType == MessageType.video)
          .toList();
      var currentIndex = mediaMessages.indexOf(message);
      if (currentIndex == -1) {
        mediaMessages = [message];
        currentIndex = 0;
      }
      previewMediaFile(
        context: Get.context!,
        currentIndex: currentIndex,
        mediaMessages: mediaMessages,
        onlySave: onlySave,
        onOperate: (value) {
          if (value == OperateType.forward) {
            onForward?.call();
          }
        },
      );
    } else if (message.contentType == MessageType.file) {
      previewFile(message);
    } else if (message.contentType == MessageType.card) {
      previewCarteMessage(message, onViewUserInfo);
    } else if (message.contentType == MessageType.merger) {
      previewMergeMessage(message, meetingItemClick: meetingItemClick);
    } else if (message.contentType == MessageType.location) {
      previewLocation(message);
    } else if (message.contentType == MessageType.customFace) {
      previewCustomFace(message);
    }
  }

  static Future<bool> isExitFile(String? path) async {
    return IMUtils.isNotNullEmptyStr(path) ? await File(path!).exists() : false;
  }

  //fileExt 文件后缀名
  static String? getMediaType(final String filePath) {
    var fileName = filePath.substring(filePath.lastIndexOf("/") + 1);
    var fileExt = fileName.substring(fileName.lastIndexOf("."));
    switch (fileExt.toLowerCase()) {
      case ".jpg":
      case ".jpeg":
      case ".jpe":
        return "image/jpeg";
      case ".png":
        return "image/png";
      case ".bmp":
        return "image/bmp";
      case ".gif":
        return "image/gif";
      case ".json":
        return "application/json";
      case ".svg":
      case ".svgz":
        return "image/svg+xml";
      case ".mp3":
        return "audio/mpeg";
      case ".mp4":
        return "video/mp4";
      case ".mov":
        return "video/mov";
      case ".htm":
      case ".html":
        return "text/html";
      case ".css":
        return "text/css";
      case ".csv":
        return "text/csv";
      case ".txt":
      case ".text":
      case ".conf":
      case ".def":
      case ".log":
      case ".in":
        return "text/plain";
    }
    return null;
  }

  /// 将字节数转化为MB
  static String formatBytes(int bytes) {
    int kb = 1024;
    int mb = kb * 1024;
    int gb = mb * 1024;
    if (bytes >= gb) {
      return sprintf("%.1f GB", [bytes / gb]);
    } else if (bytes >= mb) {
      double f = bytes / mb;
      return sprintf(f > 100 ? "%.0f MB" : "%.1f MB", [f]);
    } else if (bytes > kb) {
      double f = bytes / kb;
      return sprintf(f > 100 ? "%.0f KB" : "%.1f KB", [f]);
    } else {
      return sprintf("%d B", [bytes]);
    }
  }

  static bool allowImageType(String? mimeType) {
    final result = mimeType?.contains('png') == true ||
        mimeType?.contains('jpeg') == true ||
        mimeType?.contains('gif') == true ||
        mimeType?.contains('bmp') == true ||
        mimeType?.contains('webp') == true ||
        mimeType?.contains('heic') == true;

    return result;
  }

  static bool allowVideoType(String? mimeType) {
    final result = mimeType?.contains('mp4') == true ||
        mimeType?.contains('3gpp') == true ||
        mimeType?.contains('webm') == true ||
        mimeType?.contains('x-msvideo') == true ||
        mimeType?.contains('quicktime') == true;

    return result;
  }

  // static IconData fileIcon(String fileName) {
  //   var mimeType = lookupMimeType(fileName) ?? '';
  //   if (mimeType == 'application/pdf') {
  //     return FontAwesomeIcons.solidFilePdf;
  //   } else if (mimeType == 'application/msword' ||
  //       mimeType ==
  //           'application/vnd.openxmlformats-officedocument.wordprocessingml.document') {
  //     return FontAwesomeIcons.solidFileWord;
  //   } else if (mimeType == 'application/vnd.ms-excel' ||
  //       mimeType ==
  //           'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet') {
  //     return FontAwesomeIcons.solidFileExcel;
  //   } else if (mimeType == 'application/vnd.ms-powerpoint') {
  //     return FontAwesomeIcons.solidFilePowerpoint;
  //   } else if (mimeType.startsWith('audio/')) {
  //   } else if (mimeType == 'application/zip' ||
  //       mimeType == 'application/x-rar-compressed') {
  //     return FontAwesomeIcons.solidFileZipper;
  //   } else if (mimeType.startsWith('audio/')) {
  //     return FontAwesomeIcons.solidFileAudio;
  //   } else if (mimeType.startsWith('video/')) {
  //     return FontAwesomeIcons.solidFileVideo;
  //   } else if (mimeType.startsWith('image/')) {
  //     return FontAwesomeIcons.solidFileImage;
  //   } else if (mimeType == 'text/plain') {
  //     return FontAwesomeIcons.solidFileCode;
  //   }
  //   return FontAwesomeIcons.solidFileLines;
  // }

  static String fileIcon(String fileName) {
    var mimeType = lookupMimeType(fileName) ?? '';
    if (mimeType == 'application/pdf') {
      return ImageRes.filePdf;
    } else if (mimeType == 'application/msword' ||
        mimeType ==
            'application/vnd.openxmlformats-officedocument.wordprocessingml.document') {
      return ImageRes.fileWord;
    } else if (mimeType == 'application/vnd.ms-excel' ||
        mimeType ==
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet') {
      return ImageRes.fileExcel;
    } else if (mimeType == 'application/vnd.ms-powerpoint') {
      return ImageRes.filePpt;
    } else if (mimeType.startsWith('audio/')) {
    } else if (mimeType == 'application/zip' ||
        mimeType == 'application/x-rar-compressed') {
      return ImageRes.fileZip;
    }
    /*else if (mimeType.startsWith('audio/')) {
      return FontAwesomeIcons.solidFileAudio;
    } else if (mimeType.startsWith('video/')) {
      return FontAwesomeIcons.solidFileVideo;
    } else if (mimeType.startsWith('image/')) {
      return FontAwesomeIcons.solidFileImage;
    } else if (mimeType == 'text/plain') {
      return FontAwesomeIcons.solidFileCode;
    }*/
    return ImageRes.fileUnknown;
  }
}
