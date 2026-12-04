import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:openim_common/openim_common.dart';

class ChatNicknameView extends StatelessWidget {
  const ChatNicknameView({
    super.key,
    this.nickname,
    this.timeStr,
  });
  final String? nickname;
  final String? timeStr;

  @override
  Widget build(BuildContext context) {
    final nameStyle = Styles.ts_6085B1_12sp.copyWith(
      fontWeight: FontWeight.w500,
    );
    return RichText(
      text: TextSpan(
        text: '',
        style: nameStyle,
        children: [
          if (null != nickname)
            WidgetSpan(
              child: Container(
                constraints: BoxConstraints(maxWidth: 100.w),
                margin: EdgeInsets.only(right: 6.w),
                child: nickname!.toText
                  ..style = nameStyle
                  ..maxLines = 1
                  ..overflow = TextOverflow.ellipsis,
              ),
            ),
          // if (null != nickname) WidgetSpan(child: 6.horizontalSpace),
          TextSpan(text: timeStr),
        ],
      ),
    );
  }
}
