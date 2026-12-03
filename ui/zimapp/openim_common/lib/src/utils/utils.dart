import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:azlistview/azlistview.dart';
import 'package:collection/collection.dart';
import 'package:common_utils/common_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:dart_date/dart_date.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_background/flutter_background.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_easyloading/flutter_easyloading.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:zim_sdk/zim_sdk.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';
import 'package:lpinyin/lpinyin.dart';
import 'package:mime/mime.dart';
import 'package:open_filex/open_filex.dart';
import 'package:openim_common/openim_common.dart';
import 'package:openim_common/src/utils/multi_thread_downloader.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sprintf/sprintf.dart';
import 'package:uri_to_file/uri_to_file.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:video_compress/video_compress.dart';

import '../widgets/chat/chat_preview_merge_message.dart';

part 'utils_media.dart';
part 'utils_message_parse.dart';
part 'utils_preview.dart';

/// 间隔时间完成某事
class IntervalDo {
  DateTime? last;
  Timer? lastTimer;

  //call---milliseconds---call
  void run({required Function() fuc, int milliseconds = 0}) {
    DateTime now = DateTime.now();
    if (null == last ||
        now.difference(last ?? now).inMilliseconds > milliseconds) {
      last = now;
      fuc();
    }
  }

  //---milliseconds----milliseconds....---call  在milliseconds时连续的调用会被丢弃并重置milliseconds的时间，milliseconds后才会call
  void drop({required Function() fun, int milliseconds = 0}) {
    lastTimer?.cancel();
    lastTimer = null;
    lastTimer = Timer(Duration(milliseconds: milliseconds), () {
      lastTimer!.cancel();
      lastTimer = null;
      fun.call();
    });
  }
}

class IMUtils {
  IMUtils._();

  static Future<CroppedFile?> uCrop(String path) {
    return ImageCropper().cropImage(
      sourcePath: path,
      uiSettings: [
        AndroidUiSettings(
          toolbarTitle: '',
          toolbarColor: Styles.c_0089FF,
          toolbarWidgetColor: Colors.white,
          initAspectRatio: CropAspectRatioPreset.square,
          lockAspectRatio: false,
        ),
        IOSUiSettings(
          title: '',
        ),
      ],
    );
  }

  static String getSuffix(String url) {
    if (!url.contains(".")) return "";
    return url.substring(url.lastIndexOf('.'), url.length);
  }

  static bool isGif(String url) {
    return IMUtils.getSuffix(url).contains("gif");
  }

  static void copy({required String text, bool showToast = true}) {
    Clipboard.setData(ClipboardData(text: text));

    if (showToast) {
      IMViews.showToast(StrRes.copySuccessfully);
    }
  }

  static List<ISuspensionBean> convertToAZList(List<ISuspensionBean> list) {
    for (int i = 0, length = list.length; i < length; i++) {
      setAzPinyinAndTag(list[i]);
    }
    // A-Z sort.
    SuspensionUtil.sortListBySuspensionTag(list);

    // show sus tag.
    SuspensionUtil.setShowSuspensionStatus(list);

    // add topList.
    // contactsList.insertAll(0, topList);
    return list;
  }

  static ISuspensionBean setAzPinyinAndTag(ISuspensionBean info) {
    if (info is ISUserInfo) {
      String pinyin = PinyinHelper.getPinyinE(info.showName);
      if (pinyin.trim().isEmpty) {
        info.tagIndex = "#";
      } else {
        String tag = pinyin.substring(0, 1).toUpperCase();
        info.namePinyin = pinyin.toUpperCase();
        if (RegExp("[A-Z]").hasMatch(tag)) {
          info.tagIndex = tag;
        } else {
          info.tagIndex = "#";
        }
      }
    } else if (info is ISGroupMembersInfo) {
      String pinyin = PinyinHelper.getPinyinE(info.nickname!);
      if (pinyin.trim().isEmpty) {
        info.tagIndex = "#";
      } else {
        String tag = pinyin.substring(0, 1).toUpperCase();
        info.namePinyin = pinyin.toUpperCase();
        if (RegExp("[A-Z]").hasMatch(tag)) {
          info.tagIndex = tag;
        } else {
          info.tagIndex = "#";
        }
      }
    }
    return info;
  }

