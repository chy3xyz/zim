part of 'utils.dart';

class _MessageParseUtils {
  /// 通知解析
  static String? parseNtf(
    Message message, {
    bool isConversation = false,
  }) {
    String? text;
    try {
      if (message.contentType! >= 1000) {
        final elem = message.notificationElem!;
        final map = json.decode(elem.detail!);
        switch (message.contentType) {
          case MessageType.groupCreatedNotification:
            {
              final ntf = GroupNotification.fromJson(map);
              // a 创建了群聊
              final label = StrRes.createGroupNtf;
              text =
                  sprintf(label, [IMUtils.getGroupMemberShowName(ntf.opUser!)]);
            }
            break;
          case MessageType.groupInfoSetNotification:
            {
              final ntf = GroupNotification.fromJson(map);
              if (ntf.group?.notification != null &&
                  ntf.group!.notification!.isNotEmpty) {
                return isConversation ? ntf.group!.notification! : null;
              }
              // a 修改了群资料
              final label = StrRes.editGroupInfoNtf;
              text =
                  sprintf(label, [IMUtils.getGroupMemberShowName(ntf.opUser!)]);
            }
            break;
          case MessageType.memberQuitNotification:
            {
              final ntf = QuitGroupNotification.fromJson(map);
              // a 退出了群聊
              final label = StrRes.quitGroupNtf;
              text = sprintf(
                  label, [IMUtils.getGroupMemberShowName(ntf.quitUser!)]);
            }
            break;
          case MessageType.memberInvitedNotification:
            {
              final ntf = InvitedJoinGroupNotification.fromJson(map);
              // a 邀请 b 加入群聊
              final label = StrRes.invitedJoinGroupNtf;
              final b = ntf.invitedUserList
                  ?.map((e) => IMUtils.getGroupMemberShowName(e))
                  .toList()
                  .join('、');
              text = sprintf(label, [
                IMUtils.getGroupMemberShowName(ntf.inviterUser ?? ntf.opUser!),
                b ?? ''
              ]);
            }
            break;
          case MessageType.memberKickedNotification:
            {
              final ntf = KickedGroupMemeberNotification.fromJson(map);
              // b 被 a 踢出群聊
              final label = StrRes.kickedGroupNtf;
              final b = ntf.kickedUserList!
                  .map((e) => IMUtils.getGroupMemberShowName(e))
                  .toList()
                  .join('、');
              text = sprintf(
                  label, [b, IMUtils.getGroupMemberShowName(ntf.opUser!)]);
            }
            break;
          case MessageType.memberEnterNotification:
            {
              final ntf = EnterGroupNotification.fromJson(map);
              // a 加入了群聊
              final label = StrRes.joinGroupNtf;
              text = sprintf(
                  label, [IMUtils.getGroupMemberShowName(ntf.entrantUser!)]);
            }
            break;
          case MessageType.dismissGroupNotification:
            {
              final ntf = GroupNotification.fromJson(map);
              // a 解散了群聊
              final label = StrRes.dismissGroupNtf;
              text =
                  sprintf(label, [IMUtils.getGroupMemberShowName(ntf.opUser!)]);
            }
            break;
          case MessageType.groupOwnerTransferredNotification:
            {
              final ntf = GroupRightsTransferNoticication.fromJson(map);
              // a 将群转让给了 b
              final label = StrRes.transferredGroupNtf;
              text = sprintf(label, [
                IMUtils.getGroupMemberShowName(ntf.opUser!),
                IMUtils.getGroupMemberShowName(ntf.newGroupOwner!)
              ]);
            }
            break;
          case MessageType.groupMemberMutedNotification:
            {
              final ntf = MuteMemberNotification.fromJson(map);
              // b 被 a 禁言
              final label = StrRes.muteMemberNtf;
              final c = ntf.mutedSeconds;
              text = sprintf(label, [
                IMUtils.getGroupMemberShowName(ntf.mutedUser!),
                IMUtils.getGroupMemberShowName(ntf.opUser!),
                IMUtils.mutedTime(c!)
              ]);
            }
            break;
          case MessageType.groupMemberCancelMutedNotification:
            {
              final ntf = MuteMemberNotification.fromJson(map);
              // b 被 a 取消了禁言
              final label = StrRes.muteCancelMemberNtf;
              text = sprintf(label, [
                IMUtils.getGroupMemberShowName(ntf.mutedUser!),
                IMUtils.getGroupMemberShowName(ntf.opUser!)
              ]);
            }
            break;
          case MessageType.groupMutedNotification:
            {
              final ntf = MuteMemberNotification.fromJson(map);
              // a 开起了群禁言
              final label = StrRes.muteGroupNtf;
              text =
                  sprintf(label, [IMUtils.getGroupMemberShowName(ntf.opUser!)]);
            }
            break;
          case MessageType.groupCancelMutedNotification:
            {
              final ntf = MuteMemberNotification.fromJson(map);
              // a 关闭了群禁言
              final label = StrRes.muteCancelGroupNtf;
              text =
                  sprintf(label, [IMUtils.getGroupMemberShowName(ntf.opUser!)]);
            }
            break;
          case MessageType.friendApplicationApprovedNotification:
            {
              // 你们已成为好友
              text = StrRes.friendAddedNtf;
            }
            break;
          case MessageType.burnAfterReadingNotification:
            {
              final ntf = BurnAfterReadingNotification.fromJson(map);
              if (ntf.isPrivate == true) {
                text = StrRes.openPrivateChatNtf;
              } else {
                text = StrRes.closePrivateChatNtf;
              }
            }
            break;
          case MessageType.groupMemberInfoChangedNotification:
            final ntf = GroupMemberInfoChangedNotification.fromJson(map);
            text = sprintf(StrRes.memberInfoChangedNtf,
                [IMUtils.getGroupMemberShowName(ntf.opUser!)]);
            break;
          case MessageType.groupInfoSetAnnouncementNotification:
            if (isConversation) {
              final ntf = GroupNotification.fromJson(map);
              text = ntf.group?.notification ?? '';
            }
            break;
          case MessageType.groupInfoSetNameNotification:
            final ntf = GroupNotification.fromJson(map);
            text = sprintf(StrRes.whoModifyGroupName, [
              IMUtils.getGroupMemberShowName(ntf.opUser!),
              ntf.group?.groupName
            ]);
            break;
        }
      }
    } catch (e, s) {
      Logger.print('Exception details:\n $e');
      Logger.print('Stack trace:\n $s');
    }
    return text;
  }

