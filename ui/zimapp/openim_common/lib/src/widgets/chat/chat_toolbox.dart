import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:openim_common/openim_common.dart';

class ChatToolBox extends StatelessWidget {
  const ChatToolBox({
    super.key,
    this.onTapAlbum,
    this.onTapCall,
    this.onTapCamera,
    this.onTapCard,
    this.onTapFile,
    this.onTapLocation,
    this.onTapDirectionalMessage,
    this.onTapFavoriteMessage,
  });
  final Function()? onTapAlbum;
  final Function()? onTapCamera;
  final Function()? onTapCall;
  final Function()? onTapFile;
  final Function()? onTapCard;
  final Function()? onTapLocation;
  final VoidCallback? onTapDirectionalMessage;
  final VoidCallback? onTapFavoriteMessage;

  @override
  Widget build(BuildContext context) {
    final items = [
      ToolboxItemInfo(
        text: StrRes.toolboxAlbum,
        icon: ImageRes.toolboxAlbum,
        onTap: () => Permissions.photos(onTapAlbum),
      ),
      ToolboxItemInfo(
        text: StrRes.toolboxCamera,
        icon: ImageRes.toolboxCamera,
        onTap: () => Permissions.cameraAndMicrophone(onTapCamera),
      ),
      if (onTapCall != null)
        ToolboxItemInfo(
          text: StrRes.toolboxCall,
          icon: ImageRes.toolboxCall,
          onTap: () => Permissions.cameraAndMicrophone(onTapCall),
        ),
      ToolboxItemInfo(
        text: StrRes.toolboxFile,
        icon: ImageRes.toolboxFile,
        onTap: () => Permissions.storage(onTapFile),
      ),
      ToolboxItemInfo(
        text: StrRes.toolboxCard,
        icon: ImageRes.toolboxCard,
        onTap: onTapCard,
      ),
      ToolboxItemInfo(
        text: StrRes.toolboxLocation,
        icon: ImageRes.toolboxLocation,
        onTap: () => Permissions.location(onTapLocation),
      ),
      if (onTapDirectionalMessage != null)
        ToolboxItemInfo(
          text: StrRes.toolboxDirectionalMessage,
          icon: ImageRes.toolboxDirectionalMessage,
          onTap: onTapDirectionalMessage,
        ),
      if (onTapFavoriteMessage != null)
        ToolboxItemInfo(
          text: StrRes.toolboxFavoriteMessage,
          icon: ImageRes.toolboxFavoriteMessage,
          onTap: onTapFavoriteMessage,
        )
    ];

    return Container(
      color: Styles.c_F0F2F6,
      height: 224.h,
      child: GridView.builder(
        itemCount: items.length,
        padding: EdgeInsets.only(
          left: 16.w,
          right: 16.w,
          top: 6.h,
          bottom: 6.h,
        ),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 4,
          childAspectRatio: 78.w / 105.h,
          crossAxisSpacing: 10.w,
          mainAxisSpacing: 2.h,
        ),
        itemBuilder: (context, index) {
          final item = items.elementAt(index);
          return _buildItemView(
            context: context,
            icon: item.icon,
            text: item.text,
            onTap: item.onTap,
          );
        },
      ),
      // child: Column(
      //   children: [
      //     Row(
      //       children: [
      //         _buildItemView(
      //             text: StrRes.toolboxAlbum,
      //             icon: ImageRes.toolboxAlbum,
      //             onTap: onTapAlbum),
      //         30.horizontalSpace,
      //         _buildItemView(
      //             text: StrRes.toolboxCamera,
      //             icon: ImageRes.toolboxCamera,
      //             onTap: onTapCamera),
      //         30.horizontalSpace,
      //         _buildItemView(
      //             text: StrRes.toolboxCall,
      //             icon: ImageRes.toolboxCall,
      //             onTap: onTapCall),
      //         30.horizontalSpace,
      //         _buildItemView(
      //             text: StrRes.toolboxFile,
      //             icon: ImageRes.toolboxFile,
      //             onTap: onTapFile),
      //       ],
      //     ),
      //     22.verticalSpace,
      //     Row(
      //       children: [
      //         _buildItemView(
      //             text: StrRes.toolboxCard,
      //             icon: ImageRes.toolboxCard,
      //             onTap: onTapCard),
      //         30.horizontalSpace,
      //         _buildItemView(
      //             text: StrRes.toolboxLocation,
      //             icon: ImageRes.toolboxLocation,
      //             onTap: onTapLocation),
      //       ],
      //     ),
      //   ],
      // ),
    );
  }

  Widget _buildItemView({
    required BuildContext context,
    required String text,
    required String icon,
    Function()? onTap,
  }) =>
      InkWell(
        onTap: onTap == null ? null : () => onTap(),
        borderRadius: BorderRadius.circular(16.r),
        child: Column(
          children: [
            Container(
              width: 58.w,
              height: 58.h,
              padding: EdgeInsets.all(12.w),
              decoration: BoxDecoration(
                color: Styles.c_FFFFFF,
                borderRadius: BorderRadius.circular(16.r),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: icon.toImage
                ..width = 34.w
                ..height = 34.h,
            ),
            8.verticalSpace,
            text.toText
              ..style = Styles.ts_0C1C33_12sp
              ..maxLines = 1,
          ],
        ),
      );
}

class ToolboxItemInfo {
  String text;
  String icon;
  Function()? onTap;

  ToolboxItemInfo({required this.text, required this.icon, this.onTap});
}
