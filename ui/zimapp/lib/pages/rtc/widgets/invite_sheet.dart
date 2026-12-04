import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:zim_sdk/zim_sdk.dart';

/// Opens the invite picker used by the RTC page.
Future<void> showInviteSheet({
  required BuildContext context,
  String? groupID,
  Set<String> excludedUserIDs = const {},
  required Future<void> Function(List<String> userIDs) onInvite,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => InviteSheet(
      groupID: groupID,
      excludedUserIDs: excludedUserIDs,
      onInvite: onInvite,
    ),
  );
}

/// Friend / group-member picker. The meeting page owns the API call; this
/// widget only resolves candidates and returns the selected user IDs.
class InviteSheet extends StatefulWidget {
  const InviteSheet({
    super.key,
    this.groupID,
    this.excludedUserIDs = const {},
    required this.onInvite,
  });

  final String? groupID;
  final Set<String> excludedUserIDs;
  final Future<void> Function(List<String> userIDs) onInvite;

  @override
  State<InviteSheet> createState() => _InviteSheetState();
}

class _InviteSheetState extends State<InviteSheet> {
  final _searchCtrl = TextEditingController();
  final _selected = <String>{};
  var _loading = true;
  var _sending = false;
  var _error = '';
  var _candidates = <_InviteCandidate>[];

  @override
  void initState() {
    super.initState();
    _load();
    _searchCtrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final candidates = <_InviteCandidate>[];
      final groupID = widget.groupID;
      if (groupID != null && groupID.isNotEmpty) {
        final members = await OpenIM.iMManager.groupManager
            .getGroupMemberList(groupID: groupID);
        for (final member in members) {
          final id = member.userID;
          if (id == null || id.isEmpty) continue;
          candidates.add(
            _InviteCandidate(
              userID: id,
              name:
                  (member.nickname?.isNotEmpty == true) ? member.nickname! : id,
            ),
          );
        }
      } else {
        final friends = await OpenIM.iMManager.friendshipManager
            .getFriendList(filterBlack: true);
        for (final friend in friends) {
          final id = friend.userID;
          if (id == null || id.isEmpty) continue;
          candidates.add(
            _InviteCandidate(
              userID: id,
              name: (friend.remark?.isNotEmpty == true)
                  ? friend.remark!
                  : ((friend.nickname?.isNotEmpty == true)
                      ? friend.nickname!
                      : id),
            ),
          );
        }
      }
      candidates.removeWhere((e) => widget.excludedUserIDs.contains(e.userID));
      candidates.sort((a, b) => a.name.compareTo(b.name));
      if (!mounted) return;
      setState(() {
        _candidates = candidates;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '加载联系人失败：$e';
      });
    }
  }

  Future<void> _submit() async {
    if (_selected.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.onInvite(_selected.toList(growable: false));
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = '发送邀请失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final visible = query.isEmpty
        ? _candidates
        : _candidates
            .where((e) =>
                e.name.toLowerCase().contains(query) ||
                e.userID.toLowerCase().contains(query))
            .toList();

    return Container(
      height: MediaQuery.of(context).size.height * 0.68,
      decoration: BoxDecoration(
        color: const Color(0xFF1B1D23),
        borderRadius: BorderRadius.vertical(top: Radius.circular(18.r)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            SizedBox(height: 8.h),
            Container(
              width: 36.w,
              height: 4.h,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2.r),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(16.w, 12.h, 8.w, 4.h),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.groupID == null ? '邀请好友' : '邀请群成员',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17.sp,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty || _sending ? null : _submit,
                    child: _sending
                        ? SizedBox(
                            width: 16.w,
                            height: 16.w,
                            child: const CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            _selected.isEmpty
                                ? '发送'
                                : '发送(${_selected.length})',
                            style: TextStyle(fontSize: 14.sp),
                          ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 4.h),
              child: TextField(
                controller: _searchCtrl,
                style: TextStyle(color: Colors.white, fontSize: 14.sp),
                decoration: InputDecoration(
                  hintText: '搜索联系人',
                  hintStyle: TextStyle(color: Colors.white38, fontSize: 14.sp),
                  prefixIcon: const Icon(Icons.search, color: Colors.white38),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.08),
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10.r),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            if (_error.isNotEmpty)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 16.w),
                child: Text(
                  _error,
                  style: TextStyle(
                      color: const Color(0xFFFF5A5F), fontSize: 12.sp),
                ),
              ),
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(color: Colors.white54),
                    )
                  : visible.isEmpty
                      ? Center(
                          child: Text(
                            _candidates.isEmpty ? '暂无可邀请的联系人' : '没有匹配的联系人',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 13.sp,
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: visible.length,
                          itemBuilder: (context, index) {
                            final candidate = visible[index];
                            final checked =
                                _selected.contains(candidate.userID);
                            return ListTile(
                              onTap: () => setState(() {
                                if (checked) {
                                  _selected.remove(candidate.userID);
                                } else {
                                  _selected.add(candidate.userID);
                                }
                              }),
                              leading: CircleAvatar(
                                radius: 18.r,
                                backgroundColor: const Color(0xFF3D5AFE),
                                child: Text(
                                  candidate.name.isEmpty
                                      ? '?'
                                      : candidate.name.substring(0, 1),
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                              title: Text(
                                candidate.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 14.sp,
                                ),
                              ),
                              trailing: Icon(
                                checked
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                color: checked
                                    ? const Color(0xFF18E875)
                                    : Colors.white30,
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InviteCandidate {
  final String userID;
  final String name;

  const _InviteCandidate({required this.userID, required this.name});
}