  static String parseMsg(
    Message message, {
    bool isConversation = false,
    bool replaceIdToNickname = false,
  }) {
    String? content;
    try {
      switch (message.contentType) {
        case MessageType.text:
          content = message.textElem!.content!;
          break;
        case MessageType.atText:
          content = message.atTextElem!.text!;
          if (replaceIdToNickname) {
            var list = message.atTextElem?.atUsersInfo;
            list?.forEach((e) {
              content = content?.replaceAll(
                '@${e.atUserID}',
                '@${getAtNickname(e.atUserID!, e.groupNickname!)}',
              );
            });
          }
          break;
        case MessageType.picture:
          content = '[${StrRes.picture}]';
          break;
        case MessageType.voice:
          content = '[${StrRes.voice}]';
          break;
        case MessageType.video:
          content = '[${StrRes.video}]';
          break;
        case MessageType.file:
          content = '[${StrRes.file}]';
          break;
        case MessageType.location:
          content = '[${StrRes.location}]';
          break;
        case MessageType.merger:
          content = '[${StrRes.chatRecord}]';
          break;
        case MessageType.card:
          content = '[${StrRes.carte}]';
          break;
        case MessageType.quote:
          content = message.quoteElem?.text ?? '';
          break;
        case MessageType.revokeMessageNotification:
          var isSelf = message.sendID == OpenIM.iMManager.userID;
          var map = json.decode(message.notificationElem!.detail!);
          var info = RevokedInfo.fromJson(map);
          if (message.isSingleChat) {
            // 单聊
            if (isSelf) {
              content = '${StrRes.you} ${StrRes.revokeMsg}';
            } else {
              content = '${message.senderNickname} ${StrRes.revokeMsg}';
            }
          } else {
            // 群聊撤回包含：撤回自己消息，群组或管理员撤回其他人消息
            if (info.revokerID == info.sourceMessageSendID) {
              if (isSelf) {
                content = '${StrRes.you} ${StrRes.revokeMsg}';
              } else {
                content = '${message.senderNickname} ${StrRes.revokeMsg}';
              }
            } else {
              late String revoker;
              late String sender;
              if (info.revokerID == OpenIM.iMManager.userID) {
                revoker = StrRes.you;
              } else {
                revoker = info.revokerNickname!;
              }
              if (info.sourceMessageSendID == OpenIM.iMManager.userID) {
                sender = StrRes.you;
              } else {
                sender = info.sourceMessageSenderNickname!;
              }

              content = sprintf(StrRes.aRevokeBMsg, [revoker, sender]);
            }
          }
          break;
        case MessageType.customFace:
          content = '[${StrRes.emoji}]';
          break;
        case MessageType.custom:
          var data = message.customElem!.data;
          var map = json.decode(data!);
          var customType = map['customType'];
          var customData = map['data'];
          switch (customType) {
            case CustomMessageType.call:
              var type = map['data']['type'];
              content =
                  '[${type == 'video' ? StrRes.callVideo : StrRes.callVoice}]';
              break;
            case CustomMessageType.emoji:
              content = '[${StrRes.emoji}]';
              break;
            case CustomMessageType.tag:
              if (null != customData['textElem']) {
                final textElem = TextElem.fromJson(customData['textElem']);
                content = textElem.content;
              } else if (null != customData['soundElem']) {
                // final soundElem = SoundElem.fromJson(customData['soundElem']);
                content = '[${StrRes.voice}]';
              } else {
                content = '[${StrRes.unsupportedMessage}]';
              }
              break;
            case CustomMessageType.meeting:
              content = '[${StrRes.meetingMessage}]';
              break;
            case CustomMessageType.blockedByFriend:
              content = StrRes.blockedByFriendHint;
              break;
            case CustomMessageType.deletedByFriend:
              content = sprintf(
                StrRes.deletedByFriendHint,
                [''],
              );
              break;
            case CustomMessageType.removedFromGroup:
              content = StrRes.removedFromGroupHint;
              break;
            case CustomMessageType.groupDisbanded:
              content = StrRes.groupDisbanded;
              break;
            default:
              content = '[${StrRes.unsupportedMessage}]';
              break;
          }
          break;
        case MessageType.oaNotification:
          // OA通知
          String detail = message.notificationElem!.detail!;
          var oa = OANotification.fromJson(json.decode(detail));
          content = oa.text!;
          break;
        default:
          content = '[${StrRes.unsupportedMessage}]';
          break;
      }
    } catch (e, s) {
      Logger.print('Exception details:\n $e');
      Logger.print('Stack trace:\n $s');
    }
    content = content?.replaceAll("\n", " ");
    return content ?? '[${StrRes.unsupportedMessage}]';
  }

