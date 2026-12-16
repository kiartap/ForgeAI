import 'package:material_ui/material_ui.dart';

/// 品牌标识：应用图标（深墨蓝圆角底 + 白色 F/铁砧共形标）。
class BrandTile extends StatelessWidget {
  final double size;
  const BrandTile({super.key, this.size = 28});

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/icon/app_icon_64.png',
      width: size,
      height: size,
      filterQuality: FilterQuality.high,
      isAntiAlias: true,
    );
  }
}

/// 透明底标志（用于浅色背景上的品牌位/AI 头像）。
class BrandMark extends StatelessWidget {
  final double height;
  const BrandMark({super.key, this.height = 24});

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/icon/logo_mark.png',
      height: height,
      filterQuality: FilterQuality.high,
      isAntiAlias: true,
    );
  }
}
