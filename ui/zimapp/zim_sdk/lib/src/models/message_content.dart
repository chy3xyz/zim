part of 'message.dart';

/// Converts between the official OpenIM `content` JSON envelope and the
/// strongly typed element objects carried by [Message].
///
/// The zim REST API (and the official SDK wire format) stores a message's
/// payload in a single `content` string. Until now the Flutter SDK only read
/// the element fields, so messages sent through the SDK reached the server
/// with an empty payload and pulled history could not rebuild text/media.
class MessageContent {
  MessageContent._();

  static String encode(Message message) {
    final type = message.contentType;
    try {
      if (type == MessageType.text) {
        return jsonEncode({'content': message.textElem?.content ?? ''});
      }
      if (type == MessageType.atText) {
        return jsonEncode(message.atTextElem?.toJson() ?? {});
      }
      if (type == MessageType.quote) {
        return jsonEncode(message.quoteElem?.toJson() ?? {});
      }
      if (type == MessageType.picture) {
        return jsonEncode(message.pictureElem?.toJson() ?? {});
      }
      if (type == MessageType.voice) {
        return jsonEncode(message.soundElem?.toJson() ?? {});
      }
      if (type == MessageType.video) {
        return jsonEncode(message.videoElem?.toJson() ?? {});
      }
      if (type == MessageType.file) {
        return jsonEncode(message.fileElem?.toJson() ?? {});
      }
      if (type == MessageType.merger) {
        return jsonEncode(message.mergeElem?.toJson() ?? {});
      }
      if (type == MessageType.card) {
        return jsonEncode(message.cardElem?.toJson() ?? {});
      }
      if (type == MessageType.location) {
        return jsonEncode(message.locationElem?.toJson() ?? {});
      }
      if (type == MessageType.customFace) {
        return jsonEncode(message.faceElem?.toJson() ?? {});
      }
      if (type == MessageType.typing) {
        return jsonEncode(message.typingElem?.toJson() ?? {});
      }
      if (type == MessageType.advancedText) {
        return jsonEncode(message.advancedTextElem?.toJson() ?? {});
      }
      if (type == MessageType.custom ||
          type == MessageType.customMsgNotTriggerConversation ||
          type == MessageType.customMsgOnlineOnly) {
        return jsonEncode(message.customElem?.toJson() ?? {});
      }
      if (type != null && type >= MessageType.notificationBegin) {
        return message.notificationElem?.detail ?? '';
      }
    } catch (_) {
      // Fall through to a best-effort payload.
    }
    return message.textElem?.content ?? message.customElem?.data ?? '';
  }

  static void apply(Message message, String raw) {
    if (raw.isEmpty) return;
    final type = message.contentType;
    try {
      if (type == MessageType.text) {
        if (message.textElem != null) return;
        dynamic decoded;
        try {
          decoded = jsonDecode(raw);
        } catch (_) {
          // Older zim rows stored plain text in `content`.
          message.textElem = TextElem(content: raw);
          return;
        }
        if (decoded is Map && decoded['content'] is String) {
          message.textElem = TextElem(content: decoded['content'] as String);
        } else {
          message.textElem = TextElem(content: raw);
        }
        return;
      }
      if (type == MessageType.atText) {
        if (message.atTextElem == null) {
          message.atTextElem = AtTextElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.quote) {
        if (message.quoteElem == null) {
          message.quoteElem = QuoteElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.picture) {
        if (message.pictureElem == null) {
          message.pictureElem = PictureElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.voice) {
        if (message.soundElem == null) {
          message.soundElem = SoundElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.video) {
        if (message.videoElem == null) {
          message.videoElem = VideoElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.file) {
        if (message.fileElem == null) {
          message.fileElem = FileElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.merger) {
        if (message.mergeElem == null) {
          message.mergeElem = MergeElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.card) {
        if (message.cardElem == null) {
          message.cardElem = CardElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.location) {
        if (message.locationElem == null) {
          message.locationElem = LocationElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.customFace) {
        if (message.faceElem == null) {
          message.faceElem = FaceElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.typing) {
        if (message.typingElem == null) {
          message.typingElem = TypingElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.advancedText) {
        if (message.advancedTextElem == null) {
          message.advancedTextElem = AdvancedTextElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type == MessageType.custom ||
          type == MessageType.customMsgNotTriggerConversation ||
          type == MessageType.customMsgOnlineOnly) {
        if (message.customElem == null) {
          message.customElem = CustomElem.fromJson(_decodeMap(raw));
        }
        return;
      }
      if (type != null && type >= MessageType.notificationBegin) {
        if (message.notificationElem == null) {
          message.notificationElem = NotificationElem(detail: raw);
        }
      }
    } catch (_) {
      // Malformed payloads must not break history loading.
    }
  }

  static Map<String, dynamic> _decodeMap(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    return const {};
  }
}
