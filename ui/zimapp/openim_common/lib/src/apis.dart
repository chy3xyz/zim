import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:zim_sdk/zim_sdk.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';
import 'package:sprintf/sprintf.dart';

class Apis {
  static Options get imTokenOptions =>
      Options(headers: {'token': DataSp.imToken});

  static Options get chatTokenOptions =>
      Options(headers: {'token': DataSp.chatToken});

  static StreamController kickoffController = StreamController<int>.broadcast();

  static void _kickoff(int? errCode) {
    if (errCode == 1501 ||
        errCode == 1503 ||
        errCode == 1504 ||
        errCode == 1505) {
      kickoffController.sink.add(errCode);
    }
  }

  /// login
  static Future<LoginCertificate> login({
    String? areaCode,
    String? phoneNumber,
    String? account,
    String? email,
    String? password,
    String? verificationCode,
  }) async {
    try {
      var data = await HttpUtil.post(Urls.login, data: {
        "areaCode": areaCode,
        'account': account,
        'phoneNumber': phoneNumber,
        'email': email,
        'password': password,
        'platform': IMUtils.getPlatform(),
        'verifyCode': verificationCode,
      });
      final cert = LoginCertificate.fromJson(data!);
      ApiService().setToken(cert.imToken);

      return cert;
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return Future.error(e);
    }
  }

  static Future<LoginCertificate> thirdPartyLogin({
    required String provider,
    required String token,
    bool? isRegister,
  }) async {
    try {
      String url = '';

      if (provider == 'google') {
        url = Urls.thirdPartyAutoLogin;
      } else {
        url =
            isRegister != true ? Urls.thirdPartyRegister : Urls.thirdPartyLogin;
      }

      var data = await HttpUtil.post(url, data: {
        'endpoint': provider,
        'token': provider == 'google' ? token : null,
        'state': provider == 'github' ? token : null,
        'platform': IMUtils.getPlatform(),
      });
      final cert = LoginCertificate.fromJson(data!);
      ApiService().setToken(cert.imToken);

      return cert;
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return Future.error(e);
    }
  }

  /// register
  static Future<LoginCertificate> register({
    required String nickname,
    required String password,
    String? faceURL,
    String? areaCode,
    String? phoneNumber,
    String? email,
    String? account,
    int birth = 0,
    int gender = 1,
    required String verificationCode,
    String? invitationCode,
  }) async {
    try {
      var data = await HttpUtil.post(Urls.register, data: {
        'deviceID': DataSp.getDeviceID(),
        'verifyCode': verificationCode,
        'platform': IMUtils.getPlatform(),
        'invitationCode': invitationCode,
        'autoLogin': true,
        'user': {
          "nickname": nickname,
          "faceURL": faceURL,
          'birth': birth,
          'gender': gender,
          'email': email,
          "areaCode": areaCode,
          'phoneNumber': phoneNumber,
          'account': account,
          'password': password,
        },
      });

      final cert = LoginCertificate.fromJson(data!);
      ApiService().setToken(cert.imToken);

      return cert;
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return Future.error(e);
    }
  }

  static Future deleteAccount(List<String> userIDs) async {
    try {
      await HttpUtil.post(
        Urls.deleteAccount,
        data: {
          'userIDs': userIDs,
        },
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);
    }
  }

  /// reset password
  static Future<dynamic> resetPassword({
    String? areaCode,
    String? phoneNumber,
    String? email,
    required String password,
    required String verificationCode,
  }) async {
    try {
      return HttpUtil.post(
        Urls.resetPwd,
        data: {
          "areaCode": areaCode,
          'phoneNumber': phoneNumber,
          'email': email,
          'password': password,
          'verifyCode': verificationCode,
          'platform': IMUtils.getPlatform(),
          // 'operationID': operationID,
        },
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);
    }
  }

  /// change password
  static Future<bool> changePassword({
    required String userID,
    required String currentPassword,
    required String newPassword,
  }) async {
    try {
      await HttpUtil.post(
        Urls.changePwd,
        data: {
          "userID": userID,
          'currentPassword': currentPassword,
          'newPassword': newPassword,
          'platform': IMUtils.getPlatform(),
          // 'operationID': operationID,
        },
        options: chatTokenOptions,
      );
      return true;
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return false;
    }
  }

  /// change password to b
  static Future<bool> changePasswordOfB({
    required String newPassword,
  }) async {
    try {
      await HttpUtil.post(
        Urls.resetPwd,
        data: {
          'password': newPassword,
          'platform': IMUtils.getPlatform(),
        },
        options: chatTokenOptions,
      );
      return true;
    } catch (e) {
      return false;
    }
  }