  static Future<void> saveMediaToGallery(String mimeType, String cachePath) =>
      _MediaUtils.saveMediaToGallery(mimeType, cachePath);
  static String? emptyStrToNull(String? str) => _MediaUtils.emptyStrToNull(str);
  static bool isNotNullEmptyStr(String? str) =>
      _MediaUtils.isNotNullEmptyStr(str);
  static bool isChinaMobile(String mobile) => _MediaUtils.isChinaMobile(mobile);
  static bool isMobile(String areaCode, String mobile) =>
      _MediaUtils.isMobile(areaCode, mobile);
  static Future<MediaInfo> getMediaInfo(String path) =>
      _MediaUtils.getMediaInfo(path);
  static Future<File> getVideoThumbnail(File file) =>
      _MediaUtils.getVideoThumbnail(file);
  static Future<File?> compressVideoAndGetFile(File file) =>
      _MediaUtils.compressVideoAndGetFile(file);
  static Future<File?> compressImageAndGetFile(File file, {int quality = 80}) =>
      _MediaUtils.compressImageAndGetFile(file, quality: quality);
  static Future<String> createTempFile({
    required String dir,
    required String name,
  }) =>
      _MediaUtils.createTempFile(dir: dir, name: name);
  static Future<String> createTempDir({
    required String dir,
  }) =>
      _MediaUtils.createTempDir(dir: dir);
  static Future<Directory> getTempDirectory(String dir) =>
      _MediaUtils.getTempDirectory(dir);
  static int compareVersion(String val1, String val2) =>
      _MediaUtils.compareVersion(val1, val2);
  static int getPlatform() => _MediaUtils.getPlatform();
  static String? generateMD5(String? data) => _MediaUtils.generateMD5(data);
  static String buildGroupApplicationID(GroupApplicationInfo info) =>
      _MediaUtils.buildGroupApplicationID(info);
  static String buildFriendApplicationID(FriendApplicationInfo info) =>
      _MediaUtils.buildFriendApplicationID(info);
  static Future<String> getCacheFileDir() => _MediaUtils.getCacheFileDir();
  static Future<String> getDownloadFileDir() =>
      _MediaUtils.getDownloadFileDir();
  static Future<String> toFilePath(String path) => _MediaUtils.toFilePath(path);

  /// 消息列表超过5分钟则显示时间
  static List<Message> calChatTimeInterval(List<Message> list,
      {bool calculate = true}) {
    if (!calculate) return list;
    var milliseconds = list.firstOrNull?.sendTime;
    if (null == milliseconds) return list;
    list.first.exMap['showTime'] = true;
    var lastShowTimeStamp = milliseconds;
    for (var i = 0; i < list.length; i++) {
      var index = i + 1;
      if (index <= list.length - 1) {
        var cur = getDateTimeByMs(lastShowTimeStamp);
        var milliseconds = list.elementAt(index).sendTime!;
        var next = getDateTimeByMs(milliseconds);
        if (next.difference(cur).inMinutes > 5) {
          lastShowTimeStamp = milliseconds;
          list.elementAt(index).exMap['showTime'] = true;
        }
      }
    }
    return list;
  }

