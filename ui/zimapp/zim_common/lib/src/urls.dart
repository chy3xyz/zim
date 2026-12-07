import 'config.dart';

/// Urls of backend API endpoints.
class Urls {
  /// Base URLs
  static String get _imApi => Config.imApiUrl;
  static String get _authApi => Config.appAuthUrl;
  static String get _robotApiUrl => Config.robotApiUrl;

  /// ----------------- Auth -----------------

  static String get getVerificationCode => '$_authApi/account/code/send';
  static String get checkVerificationCode => '$_authApi/account/code/verify';
  static String get register => '$_authApi/account/register';
  static String get resetPwd => '$_authApi/account/password/reset';
  static String get changePwd => '$_authApi/account/password/change';
  static String get login => '$_authApi/account/login';
  static String get thirdPartyAutoLogin => '$_authApi/account/login/oauth/auto';

  static String get thirdPartyLogin => '$_authApi/account/login/oauth';
  static String get thirdPartyRegister => '$_authApi/account/register/oauth';
  static String get deleteAccount => '$_authApi/user/unregister_user';

  /// ----------------- User -----------------

  static String get updateUserInfo => '$_authApi/user/update';
  static String get getUsersFullInfo => '$_authApi/user/find/full';
  static String get searchUserFullInfo => '$_authApi/user/search/full';

  /// ----------------- Friend -----------------

  static String get searchFriendInfo => '$_authApi/friend/search';

  /// ----------------- Manager -----------------

  static String get onlineStatus => '$_imApi/manager/get_users_online_status';
  static String get queryAllUsers => '$_imApi/manager/get_all_users_uid';

  /// ----------------- Office -----------------

  static String get _tag => '$_authApi/office/tag';
  static String get getUserTags => '$_tag/find/user';
  static String get createTag => '$_tag/add';
  static String get deleteTag => '$_tag/del';
  static String get updateTag => '$_tag/set';
  static String get sendTagNotification => '$_tag/send';
  static String get getTagNotificationLog => '$_tag/send/log';
  static String get delTagNotificationLog => '$_tag/send/log/del';

  /// ----------------- Client Config -----------------

  static String get getClientConfig => '$_authApi/client_config/get';

  /// ----------------- Applet -----------------

  static String get uniMPUrl => '$_authApi/applet/list';

  /// ----------------- Meeting -----------------

  static String get _meeting => '$_imApi/rtc-meeting';
  static String get logout => '$_meeting/logout';
  static String get getMeetings => '$_meeting/get_meetings';
  static String get booking => '$_meeting/book_meeting';
  static String get quickly => '$_meeting/create_immediate_meeting';
  static String get join => '$_meeting/join_meeting';
  static String get getLiveToken => '$_meeting/get_meeting_token';
  static String get getMeeting => '$_meeting/get_meeting';
  static String get leaveMeeting => '$_meeting/leave_meeting';
  static String get endMeeting => '$_meeting/end_meeting';
  static String get setPersonalSetting => '$_meeting/set_personal_setting';
  static String get updateSetting => '$_meeting/update_meeting';
  static String get operateAllStream => '$_meeting/operate_meeting_all_stream';
  static String get modifyParticipantName =>
      '$_meeting/modify_meeting_participant_name';
  static String get kickParticipants => '$_meeting/remove_participants';
  static String get setMeetingHost => '$_meeting/set_meeting_host_info';

  /// zim RTC endpoints (zim server, `/rtc-meeting/*`).
  ///
  /// The Go chat-server meeting API above is kept for compatibility; these
  /// paths are the ones implemented by the zim backend (Phase 84/85).
  static String get rtcMeetingCreate => '$_meeting/create';
  static String get rtcMeetingJoin => '$_meeting/join';
  static String get rtcMeetingInfo => '$_meeting/info';
  static String get rtcMeetingList => '$_meeting/list';
  static String get rtcMeetingParticipants => '$_meeting/participants';
  static String get rtcMeetingLeave => '$_meeting/leave';
  static String get rtcMeetingClose => '$_meeting/close';
  static String get rtcMeetingAccept => '$_meeting/accept';
  static String get rtcMeetingReject => '$_meeting/reject';
  static String get rtcMeetingCancel => '$_meeting/cancel';
  static String get rtcMeetingInvite => '$_meeting/invite';
  static String get rtcMeetingKick => '$_meeting/kick';
  static String get rtcMeetingMute => '$_meeting/mute';
  static String get rtcMeetingUnmute => '$_meeting/unmute';
  static String get rtcMeetingVideoOn => '$_meeting/video_on';
  static String get rtcMeetingVideoOff => '$_meeting/video_off';
  static String get rtcMeetingTransferHost => '$_meeting/transfer_host';
  static String get rtcMeetingSetLayout => '$_meeting/set_layout';
  static String get rtcMeetingRecordStart => '$_meeting/record/start';
  static String get rtcMeetingRecordStop => '$_meeting/record/stop';
  static String get rtcMeetingSignal => '$_meeting/signal';

  /// ----------------- Message -----------------

  static String get _favoriteMessage => '$_authApi/collect';
  static String get addFavoriteMessage => '$_favoriteMessage/add';
  static String get removeFavoriteMessage => '$_favoriteMessage/del';
  static String get getFavoriteMessages => '$_favoriteMessage/list';

  /// ----------------- App -----------------

  static String get upgrade => '$_authApi/app/check';

  /// ----------------- Agent -----------------

  static String get getAgents => '$_robotApiUrl/agent/page';
}