  /// update user info
  static Future<dynamic> updateUserInfo({
    required String userID,
    String? account,
    String? phoneNumber,
    String? areaCode,
    String? email,
    String? nickname,
    String? faceURL,
    int? gender,
    int? birth,
    int? level,
    int? allowAddFriend,
    int? allowBeep,
    int? allowVibration,
  }) async {
    try {
      Map<String, dynamic> param = {'userID': userID};
      void put(String key, dynamic value) {
        if (null != value) {
          param[key] = value;
        }
      }

      put('account', account);
      put('phoneNumber', phoneNumber);
      put('areaCode', areaCode);
      put('email', email);
      put('nickname', nickname);
      put('faceURL', faceURL);
      put('gender', gender);
      put('gender', gender);
      put('level', level);
      put('birth', birth);
      put('allowAddFriend', allowAddFriend);
      put('allowBeep', allowBeep);
      put('allowVibration', allowVibration);

      return HttpUtil.post(
        Urls.updateUserInfo,
        data: {
          ...param,
          'platform': IMUtils.getPlatform(),
          // 'operationID': operationID,
        },
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);
    }
  }

  static Future<List<FriendInfo>> searchFriendInfo(
    String keyword, {
    int pageNumber = 1,
    int showNumber = 10,
    bool showErrorToast = true,
  }) async {
    try {
      final data = await HttpUtil.post(
        Urls.searchFriendInfo,
        data: {
          'pagination': {'pageNumber': pageNumber, 'showNumber': showNumber},
          'keyword': keyword,
        },
        options: chatTokenOptions,
        showErrorToast: showErrorToast,
      );
      if (data['users'] is List) {
        return (data['users'] as List)
            .map((e) => FriendInfo.fromJson(e))
            .toList();
      }
      return [];
    } catch (e, s) {
      _catchErrorHelper(e, s);

      rethrow;
    }
  }

  static Future<List<UserFullInfo>?> getUserFullInfo({
    int pageNumber = 0,
    int showNumber = 10,
    required List<String> userIDList,
  }) async {
    try {
      final data = await HttpUtil.post(
        Urls.getUsersFullInfo,
        data: {
          'pagination': {'pageNumber': pageNumber, 'showNumber': showNumber},
          'userIDs': userIDList,
          'platform': IMUtils.getPlatform(),
          // 'operationID': operationID,
        },
        options: chatTokenOptions,
      );
      if (data['users'] is List) {
        return (data['users'] as List)
            .map((e) => UserFullInfo.fromJson(e))
            .toList();
      }
      return null;
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return [];
    }
  }

  static Future<List<UserFullInfo>?> searchUserFullInfo({
    required String content,
    int pageNumber = 1,
    int showNumber = 10,
  }) async {
    try {
      final data = await HttpUtil.post(
        Urls.searchUserFullInfo,
        data: {
          'pagination': {'pageNumber': pageNumber, 'showNumber': showNumber},
          'keyword': content,
          // 'operationID': operationID,
        },
        options: chatTokenOptions,
      );
      if (data['users'] is List) {
        return (data['users'] as List)
            .map((e) => UserFullInfo.fromJson(e))
            .toList();
      }
      return null;
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return [];
    }
  }

  static Future<UserFullInfo?> queryMyFullInfo() async {
    final list = await Apis.getUserFullInfo(
      userIDList: [OpenIM.iMManager.userID],
    );
    return list?.firstOrNull;
  }

  /// 获取验证码
  /// [usedFor] 1：注册，2：重置密码 3：登录
  static Future<bool> requestVerificationCode({
    String? areaCode,
    String? phoneNumber,
    String? email,
    required int usedFor,
    String? invitationCode,
  }) async {
    return HttpUtil.post(
      Urls.getVerificationCode,
      data: {
        "areaCode": areaCode,
        "phoneNumber": phoneNumber,
        "email": email,
        'usedFor': usedFor,
        'invitationCode': invitationCode
      },
    ).then((value) {
      IMViews.showToast(StrRes.sentSuccessfully);
      return true;
    }).catchError((e, s) {
      Logger.print('e:$e s:$s');
      return false;
    });
  }