  static String getChatTimeline(int ms, [String formatToday = 'HH:mm']) {
    final dateTime = DateTime.fromMillisecondsSinceEpoch(ms);
    final languageCode = Get.locale?.languageCode ?? 'zh';
    final isChinese = languageCode == 'zh';
    final now = DateTime.now();
    final formatter = DateFormat(formatToday);

    final difference = now.difference(dateTime);

    if (difference.inMinutes < 1 && difference.inSeconds >= 0) {
      return isChinese ? '刚刚' : 'Just now';
    }

    if (isSameDay(dateTime, now)) {
      return formatter.format(
        dateTime,
      );
    }

    final yesterday = now.subtract(Duration(days: 1));

    if (isSameDay(dateTime, yesterday)) {
      return isChinese
          ? '昨天 ${formatter.format(dateTime)}'
          : 'Yesterday ${formatter.format(dateTime)}';
    }

    if (isSameWeek(dateTime, now)) {
      final weekDay = DateFormat('EEEE').format(dateTime);
      final weekDayChinese = {
        'Monday': StrRes.monday,
        'Tuesday': StrRes.tuesday,
        'Wednesday': StrRes.wednesday,
        'Thursday': StrRes.thursday,
        'Friday': StrRes.friday,
        'Saturday': StrRes.saturday,
        'Sunday': StrRes.sunday,
      };
      return '${isChinese ? weekDayChinese[weekDay]! : weekDay} ${formatter.format(dateTime)}';
    }

    if (dateTime.year == now.year) {
      final dateFormat = isChinese ? 'MM月dd HH:mm' : 'MM/dd HH:mm';
      return DateFormat(dateFormat).format(dateTime);
    }

    final dateFormat = isChinese ? 'yyyy年MM月dd HH:mm' : 'yyyy/MM/dd HH:mm';
    return DateFormat(dateFormat).format(dateTime);
  }

  static bool isSameDay(DateTime date1, DateTime date2) {
    return date1.year == date2.year &&
        date1.month == date2.month &&
        date1.day == date2.day;
  }

  static bool isSameWeek(DateTime date1, DateTime date2) {
    final weekStart = date2.subtract(Duration(days: date2.weekday - 1));
    final weekEnd = weekStart.add(Duration(days: 6));
    return date1.isAfter(weekStart.subtract(Duration(days: 1))) &&
        date1.isBefore(weekEnd.add(Duration(days: 1)));
  }

  static String getCallTimeline(int milliseconds) {
    if (DateUtil.yearIsEqualByMs(milliseconds, DateUtil.getNowDateMs())) {
      return formatDateMs(milliseconds, format: 'MM/dd');
    } else {
      return formatDateMs(milliseconds, format: 'yyyy/MM/dd');
    }
  }

