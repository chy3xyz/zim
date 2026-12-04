/// Result of one `getIncremental*` call (OpenIM incremental sync protocol).
///
/// The backend returns:
/// `{version, versionID, full, delete:[ids], insert:[...], update:[...],
///   sortVersion, <list>:[...]}`.
///
/// * `full == true` means the local cursor is too old (or absent): the list
///   key carries the complete snapshot and callers should replace local state.
/// * otherwise `insert`/`update` carry only what changed and `delete` lists
///   removed entity IDs.
class IncrementalSyncResult<T> {
  const IncrementalSyncResult({
    this.version = 0,
    this.versionID = '',
    this.full = false,
    this.items = const [],
    this.insert = const [],
    this.update = const [],
    this.deletedIDs = const [],
    this.sortVersion = 0,
  });

  /// Monotonic server version of the scope (per user / group).
  final int version;

  /// Opaque companion of [version].
  final String versionID;

  /// True when [items] is a complete snapshot.
  final bool full;

  /// New + updated entities (or the full snapshot when [full] is true).
  final List<T> items;

  final List<T> insert;
  final List<T> update;
  final List<String> deletedIDs;

  /// Server-side ordering hint for friend/group/conversation lists.
  final int sortVersion;

  bool get isEmpty => items.isEmpty && deletedIDs.isEmpty;

  /// Parses the raw backend JSON into a typed result.
  ///
  /// [listKeys] names the snapshot field for this scope (`friendsInfo`,
  /// `blacksInfo`, `groups`, `members`, `conversations`). The first key that
  /// is present wins.
  factory IncrementalSyncResult.fromJson(
    Map<String, dynamic> json,
    T Function(Map<String, dynamic>) parse, {
    List<String> listKeys = const [],
  }) {
    List<T> parseList(dynamic raw) {
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((e) => parse(Map<String, dynamic>.from(e)))
          .toList();
    }

    final inserts = parseList(json['insert']);
    final updates = parseList(json['update']);
    final deleted = (json['delete'] as List?)
            ?.map((e) => '$e')
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
    final full = json['full'] == true;

    List<T> snapshot = const [];
    for (final key in listKeys) {
      final raw = json[key];
      if (raw is List) {
        snapshot = parseList(raw);
        break;
      }
    }

    final items = full
        ? snapshot
        : (inserts.isNotEmpty || updates.isNotEmpty)
            ? <T>[...inserts, ...updates]
            : snapshot;

    return IncrementalSyncResult<T>(
      version: _asInt(json['version']),
      versionID: '${json['versionID'] ?? json['version_id'] ?? ''}',
      full: full,
      items: items,
      insert: inserts,
      update: updates,
      deletedIDs: deleted,
      sortVersion: _asInt(json['sortVersion'] ?? json['sort_version']),
    );
  }

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }
}

/// One group entry of a batch member-sync request.
class GroupMemberSyncRequest {
  const GroupMemberSyncRequest({
    required this.groupID,
    this.version = 0,
    this.versionID = '',
  });

  final String groupID;
  final int version;
  final String versionID;

  Map<String, dynamic> toJson() => {
        'groupID': groupID,
        'version': version,
        if (versionID.isNotEmpty) 'versionID': versionID,
      };
}