  /// 校验验证码
  static Future<dynamic> checkVerificationCode({
    String? areaCode,
    String? phoneNumber,
    String? email,
    required String verificationCode,
    required int usedFor,
    String? invitationCode,
  }) {
    return HttpUtil.post(
      Urls.checkVerificationCode,
      data: {
        "phoneNumber": phoneNumber,
        "areaCode": areaCode,
        "email": email,
        "verifyCode": verificationCode,
        "usedFor": usedFor,
        // 'operationID': operationID,
        'invitationCode': invitationCode
      },
    );
  }

  /// Pgyer update-check credentials, injected at build time.
  ///
  /// The OpenIM demo keys are intentionally not committed. Provide both via
  /// `--dart-define=PGYER_API_KEY=...` / `--dart-define=PGYER_APP_KEY=...`
  /// when building a distribution that should check for Pgyer updates.
  static const String pgyerApiKey = String.fromEnvironment('PGYER_API_KEY');
  static const String pgyerAppKey = String.fromEnvironment('PGYER_APP_KEY');

  /// True when both Pgyer values were injected at build time.
  static bool get pgyerConfigured =>
      pgyerApiKey.isNotEmpty && pgyerAppKey.isNotEmpty;

  /// 蒲公英更新检测
  ///
  /// Returns null (treated as "no update" by callers) without any network
  /// request when [pgyerConfigured] is false.
  static Future<UpgradeInfoV2?> checkUpgradeV2() async {
    if (!pgyerConfigured) {
      debugPrint(
        'Pgyer update check disabled: PGYER_API_KEY/PGYER_APP_KEY not set.',
      );
      return null;
    }

    final resp = await dio.post<Map<String, dynamic>>(
      'https://www.pgyer.com/apiv2/app/check',
      options: Options(
        contentType: 'application/x-www-form-urlencoded',
      ),
      data: {
        '_api_key': pgyerApiKey,
        'appKey': pgyerAppKey,
      },
    );
    final map = resp.data ?? const <String, dynamic>{};
    if (map['code'] == 0) {
      return UpgradeInfoV2.fromJson(map['data']);
    }
    throw map;
  }

  /// discoverPageURL
  /// ordinaryUserAddFriend,
  /// bossUserID,
  /// adminURL ,
  /// allowSendMsgNotFriend
  /// needInvitationCodeRegister
  /// robots
  static Future<Map<String, dynamic>> getClientConfig() async {
    return {
      'discoverPageURL': Config.discoverPageUrl,
      'allowSendMsgNotFriend': Config.allowSendMsgNotFriend
    };
  }

  /// 查询tag组
  static Future<TagGroup> getUserTags({String? userID}) => HttpUtil.post(
        Urls.getUserTags,
        data: {'userID': userID},
        options: chatTokenOptions,
      ).then((value) => TagGroup.fromJson(value));

