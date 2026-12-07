import 'package:zim_sdk/zim_sdk.dart';

class UserManager {
  final dynamic _channel;
  late OnUserListener listener;

  UserManager(this._channel);

  /// User profile change listener
  Future setUserListener(OnUserListener listener) {
    this.listener = listener;
    return _channel.invokeMethod('setUserListener', _buildParam({}));
  }

  /// Get user information
  /// [userIDList] List of user IDs
  Future<List<PublicUserInfo>> getUsersInfo({
    required List<String> userIDList,
    String? operationID,
  }) =>
      _channel
          .invokeMethod(
              'getUsersInfo',
              _buildParam({
                'userIDList': userIDList,
                'operationID': Utils.checkOperationID(operationID),
              }))
          .then((value) =>
              Utils.toList(value, (v) => PublicUserInfo.fromJson(v)));

  /// Get information of the currently logged-in user
  Future<UserInfo> getSelfUserInfo({
    String? operationID,
  }) async {
    final resp = await _channel.invokeMethod(
        'getSelfUserInfo',
        _buildParam({
          'operationID': Utils.checkOperationID(operationID),
        }));
    if (resp is UserInfo) return resp;
    if (resp is String) {
      return Utils.toObj<UserInfo>(resp, (map) => UserInfo.fromJson(map));
    }
    return UserInfo();
  }

  /// Modify the profile of the currently logged-in user
  /// [nickname] Nickname
  /// [faceURL] Profile picture
  /// [addFriendPermission] set add friend permission
  /// [ex] Additional fields
  Future<String?> setSelfInfo({
    String? nickname,
    String? faceURL,
    int? globalRecvMsgOpt,
    AddFriendPermission? addFriendPermission,
    String? ex,
    String? operationID,
  }) =>
      _channel.invokeMethod(
          'setSelfInfo',
          _buildParam({
            'nickname': nickname,
            'faceURL': faceURL,
            'globalRecvMsgOpt': globalRecvMsgOpt,
            'addFriendPermission': addFriendPermission?.value,
            'ex': ex,
            'operationID': Utils.checkOperationID(operationID),
          }));

  Future<List<UserStatusInfo>> subscribeUsersStatus(
    List<String> userIDs, {
    String? operationID,
  }) {
    return _channel
        .invokeMethod(
            'subscribeUsersStatus',
            _buildParam({
              'userIDs': userIDs,
              'operationID': Utils.checkOperationID(operationID),
            }))
        .then((value) =>
            Utils.toList(value, (map) => UserStatusInfo.fromJson(map)));
  }

  Future unsubscribeUsersStatus(
    List<String> userIDs, {
    String? operationID,
  }) {
    return _channel.invokeMethod(
        'unsubscribeUsersStatus',
        _buildParam({
          'userIDs': userIDs,
          'operationID': Utils.checkOperationID(operationID),
        }));
  }

  Future<List<UserStatusInfo>> getSubscribeUsersStatus({
    String? operationID,
  }) {
    return _channel
        .invokeMethod(
            'getSubscribeUsersStatus',
            _buildParam({
              'operationID': Utils.checkOperationID(operationID),
            }))
        .then((value) =>
            Utils.toList(value, (map) => UserStatusInfo.fromJson(map)));
  }

  Future<List<UserStatusInfo>> getUserStatus(
    List<String> userIDs, {
    String? operationID,
  }) {
    return _channel
        .invokeMethod(
            'getUserStatus',
            _buildParam({
              'userIDs': userIDs,
              'operationID': Utils.checkOperationID(operationID),
            }))
        .then((value) =>
            Utils.toList(value, (map) => UserStatusInfo.fromJson(map)));
  }

  @Deprecated('Use [getUsersInfo] instead')
  Future<List<PublicUserInfo>> getUsersInfoWithCache(
    List<String> userIDs, {
    String? operationID,
  }) {
    return getUsersInfo(userIDList: userIDs, operationID: operationID);
  }

  /// 全局免打扰
  /// [status] 0：正常；1：不接受消息；2：接受在线消息不接受离线消息；
  @Deprecated('use [setSelfInfo] instead')
  Future<dynamic> setGlobalRecvMessageOpt({
    required int status,
    String? operationID,
  }) {
    return setSelfInfo(globalRecvMsgOpt: status);
  }

  static Map _buildParam(Map<String, dynamic> param) {
    param["ManagerName"] = "userManager";
    param = Utils.cleanMap(param);

    return param;
  }
}