  static dynamic parseCustomMessage(Message message) {
    try {
      switch (message.contentType) {
        case MessageType.custom:
          {
            var data = message.customElem!.data;
            var map = json.decode(data!);
            var customType = map['customType'];
            switch (customType) {
              case CustomMessageType.call:
                {
                  final duration = map['data']['duration'];
                  final state = map['data']['state'];
                  final type = map['data']['type'];
                  String? content;
                  switch (state) {
                    case 'beHangup':
                    case 'hangup':
                      content = sprintf(
                          StrRes.callDuration, [IMUtils.seconds2HMS(duration)]);
                      break;
                    case 'cancel':
                      content = StrRes.cancelled;
                      break;
                    case 'beCanceled':
                      content = StrRes.cancelledByCaller;
                      break;
                    case 'reject':
                      content = StrRes.rejected;
                      break;
                    case 'beRejected':
                      content = StrRes.rejectedByCaller;
                      break;
                    case 'timeout':
                      content = StrRes.callTimeout;
                      break;
                    case 'networkError':
                      content = StrRes.networkAnomaly;
                      break;
                    default:
                      break;
                  }
                  if (content != null) {
                    return {
                      'viewType': CustomMessageType.call,
                      'type': type,
                      'content': content,
                    };
                  }
                }
                break;
              case CustomMessageType.emoji:
                map['data']['viewType'] = CustomMessageType.emoji;
                return map['data'];
              case CustomMessageType.tag:
                map['data']['viewType'] = CustomMessageType.tag;
                return map['data'];
              case CustomMessageType.meeting:
                map['data']['viewType'] = CustomMessageType.meeting;
                return map['data'];
              case CustomMessageType.deletedByFriend:
              case CustomMessageType.blockedByFriend:
              case CustomMessageType.removedFromGroup:
              case CustomMessageType.groupDisbanded:
                return {'viewType': customType};
            }
          }
      }
    } catch (e, s) {
      Logger.print('Exception details:\n $e');
      Logger.print('Stack trace:\n $s');
    }
    return null;
  }

  static Map<String, String> getAtMapping(
    Message message,
    Map<String, String> newMapping,
  ) {
    final mapping = <String, String>{};
    try {
      if (message.contentType == MessageType.atText) {
        final atUserIDs = message.atTextElem!.atUserList!;
        final atUserInfos = message.atTextElem!.atUsersInfo!;

        for (final userID in atUserIDs) {
          final groupNickname = (newMapping[userID] ??
                  atUserInfos
                      .firstWhere((e) => e.atUserID == userID)
                      .groupNickname) ??
              userID;
          mapping[userID] = getAtNickname(userID, groupNickname);
        }
      }
    } catch (_) {}
    return mapping;
  }

  static String getAtNickname(String atUserID, String atNickname) {
    // String nickname = atNickname;
    // if (atUserID == OpenIM.iMManager.uid) {
    //   nickname = StrRes.you;
    // } else if (atUserID == 'atAllTag') {
    //   nickname = StrRes.everyone;
    // }
    return atUserID == 'atAllTag' ? StrRes.everyone : atNickname;
  }
}