  /// 创建tag
  static createTag({
    required String tagName,
    required List<String> userIDList,
  }) {
    try {
      return HttpUtil.post(
        Urls.createTag,
        data: {'tagName': tagName, 'userIDs': userIDList},
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return null;
    }
  }

  /// 创建tag
  static deleteTag({required String tagID}) {
    try {
      return HttpUtil.post(
        Urls.deleteTag,
        data: {'tagID': tagID},
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return null;
    }
  }

  /// 创建tag
  static updateTag({
    required String tagID,
    required String name,
    required List<String> increaseUserIDList,
    required List<String> reduceUserIDList,
  }) {
    try {
      return HttpUtil.post(
        Urls.updateTag,
        data: {
          'tagID': tagID,
          'name': name,
          'addUserIDs': increaseUserIDList,
          'delUserIDs': reduceUserIDList,
        },
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return null;
    }
  }

  /// 下发tag通知
  static sendTagNotification({
    // required int contentType,
    TextElem? textElem,
    SoundElem? soundElem,
    PictureElem? pictureElem,
    VideoElem? videoElem,
    FileElem? fileElem,
    CardElem? cardElem,
    LocationElem? locationElem,
    List<String> tagIDList = const [],
    List<String> userIDList = const [],
    List<String> groupIDList = const [],
  }) async {
    try {
      return HttpUtil.post(
        Urls.sendTagNotification,
        data: {
          'tagIDs': tagIDList,
          'userIDs': userIDList,
          'groupIDs': groupIDList,
          'senderPlatformID': IMUtils.getPlatform(),
          'content': json.encode({
            'data': json.encode({
              "customType": CustomMessageType.tag,
              "data": {
                // 'contentType': contentType,
                'pictureElem': pictureElem?.toJson(),
                'videoElem': videoElem?.toJson(),
                'fileElem': fileElem?.toJson(),
                'cardElem': cardElem?.toJson(),
                'locationElem': locationElem?.toJson(),
                'soundElem': soundElem?.toJson(),
                'textElem': textElem?.toJson(),
              },
            }),
            'extension': '',
            'description': '',
          }),
        },
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return null;
    }
  }

  /// 获取tag通知列表
  static Future<List<TagNotification>> getTagNotificationLog({
    String? userID,
    required int pageNumber,
    required int showNumber,
  }) async {
    try {
      final result = await HttpUtil.post(
        Urls.getTagNotificationLog,
        data: {
          'userID': userID,
          'pagination': {'pageNumber': pageNumber, 'showNumber': showNumber},
        },
        options: chatTokenOptions,
      );
      final list = result['tagSendLogs'];
      if (list is List) {
        return list.map((e) => TagNotification.fromJson(e)).toList();
      }
      return [];
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return [];
    }
  }

  static delTagNotificationLog({
    required List<String> ids,
  }) {
    try {
      return HttpUtil.post(
        Urls.delTagNotificationLog,
        data: <String, dynamic>{'ids': ids},
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);
      return null;
    }
  }

  static Future _showHud<T>(Future<T> Function() asyncFunction,
      {bool show = true}) {
    return show
        ? LoadingView.singleton.wrap(asyncFunction: asyncFunction)
        : asyncFunction();
  }

  static Future meetingLogout() async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.logout,
          data: {
            'userID': DataSp.userID,
          },
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future getMeetings(Map<String, dynamic> params) async {
    try {
      if (DataSp.userID == null) {
        return null;
      }
      final result = await _showHud(
        () => ApiService().post(
          Urls.getMeetings,
          data: params,
        ),
        show: false,
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future getMeeting(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.getMeeting,
          data: params,
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future bookingMeeting(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(Urls.booking, data: params),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future quicklyMeeting(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(Urls.quickly, data: params),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future joinMeeting(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(Urls.join, data: params),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return null;
    }
  }

  static Future createMeeting(String path, Map<String, dynamic> params) async {
    return await _showHud(
      () => ApiService().post(path, data: params),
    );
  }

  static Future getLiveKitToken(String meetingID, String userID) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.getLiveToken,
          data: {'meetingID': meetingID, 'userID': userID},
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future leaveMeeting(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.leaveMeeting,
          data: params,
        ),
        show: false,
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future endMeeting(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.endMeeting,
          data: params,
        ),
        show: false,
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future setPersonalSetting(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.setPersonalSetting,
          data: params,
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future updateMeetingSetting(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.updateSetting,
          data: params,
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future operateAllStream(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.operateAllStream,
          data: params,
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future modifyParticipantName(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.modifyParticipantName,
          data: params,
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future kickParticipant(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.kickParticipants,
          data: params,
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  static Future setMeetingHost(Map<String, dynamic> params) async {
    try {
      final result = await _showHud(
        () => ApiService().post(
          Urls.setMeetingHost,
          data: params,
        ),
      );

      return result;
    } catch (e, s) {
      _catchError(e, s);

      return Future.error(e);
    }
  }

  // ─── zim RTC meeting API (`/rtc-meeting/*`) ───
  //
  // These wrappers intentionally do not show the global loading HUD or error
  // toasts: the call page owns its loading / error states and needs the raw
  // error code (e.g. 503 when the SFU media plane is not configured).
  // Failures are normalized to [RtcApiException].

  static Future<dynamic> rtcCreateMeeting({
    required String meetingName,
    required String hostUserID,
    String? roomID,
  }) =>
      _rtcPost(Urls.rtcMeetingCreate, {
        if (roomID != null && roomID.isNotEmpty) 'roomID': roomID,
        'meetingName': meetingName,
        'hostUserID': hostUserID,
      });

  static Future<dynamic> rtcJoinMeeting({
    required String roomID,
    required String userID,
  }) =>
      _rtcPost(Urls.rtcMeetingJoin, {
        'roomID': roomID,
        'userID': userID,
      });

  static Future<dynamic> rtcMeetingInfo(String roomID) =>
      _rtcPost(Urls.rtcMeetingInfo, {'roomID': roomID});

  static Future<dynamic> rtcMeetingList() =>
      _rtcPost(Urls.rtcMeetingList, const {});

  /// Durable room roster (`/rtc-meeting/participants`). Signalling-only
  /// clients poll this while ringing to detect an answered call when no SFU
  /// media plane exists.
  static Future<dynamic> rtcMeetingParticipants(String roomID) =>
      _rtcPost(Urls.rtcMeetingParticipants, {'roomID': roomID});

  static Future<dynamic> rtcLeaveMeeting({
    required String roomID,
    required String userID,
  }) =>
      _rtcPost(Urls.rtcMeetingLeave, {
        'roomID': roomID,
        'userID': userID,
      });

  static Future<dynamic> rtcCloseMeeting({
    required String roomID,
    required String userID,
  }) =>
      _rtcPost(Urls.rtcMeetingClose, {
        'roomID': roomID,
        'userID': userID,
      });

  static Future<dynamic> rtcAcceptMeeting({
    required String roomID,
    required String userID,
    bool? video,
  }) =>
      _rtcPost(Urls.rtcMeetingAccept, {
        'roomID': roomID,
        'userID': userID,
        if (video != null) 'video': video,
      });

  static Future<dynamic> rtcRejectMeeting({
    required String roomID,
    required String userID,
    String? groupID,
  }) =>
      _rtcPost(Urls.rtcMeetingReject, {
        'roomID': roomID,
        'userID': userID,
        if (groupID != null && groupID.isNotEmpty) 'groupID': groupID,
      });

  /// Host cancels a ringing call before anyone answered. The backend fans the
  /// 1004 `signalType=5` out to participants and invitees, then closes the
  /// room. Host-only; the token identity is authoritative.
  static Future<dynamic> rtcCancelMeeting({
    required String roomID,
  }) =>
      _rtcPost(Urls.rtcMeetingCancel, {
        'roomID': roomID,
      });

  /// Rings the callees. `video` selects the media kind shown by the incoming
  /// overlay (false = voice, true = video; backend default is voice).
  /// [groupID] is echoed in the 1004 signal payload so the callee's reject can
  /// carry the group binding back to the host (group reject tip).
  static Future<dynamic> rtcInviteToMeeting({
    required String roomID,
    required List<String> userIDs,
    required bool video,
    String? groupID,
  }) =>
      _rtcPost(Urls.rtcMeetingInvite, {
        'roomID': roomID,
        'userIDs': userIDs,
        'video': video,
        if (groupID != null && groupID.isNotEmpty) 'groupID': groupID,
      });

  static Future<dynamic> rtcKickFromMeeting({
    required String roomID,
    required String userID,
  }) =>
      _rtcPost(Urls.rtcMeetingKick, {
        'roomID': roomID,
        'userID': userID,
      });

  static Future<dynamic> rtcMuteInMeeting({
    required String roomID,
    required String userID,
  }) =>
      _rtcPost(Urls.rtcMeetingMute, {
        'roomID': roomID,
        'userID': userID,
      });

  static Future<dynamic> rtcUnmuteInMeeting({
    required String roomID,
    required String userID,
  }) =>
      _rtcPost(Urls.rtcMeetingUnmute, {
        'roomID': roomID,
        'userID': userID,
      });

  static Future<dynamic> rtcMeetingVideoOn({
    required String roomID,
    required String userID,
  }) =>
      _rtcPost(Urls.rtcMeetingVideoOn, {
        'roomID': roomID,
        'userID': userID,
      });

  static Future<dynamic> rtcMeetingVideoOff({
    required String roomID,
    required String userID,
  }) =>
      _rtcPost(Urls.rtcMeetingVideoOff, {
        'roomID': roomID,
        'userID': userID,
      });

  static Future<dynamic> rtcTransferMeetingHost({
    required String roomID,
    required String oldHostUserID,
    required String newHostUserID,
  }) =>
      _rtcPost(Urls.rtcMeetingTransferHost, {
        'roomID': roomID,
        'oldHostUserID': oldHostUserID,
        'newHostUserID': newHostUserID,
      });

  static Future<dynamic> rtcSetMeetingLayout({
    required String roomID,
    required int layout,
  }) =>
      _rtcPost(Urls.rtcMeetingSetLayout, {
        'roomID': roomID,
        'layout': layout,
      });

  static Future<dynamic> rtcStartMeetingRecord(String roomID) =>
      _rtcPost(Urls.rtcMeetingRecordStart, {'roomID': roomID});

  static Future<dynamic> rtcStopMeetingRecord(String roomID) =>
      _rtcPost(Urls.rtcMeetingRecordStop, {'roomID': roomID});

  static Future<dynamic> rtcSendMeetingSignal({
    required String roomID,
    required String userID,
    required String signal,
  }) =>
      _rtcPost(Urls.rtcMeetingSignal, {
        'roomID': roomID,
        'userID': userID,
        'signal': signal,
      });

  static Future<dynamic> _rtcPost(
    String path,
    Map<String, dynamic> data,
  ) async {
    try {
      return await HttpUtil.post(
        path,
        data: data,
        showErrorToast: false,
      );
    } catch (e) {
      _throwRtcError(e);
    }
  }

  static Never _throwRtcError(Object e) {
    if (e is RtcApiException) throw e;
    if (e is (int, String?)) {
      throw RtcApiException(e.$1, (e.$2 ?? '').trim());
    }
    if (e is ApiException) {
      throw RtcApiException(e.code, (e.message ?? '').trim());
    }
    final message = e.toString().trim();
    throw RtcApiException(-1, message.isEmpty ? 'RTC request failed' : message);
  }

  static Future addFavoriteMessage(
      {required String uuid, required String content}) {
    try {
      return HttpUtil.post(
        Urls.addFavoriteMessage,
        data: {
          'userID': DataSp.userID,
          'collectType': 'msg',
          'content': content,
          'uuid': uuid,
        },
        options: chatTokenOptions,
        showErrorToast: false,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);

      rethrow;
    }
  }

  static Future removeFavoriteMessage(List<String> collectIDs) {
    try {
      return HttpUtil.post(
        Urls.removeFavoriteMessage,
        data: {
          'userID': DataSp.userID,
          'collectIDs': collectIDs,
        },
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);

      rethrow;
    }
  }

  static Future getFavoriteMessages(
      {List<String> collectTypes = const [],
      int pageNumber = 1,
      int showNumber = 50}) {
    try {
      return HttpUtil.post(
        Urls.getFavoriteMessages,
        data: {
          'userID': DataSp.userID,
          'collectTypes': collectTypes.isEmpty ? [] : collectTypes,
          'pagination': {
            "pageNumber": pageNumber,
            "showNumber": showNumber,
          }
        },
        options: chatTokenOptions,
      );
    } catch (e, s) {
      _catchErrorHelper(e, s);

      rethrow;
    }
  }

  static Future<Agents?> getAgents({
    List<String> userIDs = const [], // bot_xxx
    int pageNumber = 1,
    int showNumber = 50,
  }) async {
    try {
      final result = await HttpUtil.post(
        Urls.getAgents,
        data: {
          'userIDs': userIDs,
          'pagination': {
            'pageNumber': pageNumber,
            'showNumber': showNumber,
          },
        },
        options: chatTokenOptions,
      );

      return Agents.fromJson(result);
    } catch (e, s) {
      _catchErrorHelper(e, s);

      return null;
    }
  }

  static void _catchErrorHelper(Object e, StackTrace s,
      {String? Function(int code)? msgCallback}) {
    if (e is (int, String?)) {
      final errCode = e.$1;
      final errMsg = e.$2;
      _kickoff(errCode);

      Logger.print('e:$errCode s:$errMsg');
    } else {
      _catchError(e, s, msgCallback: msgCallback);
    }
  }

  static void _catchError(Object e, StackTrace s,
      {bool forceBack = true, String? Function(int code)? msgCallback}) {
    if (e is ApiException) {
      final code = e.code;
      final message = e.message;

      var msg = '$code'.tr;

      if (msg.isEmpty || e.code.toString() == msg) {
        msg = message ?? 'Unkonw error';
      } else if (code == 1004) {
        msg = sprintf(msg, [StrRes.meeting]);
      }

      msg = msgCallback?.call(code) ?? msg;

      IMViews.showToast(msg);

      if ((code == 10010 || code == 10002) && forceBack) {
        DataSp.removeLoginCertificate();
        Get.offAllNamed('/login');
      }
    } else {
      NetworkMonitor().isNetworkAvailable().then((isAvailable) {
        if (isAvailable) {
          IMViews.showToast(e.toString());
        } else {
          IMViews.showToast(
              '${StrRes.networkNotStable}，${StrRes.operateAgain}');
        }
      });
    }
  }
}

/// Normalized failure from the zim RTC meeting API.
///
/// `code` is the server `errCode` (HTTP status for envelope-level failures,
/// e.g. 503 when the SFU media plane is unavailable). `-1` means a transport
/// or client-side failure with no server code.
class RtcApiException implements Exception {
  final int code;
  final String message;

  const RtcApiException(this.code, this.message);

  bool get isSfuUnavailable => code == 503;

  @override
  String toString() =>
      message.isNotEmpty ? message : 'RTC request failed ($code)';
}