  static DateTime getDateTimeByMs(int ms, {bool isUtc = false}) {
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: isUtc);
  }

  static String formatDateMs(int ms, {bool isUtc = false, String? format}) {
    return DateUtil.formatDateMs(ms, format: format, isUtc: isUtc);
  }

  static String seconds2HMS(int seconds) {
    int h = 0;
    int m = 0;
    int s = 0;
    int temp = seconds % 3600;
    if (seconds > 3600) {
      h = seconds ~/ 3600;
      if (temp != 0) {
        if (temp > 60) {
          m = temp ~/ 60;
          if (temp % 60 != 0) {
            s = temp % 60;
          }
        } else {
          s = temp;
        }
      }
    } else {
      m = seconds ~/ 60;
      if (seconds % 60 != 0) {
        s = seconds % 60;
      }
    }
    if (h == 0) {
      return '${m < 10 ? '0$m' : m}:${s < 10 ? '0$s' : s}';
    }
    return "${h < 10 ? '0$h' : h}:${m < 10 ? '0$m' : m}:${s < 10 ? '0$s' : s}";
  }

  /// 消息按时间线分组
  static Map<String, List<Message>> groupingMessage(List<Message> list) {
    var languageCode = Get.locale?.languageCode ?? 'zh';
    var group = <String, List<Message>>{};
    for (var message in list) {
      var dateTime = DateTime.fromMillisecondsSinceEpoch(message.sendTime!);
      String dateStr;
      if (DateUtil.isToday(message.sendTime!)) {
        // 今天
        dateStr = languageCode == 'zh' ? '今天' : 'Today';
      } else if (DateUtil.isWeek(message.sendTime!)) {
        // 本周
        dateStr = languageCode == 'zh' ? '本周' : 'This Week';
      } else if (dateTime.isThisMonth) {
        //当月
        dateStr = languageCode == 'zh' ? '这个月' : 'This Month';
      } else {
        // 按年月
        dateStr = DateUtil.formatDate(dateTime, format: 'yyyy/MM');
      }
      group[dateStr] = (group[dateStr] ?? <Message>[])..add(message);
    }
    return group;
  }

  static String mutedTime(int mss) {
    int days = mss ~/ (60 * 60 * 24);
    int hours = (mss % (60 * 60 * 24)) ~/ (60 * 60);
    int minutes = (mss % (60 * 60)) ~/ 60;
    int seconds = mss % 60;
    return "${_combTime(days, StrRes.day)}${_combTime(hours, StrRes.hours)}${_combTime(minutes, StrRes.minute)}${_combTime(seconds, StrRes.seconds)}";
  }

  static String _combTime(int value, String unit) =>
      value > 0 ? '$value$unit' : '';

  /// 搜索聊天内容显示规则
  static String calContent({
    required String content,
    required String key,
    required TextStyle style,
    required double usedWidth,
  }) {
    var size = calculateTextSize(content, style);
    var lave = 1.sw - usedWidth;
    if (size.width < lave) {
      return content;
    }
    var index = content.indexOf(key);
    if (index == -1 || index > content.length - 1) return content;
    var start = content.substring(0, index);
    var end = content.substring(index);
    var startSize = calculateTextSize(start, style);
    var keySize = calculateTextSize(key, style);
    if (startSize.width + keySize.width > lave) {
      if (index - 4 > 0) {
        return "...${content.substring(index - 4)}";
      } else {
        return "...$end";
      }
    } else {
      return content;
    }
  }

  // Here it is!
  static Size calculateTextSize(
    String text,
    TextStyle style, {
    int maxLines = 1,
    double maxWidth = double.infinity,
  }) {
    final TextPainter textPainter = TextPainter(
        text: TextSpan(text: text, style: style),
        maxLines: maxLines,
        textDirection: TextDirection.ltr)
      ..layout(minWidth: 0, maxWidth: maxWidth);
    return textPainter.size;
  }

  static TextPainter getTextPainter(
    String text,
    TextStyle style, {
    int maxLines = 1,
    double maxWidth = double.infinity,
  }) =>
      TextPainter(
          text: TextSpan(text: text, style: style),
          maxLines: maxLines,
          textDirection: TextDirection.ltr)
        ..layout(minWidth: 0, maxWidth: maxWidth);

  static bool isUrlValid(String? url) {
    if (null == url || url.isEmpty) {
      return false;
    }
    return url.startsWith("http://") || url.startsWith("https://");
  }

  static bool isValidUrl(String? urlString) {
    if (null == urlString || urlString.isEmpty) {
      return false;
    }
    Uri? uri = Uri.tryParse(urlString);
    if (uri != null && uri.hasScheme && uri.hasAuthority) {
      return true;
    }
    return false;
  }

  static String getGroupMemberShowName(GroupMembersInfo membersInfo) {
    return membersInfo.userID == OpenIM.iMManager.userID
        ? StrRes.you
        : membersInfo.nickname!;
  }

  static String getShowName(String? userID, String? nickname) {
    return (userID == OpenIM.iMManager.userID
            ? OpenIM.iMManager.userInfo.nickname
            : nickname) ??
        '';
  }

  static String? parseNtf(
    Message message, {
    bool isConversation = false,
  }) =>
      _MessageParseUtils.parseNtf(message, isConversation: isConversation);
  static String parseMsg(
    Message message, {
    bool isConversation = false,
    bool replaceIdToNickname = false,
  }) =>
      _MessageParseUtils.parseMsg(message,
          isConversation: isConversation,
          replaceIdToNickname: replaceIdToNickname);
  static dynamic parseCustomMessage(Message message) =>
      _MessageParseUtils.parseCustomMessage(message);
  static Map<String, String> getAtMapping(
    Message message,
    Map<String, String> newMapping,
  ) =>
      _MessageParseUtils.getAtMapping(message, newMapping);
  static String getAtNickname(String atUserID, String atNickname) =>
      _MessageParseUtils.getAtNickname(atUserID, atNickname);
  static void previewUrlPicture(
    List<MediaSource> sources, {
    int currentIndex = 0,
    String? heroTag,
  }) =>
      _PreviewUtils.previewUrlPicture(sources,
          currentIndex: currentIndex, heroTag: heroTag);
  static void previewCustomFace(Message message) =>
      _PreviewUtils.previewCustomFace(message);
  static void previewPicture(
    Message message, {
    List<Message> allList = const [],
  }) =>
      _PreviewUtils.previewPicture(message, allList: allList);
  static void previewVideo(Message message) =>
      _PreviewUtils.previewVideo(message);
  static Future<void> _initCachePathMap() => _PreviewUtils._initCachePathMap();
  static Future<void> _saveCachePathMap() => _PreviewUtils._saveCachePathMap();
  static Future<String> _getUniqueCachePath(String dir, String? fileName) =>
      _PreviewUtils._getUniqueCachePath(dir, fileName);
  static Future<void> previewFile(Message message) =>
      _PreviewUtils.previewFile(message);
  static void _previewOrOpenFile(
          String path, String? fileName, Message message) =>
      _PreviewUtils._previewOrOpenFile(path, fileName, message);
  static Future previewMediaFile(
          {required BuildContext context,
          required int currentIndex,
          required List<Message> mediaMessages,
          bool muted = false,
          bool Function(int)? onAutoPlay,
          ValueChanged<int>? onPageChanged,
          bool onlySave = false,
          ValueChanged<OperateType>? onOperate}) =>
      _PreviewUtils.previewMediaFile(
          context: context,
          currentIndex: currentIndex,
          mediaMessages: mediaMessages,
          muted: muted,
          onAutoPlay: onAutoPlay,
          onPageChanged: onPageChanged,
          onlySave: onlySave,
          onOperate: onOperate);
  static void saveImage(BuildContext ctx, String url) =>
      _PreviewUtils.saveImage(ctx, url);
  static Future<void> openFileByOtherApp(String path) =>
      _PreviewUtils.openFileByOtherApp(path);
  static void previewLocation(Message message) =>
      _PreviewUtils.previewLocation(message);
  static void previewMergeMessage(Message message,
          {Function(Message)? meetingItemClick}) =>
      _PreviewUtils.previewMergeMessage(message,
          meetingItemClick: meetingItemClick);
  static void previewCarteMessage(
    Message message,
    Function(UserInfo userInfo)? onViewUserInfo,
  ) =>
      _PreviewUtils.previewCarteMessage(message, onViewUserInfo);
  static void parseClickEvent(
    Message message, {
    List<Message> messageList = const [],
    Function(UserInfo userInfo)? onViewUserInfo,
    Function(Message msg)? meetingItemClick,
    VoidCallback? onForward,
    bool onlySave = false,
  }) =>
      _PreviewUtils.parseClickEvent(message,
          messageList: messageList,
          onViewUserInfo: onViewUserInfo,
          meetingItemClick: meetingItemClick,
          onForward: onForward,
          onlySave: onlySave);
  static Future<bool> isExitFile(String? path) =>
      _PreviewUtils.isExitFile(path);
  static String? getMediaType(final String filePath) =>
      _PreviewUtils.getMediaType(filePath);
  static String formatBytes(int bytes) => _PreviewUtils.formatBytes(bytes);
  static bool allowImageType(String? mimeType) =>
      _PreviewUtils.allowImageType(mimeType);
  static bool allowVideoType(String? mimeType) =>
      _PreviewUtils.allowVideoType(mimeType);
  static String fileIcon(String fileName) => _PreviewUtils.fileIcon(fileName);
  static String createSummary(Message message) {
    return '${message.senderNickname}：${parseMsg(message, replaceIdToNickname: true)}';
  }

  static List<UserInfo>? convertSelectContactsResultToUserInfo(result) {
    if (result is Map) {
      final checkedList = <UserInfo>[];
      final values = result.values;
      for (final value in values) {
        if (value is ISUserInfo) {
          checkedList.add(UserInfo.fromJson(value.toJson()));
        } else if (value is UserFullInfo) {
          checkedList.add(UserInfo.fromJson(value.toJson()));
        } else if (value is FriendInfo) {
          checkedList.add(UserInfo.fromJson(value.toJson()));
        } else if (value is UserInfo) {
          checkedList.add(value);
        } else if (value is MemberUser) {
          checkedList.add(UserInfo.fromJson(value.user.toMap()));
        } else if (value is Agent) {
          checkedList.add(UserInfo.fromJson(value.toJson()));
        }
      }
      return checkedList;
    }
    return null;
  }

  static List<String>? convertSelectContactsResultToUserID(result) {
    if (result is Map) {
      final checkedList = <String>[];
      final values = result.values;
      for (final value in values) {
        if (value is UserInfo ||
            value is FriendInfo ||
            value is UserFullInfo ||
            value is ISUserInfo) {
          checkedList.add(value.userID!);
        } else if (value is MemberUser) {
          checkedList.add(value.user.userId);
        } else if (value is Agent) {
          checkedList.add(value.userID!);
        }
      }
      return checkedList;
    }
    return null;
  }

  static Map<String, dynamic>? convertCheckedListToMap(
      List<dynamic>? checkedList) {
    if (null == checkedList) return null;
    final checkedMap = <String, dynamic>{};
    for (var item in checkedList) {
      if (item is ConversationInfo) {
        checkedMap[item.isSingleChat ? item.userID! : item.groupID!] = item;
      } else if (item is UserInfo ||
          item is UserFullInfo ||
          item is ISUserInfo ||
          item is FriendInfo) {
        checkedMap[item.userID!] = item;
      } else if (item is GroupInfo) {
        checkedMap[item.groupID] = item;
      } else if (item is TagInfo) {
        checkedMap[item.tagID!] = item;
      } else if (item is MemberUser) {
        checkedMap[item.user.userId] = item;
      } else if (item is Agent) {
        checkedMap[item.userID!] = item;
      }
    }
    return checkedMap;
  }

  static List<Map<String, String?>> convertCheckedListToForwardObj(
      List<dynamic> checkedList) {
    final map = <Map<String, String?>>[];
    for (var item in checkedList) {
      if (item is UserInfo ||
          item is UserFullInfo ||
          item is ISUserInfo ||
          item is FriendInfo ||
          item is PublicUserInfo) {
        map.add({'nickname': item.nickname, 'faceURL': item.faceURL});
      } else if (item is GroupInfo) {
        map.add({'nickname': item.groupName, 'faceURL': item.faceURL});
      } else if (item is ConversationInfo) {
        map.add({'nickname': item.showName, 'faceURL': item.faceURL});
      } else if (item is MemberUser) {
        map.add({'nickname': item.user.userId, 'faceURL': item.user.faceUrl});
      } else if (item is Agent) {
        map.add({'nickname': item.nickname, 'faceURL': item.faceURL});
      }
    }
    return map;
  }

  static String? convertCheckedToUserID(dynamic info) {
    if (info is UserInfo ||
        info is UserFullInfo ||
        info is ISUserInfo ||
        info is FriendInfo) {
      return info.userID;
    } else if (info is ConversationInfo) {
      return info.userID;
    } else if (info is MemberUser) {
      return info.user.userId;
    } else if (info is Agent) {
      return info.userID;
    }

    return null;
  }

  static String? convertCheckedToGroupID(dynamic info) {
    if (info is GroupInfo) {
      return info.groupID;
    } else if (info is ConversationInfo) {
      return info.groupID;
    } else if (info is MemberUser) {
      return info.user.userId;
    } else if (info is Agent) {
      return info.userID;
    }
    return null;
  }

  static List<Map<String, String?>> convertCheckedListToShare(
      Iterable<dynamic> checkedList) {
    final map = <Map<String, String?>>[];
    for (var item in checkedList) {
      if (item is UserInfo ||
          item is UserFullInfo ||
          item is ISUserInfo ||
          item is FriendInfo) {
        map.add({'userID': item.userID, 'groupID': null});
      } else if (item is GroupInfo) {
        map.add({'userID': null, 'groupID': item.groupID});
      } else if (item is ConversationInfo) {
        map.add({'userID': item.userID, 'groupID': item.groupID});
      } else if (item is MemberUser) {
        map.add({'userID': item.user.userId, 'groupID': null});
      } else if (item is Agent) {
        map.add({'userID': item.userID, 'groupID': null});
      }
    }
    return map;
  }

  static String getWorkMomentsTimeline(int ms) {
    final locTimeMs = DateTime.now().millisecondsSinceEpoch;
    final languageCode = Get.locale?.languageCode ?? 'zh';
    final isZH = languageCode == 'zh';

    if (DateUtil.isToday(ms, locMs: locTimeMs)) {
      return isZH ? '今天' : 'Today';
    }

    if (DateUtil.isYesterdayByMs(ms, locTimeMs)) {
      return isZH ? '昨天' : 'Yesterday';
    }

    if (DateUtil.isWeek(ms, locMs: locTimeMs)) {
      return DateUtil.getWeekdayByMs(ms, languageCode: languageCode);
    }

    if (DateUtil.yearIsEqualByMs(ms, locTimeMs)) {
      return formatDateMs(ms, format: isZH ? 'MM月dd' : 'MM/dd');
    }

    return formatDateMs(ms, format: isZH ? 'yyyy年MM月dd' : 'yyyy/MM/dd');
  }

  static Future<bool> checkingBiometric(LocalAuthentication auth) =>
      auth.authenticate(
        localizedReason: '扫描您的指纹（或面部或其他）以进行身份验证',
        options: const AuthenticationOptions(
          // stickyAuth: true,
          biometricOnly: true,
        ),
        authMessages: <AuthMessages>[
          const AndroidAuthMessages(
            cancelButton: '不，谢谢',
            biometricNotRecognized: '未能识别。 再试一次。',
            biometricHint: '验证身份',
            biometricSuccess: '成功',
            biometricRequiredTitle: '需要身份验证',
            goToSettingsDescription: "您的设备上未设置生物认证。 去设置 > 安全以添加生物识别身份验证。",
            goToSettingsButton: '前往设置',
            deviceCredentialsRequiredTitle: '需要设备凭据',
            deviceCredentialsSetupDescription: '需要设备凭据',
            signInTitle: '需要身份验证',
          ),
          const IOSAuthMessages(
            cancelButton: '不，谢谢',
            goToSettingsButton: '前往设置',
            goToSettingsDescription: '您的设备上未设置生物认证。 请启用手机上的Touch ID或Face ID。',
            lockOut: '生物认证被禁用。 请锁定和解锁您的屏幕以启用它。',
          ),
        ],
      );

  static String safeTrim(String text) {
    String pattern = '(${[regexAt, regexAtAll].join('|')})';
    RegExp regex = RegExp(pattern);
    Iterable<Match> matches = regex.allMatches(text);
    int? start;
    int? end;
    for (Match match in matches) {
      String? matchText = match.group(0);
      start ??= match.start;
      end = match.end;
      Logger.print("Matched: $matchText  start: $start  end: $end");
    }
    if (null != start && null != end) {
      final startStr = text.substring(0, start).trimLeft();
      final middleStr = text.substring(start, end);
      final endStr = text.substring(end).trimRight();
      return '$startStr$middleStr$endStr';
    }
    return text.trim();
  }

  static String getTimeFormat1() {
    bool isZh = Get.locale!.languageCode.toLowerCase().contains("zh");
    return isZh ? 'yyyy年MM月dd日' : 'yyyy/MM/dd';
  }

  static String getTimeFormat2() {
    bool isZh = Get.locale!.languageCode.toLowerCase().contains("zh");
    return isZh ? 'yyyy年MM月dd日 HH时mm分' : 'yyyy/MM/dd HH:mm';
  }

  static String getTimeFormat3() {
    bool isZh = Get.locale!.languageCode.toLowerCase().contains("zh");
    return isZh ? 'MM月dd日 HH时mm分' : 'MM/dd HH:mm';
  }

  static bool isValidPassword(String password) => RegExp(
        // r'^(?=.*[A-Z])(?=.*[a-z])(?=.*\d)(?=.*[@#$%^&+=!.])(?=.{6,20}$)',
        // r'^(?=.*[A-Z])(?=.*[a-z])(?=.*\d)[A-Za-z\d]{6,20}$',
        // r'^(?=.*[a-zA-Z])(?=.*\d)[a-zA-Z\d]{6,20}$',
        r'^(?=.*[A-Za-z])(?=.*\d)[A-Za-z\d\S]{6,20}$',
      ).hasMatch(password);

  static TextInputFormatter getPasswordFormatter() =>
      FilteringTextInputFormatter.allow(
        // RegExp(r'[a-zA-Z0-9]'),
        RegExp(r'[a-zA-Z0-9\S]'),
      );

  /// Request permission to run in background.
  ///
  /// Android only. If platform is not android, do nothing.
  ///
  /// [title] is the title of notification.
  ///
  /// [text] is the text of notification.
  ///
  /// [isRetry] is whether this is a retry request.
  /// If [isRetry] is true, the request is retried once after 1 second.
  ///
  /// If [isRetry] is false, the request is retried once after 1 second if an error occurs.
  static Future requestBackgroundPermission(
      {required String title,
      required String text,
      bool isRetry = false}) async {
    if (!PlatformCaps.isAndroid) {
      return;
    }
    try {
      bool hasPermissions = await FlutterBackground.hasPermissions;
      if (!isRetry) {
        hasPermissions = await FlutterBackground.initialize(
          androidConfig: FlutterBackgroundAndroidConfig(
              notificationTitle: title,
              notificationText: text,
              notificationImportance: AndroidNotificationImportance.normal,
              notificationIcon:
                  const AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
              shouldRequestBatteryOptimizationsOff: false,
              showBadge: false),
        );
      }
      if (hasPermissions && !FlutterBackground.isBackgroundExecutionEnabled) {
        await FlutterBackground.enableBackgroundExecution();
      }
    } catch (e) {
      if (!isRetry) {
        return await Future<void>.delayed(
            const Duration(seconds: 1),
            () => requestBackgroundPermission(
                title: title, text: text, isRetry: true));
      }
    }
  }

  static Future<bool> disableBackgroundExecution() async {
    if (!PlatformCaps.isAndroid) {
      throw UnsupportedError(
          'Background execution is only supported on Android.');
    }

    if (!FlutterBackground.isBackgroundExecutionEnabled) {
      return false;
    }

    return FlutterBackground.disableBackgroundExecution();
  }

  static final Map<String, int> _voiceMessageClickMap = {};
  static const String _voiceMessageClickKey = 'voice_message_clicks';

  static Future<void> initVoiceMessageClickMap() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final String? data = prefs.getString(_voiceMessageClickKey);
      if (data != null) {
        final Map<String, dynamic> decoded = json.decode(data);
        _voiceMessageClickMap.addAll(Map<String, int>.from(decoded));
        Logger.print('Loaded voice message click map: $_voiceMessageClickMap');
      }
    } catch (e) {
      Logger.print('Error loading voice message click map: $e');
    }
  }

  static Future<void> _saveVoiceMessageClickMap() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _voiceMessageClickKey, json.encode(_voiceMessageClickMap));
    } catch (e) {
      Logger.print('Error saving voice message click map: $e');
    }
  }

  static void recordVoiceMessageClick(String messageId) {
    _voiceMessageClickMap[messageId] = DateTime.now().millisecondsSinceEpoch;
    _saveVoiceMessageClickMap();
  }

  static bool isVoiceMessageClicked(String messageId) {
    return _voiceMessageClickMap.containsKey(messageId);
  }

  static int? getVoiceMessageClickTime(String messageId) {
    return _voiceMessageClickMap[messageId];
  }

  static Future<void> clearAllVoiceMessageClickRecords() async {
    _voiceMessageClickMap.clear();
    await _saveVoiceMessageClickMap();
  }

  static Future<void> clearVoiceMessageClickRecord(String messageId) async {
    _voiceMessageClickMap.remove(messageId);
    await _saveVoiceMessageClickMap();
  }
}

extension PlatformExt on Platform {
  static bool get isMobile =>
      !kIsWeb && (PlatformCaps.isIOS || PlatformCaps.isAndroid);

  static bool get isDesktop =>
      PlatformCaps.isLinux || PlatformCaps.isMacOS || PlatformCaps.isWindows;
}
