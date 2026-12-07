import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/login_certificate.dart';
import 'sp_util.dart';

/// Persists the login certificate outside of SharedPreferences on native
/// platforms. Web keeps the existing SharedPreferences-backed value so the
/// current browser session and migration path stay compatible.
class TokenStore {
  TokenStore._();

  static const _secureKey = 'zim.login_certificate';
  static const _legacyKey = 'loginCertificate';
  static final _secure = FlutterSecureStorage();

  static LoginCertificate? _cache;
  static bool _initialized = false;

  static Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    try {
      if (!kIsWeb) {
        final raw = await _secure.read(key: _secureKey);
        if (raw != null && raw.isNotEmpty) {
          _cache = LoginCertificate.fromJson(
            (jsonDecode(raw) as Map).cast<String, dynamic>(),
          );
          return;
        }

        // One-time migration from the old SharedPreferences location.
        final legacy = _readLegacy();
        if (legacy != null) {
          _cache = legacy;
          await _writeSecure(legacy);
          await SpUtil().remove(_legacyKey);
          return;
        }
      }
    } catch (_) {
      // Fall back to the legacy store if the keychain/keystore is unavailable.
    }

    _cache = _readLegacy();
  }

  static LoginCertificate? get certificate => _cache;

  static Future<void> save(LoginCertificate value) async {
    _cache = value;
    if (kIsWeb) {
      await SpUtil().putObject(_legacyKey, value.toJson());
      return;
    }

    await _writeSecure(value);
    await SpUtil().remove(_legacyKey);
  }

  static Future<void> clear() async {
    _cache = null;
    if (!kIsWeb) {
      try {
        await _secure.delete(key: _secureKey);
      } catch (_) {}
    }
    await SpUtil().remove(_legacyKey);
  }

  static LoginCertificate? _readLegacy() {
    return SpUtil().getObj(
      _legacyKey,
      (value) => LoginCertificate.fromJson(value.cast<String, dynamic>()),
    );
  }

  static Future<void> _writeSecure(LoginCertificate value) {
    return _secure.write(
      key: _secureKey,
      value: jsonEncode(value.toJson()),
    );
  }
}
