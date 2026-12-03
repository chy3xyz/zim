import 'dart:convert';

class Utils {
  static List<T> toList<T>(
    dynamic value,
    T Function(Map<String, dynamic> map) f,
  ) {
    final decoded = value is String ? jsonDecode(value) : value;
    if (decoded is! List) return <T>[];
    return decoded.map((e) {
      if (e is T) return e;
      return f((e as Map).cast<String, dynamic>());
    }).toList();
  }

  static T toObj<T>(
    dynamic value,
    T Function(Map<String, dynamic> map) f,
  ) {
    final decoded = value is String ? jsonDecode(value) : value;
    if (decoded is T) return decoded;
    return f((decoded as Map).cast<String, dynamic>());
  }

  static List<dynamic> toListMap(dynamic value) {
    final decoded = value is String ? jsonDecode(value) : value;
    return decoded is List ? decoded : <dynamic>[];
  }

  static dynamic formatJson(dynamic value) =>
      value is String ? jsonDecode(value) : value;

  static String checkOperationID(String? obj) =>
      obj ?? DateTime.now().millisecondsSinceEpoch.toString();

  static Map<String, dynamic> cleanMap(Map<String, dynamic> map) {
    // Copy first — the input may be an unmodifiable map literal; also recurse
    // into nested maps with fresh copies so removeWhere never mutates a
    // caller-owned (or unmodifiable) structure.
    return Map<String, dynamic>.from(map)
      ..removeWhere((key, value) {
        if (value is Map<String, dynamic>) {
          final nested = Map<String, dynamic>.from(value);
          cleanMap(nested);
          if (nested.length != (value as Map).length) {
            map[key] = nested;
          }
        }
        return value == null;
      });
  }
}
