part of 'chat_logic.dart';

/// Lifecycle, listeners and per-controller wiring.
mixin ChatLifecycleLogic on ChatLogicBase {
  @override
  void onReady() {
    _readDraftText();
    _queryUserOnlineStatus();
    _resetGroupAtType();
    _getInputState();
    _clearUnreadCount();
    onScrollToBottomLoad();
    scrollController.addListener(() {
      focusNode.unfocus();
    });
    super.onReady();
  }

  @override
  void onInit() {
    // timeDilation = 10.0;
    var arguments = Get.arguments;
    conversationInfo = arguments['conversationInfo'];
    searchMessage = arguments['searchMessage'];
    nickname.value = conversationInfo.showName ?? '';
    faceUrl.value = conversationInfo.faceURL ?? '';
    messageCache = MessageCache(conversationInfo.conversationID);
    _initChatConfig();
    _initPlayListener();
    _setSdkSyncDataListener();

    conversationSub = imLogic.conversationChangedSubject.listen((value) {
      final obj = value.firstWhereOrNull(
          (e) => e.conversationID == conversationInfo.conversationID);

      if (obj != null) {
        conversationInfo = obj;
      }
    });

    _newMessageSubscription =
        imLogic.recvNewMessageSubject.listen((Message message) async {
      if (isCurrentChat(message)) {
        if (message.contentType == MessageType.typing) {
        } else {
          // if (!messageList.contains(message) && !scrollingCacheMessageList.contains(message)) {
          if (!messageList.contains(message)) {
            _isReceivedMessageWhenSyncing = true;
            _parseAnnouncement(message);
            if (isShowPopMenu.value ||
                (scrollController.hasClients &&
                    scrollController.positions.length == 1 &&
                    scrollController.offset != 0)) {
              // scrollingCacheMessageList.add(message);
              needIncrementUnreadMsgCount = true;
              _addMessage(message);
            } else {
              final exist = messageList
                  .indexWhere((e) => e.clientMsgID == message.clientMsgID);
              if (exist != -1) {
                Logger.print(
                    'onRecvNewMessage: message exist ${message.toJson()}');
                messageList[exist] = message; // 更新已存在的消息
                messageCache.updateMessage(message); // 更新缓存
              } else {
                needIncrementUnreadMsgCount = true;
                _addMessage(message);
              }
              scrollBottom();
            }
          }
        }
      }
    });

    // 已被撤回消息监听（新版本）
    imLogic.onRecvMessageRevoked = (RevokedInfo info) {
      var message = messageList
          .firstWhereOrNull((e) => e.clientMsgID == info.clientMsgID);
      message?.notificationElem = NotificationElem(detail: jsonEncode(info));
      message?.contentType = MessageType.revokeMessageNotification;
      // message?.content = jsonEncode(info);
      // message?.contentType = MessageType.advancedRevoke;
      formatQuoteMessage(info.clientMsgID!);

      if (info.clientMsgID == quoteMsg?.clientMsgID) {
        quoteMsg = null;
        quoteContent.value = '';

        IMViews.showToast(StrRes.quoteContentBeRevoked);
      }

      if (null != message) {
        messageList.refresh();
      }
    };
    // 消息已读回执监听
    imLogic.onRecvC2CReadReceipt = (List<ReadReceiptInfo> list) {
      try {
        for (var readInfo in list) {
          if (readInfo.userID == userID) {
            for (var e in messageList) {
              if (readInfo.msgIDList?.contains(e.clientMsgID) == true) {
                e.isRead = true;
                e.hasReadTime = _timestamp;
              }
            }
          }
        }
        messageList.refresh();
      } catch (e) {}
    };
    // 消息已读回执监听
    imLogic.onRecvGroupReadReceipt = (GroupMessageReceipt receipt) {
      if (receipt.conversationID == conversationInfo.conversationID) {
        for (var element in receipt.groupMessageReadInfo) {
          // enum all message
          final msg = messageList
              .firstWhereOrNull((e) => e.clientMsgID == element.clientMsgID);
          if (msg != null) {
            msg.attachedInfoElem?.groupHasReadInfo?.unreadCount =
                element.unreadCount;
            msg.attachedInfoElem?.groupHasReadInfo?.hasReadCount =
                element.hasReadCount;
          }
        }
        messageList.refresh();
      }
    };
    // 消息发送进度
    imLogic.onMsgSendProgress = (String msgId, int progress) {
      sendProgressSub.addSafely(
        MsgStreamEv<int>(id: msgId, value: progress),
      );
    };

    joinedGroupAddedSub = imLogic.joinedGroupAddedSubject.listen((event) {
      if (event.groupID == groupID) {
        isInGroup.value = true;
        _queryGroupInfo();
      }
    });

    joinedGroupDeletedSub = imLogic.joinedGroupDeletedSubject.listen((event) {
      if (event.groupID == groupID) {
        isInGroup.value = false;
        inputCtrl.clear();
      }
    });

    // 有新成员进入
    memberAddSub = imLogic.memberAddedSubject.listen((info) {
      var groupId = info.groupID;
      if (groupId == groupID) {
        _putMemberInfo([info]);
      }
    });

    memberDelSub = imLogic.memberDeletedSubject.listen((info) {
      if (info.groupID == groupID && info.userID == OpenIM.iMManager.userID) {
        isInGroup.value = false;
        inputCtrl.clear();
      }
    });

    // 成员信息改变
    memberInfoChangedSub = imLogic.memberInfoChangedSubject.listen((info) {
      if (info.groupID == groupID) {
        if (info.userID == OpenIM.iMManager.userID) {
          muteEndTime.value = info.muteEndTime ?? 0;
          groupMemberRoleLevel.value = info.roleLevel ?? GroupRoleLevel.member;
          groupMembersInfo = info;
          _mutedClearAllInput();
        }
        _putMemberInfo([info]);

        final index = ownerAndAdmin
            .indexWhere((element) => element.userID == info.userID);
        if (info.roleLevel == GroupRoleLevel.member) {
          if (index > -1) {
            ownerAndAdmin.removeAt(index);
          }
        } else if (info.roleLevel == GroupRoleLevel.admin ||
            info.roleLevel == GroupRoleLevel.owner) {
          if (index == -1) {
            ownerAndAdmin.add(info);
          } else {
            ownerAndAdmin[index] = info;
          }
        }

        for (var msg in messageList) {
          if (msg.sendID == info.userID) {
            if (msg.isNotificationType) {
              final map = json.decode(msg.notificationElem!.detail!);
              final ntf = GroupNotification.fromJson(map);
              ntf.opUser?.nickname = info.nickname;
              ntf.opUser?.faceURL = info.faceURL;
              msg.notificationElem?.detail = jsonEncode(ntf);
            } else {
              msg.senderFaceUrl = info.faceURL;
              msg.senderNickname = info.nickname;
            }
          }
        }

        messageList.refresh();
      }
    });

    // 群信息变化
    groupInfoUpdatedSub = imLogic.groupInfoUpdatedSubject.listen((value) {
      if (groupID == value.groupID) {
        groupInfo = value;
        nickname.value = value.groupName ?? '';
        faceUrl.value = value.faceURL ?? '';
        groupMutedStatus.value = value.status ?? 0;
        memberCount.value = value.memberCount ?? 0;
        _mutedClearAllInput();
      }
    });

    // 好友信息变化
    friendInfoChangedSub = imLogic.friendInfoChangedSubject.listen((value) {
      if (userID == value.userID) {
        nickname.value = value.getShowName();
        faceUrl.value = value.faceURL ?? '';

        for (var msg in messageList) {
          if (msg.sendID == value.userID) {
            msg.senderFaceUrl = value.faceURL;
            msg.senderNickname = value.nickname;
          }

          messageCache.updateMessage(msg);
        }

        messageList.refresh();
      }
    });

    selfInfoUpdatedSub = imLogic.selfInfoUpdatedSubject.listen((value) {
      Logger.print('======selfInfoUpdated: $value');
      for (var msg in messageList) {
        if (msg.sendID == value.userID) {
          msg.senderFaceUrl = value.faceURL;
          msg.senderNickname = value.nickname;
        }

        messageCache.updateMessage(msg);
      }

      messageList.refresh();
    });

    // Subscribe to blacklist events (do not overwrite global callbacks)
    imLogic.blacklistAddedSubject.listen((value) {
      if (value.userID == userID) {
        isInBlacklist.value = true;
      }
    });

    imLogic.blacklistDeletedSubject.listen((value) {
      if (value.userID == userID) {
        isInBlacklist.value = false;
      }
    });
    // 自定义消息点击事件
    // clickSubject.listen((Message message) {
    //   parseClickEvent(message);
    // });

    // 输入框监听
    inputCtrl.addListener(() {
      sendTypingMsg(focus: true);
      if (_debounce?.isActive ?? false) _debounce?.cancel();

      _debounce = Timer(1.seconds, () {
        sendTypingMsg(focus: false);
      });
      _updateDartText(createDraftText());
      clearCurAtMap();
    });

    // 输入框聚焦
    focusNode.addListener(() {
      _lastCursorIndex = inputCtrl.selection.start;
      focusNodeChanged(focusNode.hasFocus);
    });

    imLogic.inputStateChangedSubject.listen((value) {
      if (value.conversationID == conversationInfo.conversationID &&
          value.userID == userID) {
        typing.value = value.platformIDs?.isNotEmpty == true;
      }
    });

    // imLogic.conversationChangedSubject.listen((newList) {
    //   for (var newValue in newList) {
    //     if (newValue.conversationID == info?.conversationID) {
    //       burnAfterReading.value = newValue.isPrivateChat!;
    //       break;
    //     }
    //   }
    // });

    imLogic.onMessageDeleted = (msg) {
      if (msg.groupID == groupID || msg.sendID == userID) {
        final msgId = msg.clientMsgID;
        messageList.removeWhere((element) => element.clientMsgID == msgId);
        if (msgId != null) {
          _messageIds.remove(msgId);
          _formatQuoteRevokeMessage(messageList);
        }
      }
    };

    _setupTotalUnreadMsgCount();
    _setupScrollObserver();

    Future.delayed(const Duration(seconds: 1), () {
      showUnreadTip.value = true;
    });

    super.onInit();
  }

  void _setupTotalUnreadMsgCount() async {
    totalUnreadMsgCount.value =
        await OpenIM.iMManager.conversationManager.getTotalUnreadMsgCount();

    unreadMsgCountEventSubscription =
        imLogic.unreadMsgCountEventSubject.listen((count) {
      totalUnreadMsgCount.value = count;
    });
  }

  @override
  void onDetached() {
    // TODO: implement onDetached
  }

  @override
  void onHidden() {
    // TODO: implement onHidden
  }

  @override
  void onInactive() {
    // TODO: implement onInactive
  }

  @override
  void onPaused() {
    // TODO: implement onPaused
  }

  @override
  void onResumed() {
    _loadHistoryForSyncEnd();
  }
}
