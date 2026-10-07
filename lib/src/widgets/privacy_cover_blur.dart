import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/privacy_mode.dart';

/// 防社死的应用内封面模糊（T-H02 的应用内那一半）。
///
/// 用渲染期 [ui.ImageFilter] 而不是落地一份模糊图：列表页一屏十几张封面，
/// 每张都去解码+高斯会把主线程占死；渲染期模糊跟随 Flutter 管线，
/// 关掉开关时零成本。通知栏那份不一样（系统视图只吃图片 URI），
/// 所以那边才需要真生成文件，见 `cover_blur.dart`。
class PrivacyCoverBlur extends StatelessWidget {
  const PrivacyCoverBlur({
    super.key,
    required this.child,
    this.borderRadius = 0,
    this.sigma = 18,
  });

  final Widget child;

  /// 与被子内容相同的圆角。
  ///
  /// 必须自己再裁一层：`ImageFiltered` 不裁剪，模糊后的像素会从边缘**渗出**
  /// 到圆角之外，观感是"封面外面糊了一圈脏边"。
  final double borderRadius;
  final double sigma;

  @override
  Widget build(BuildContext context) {
    if (!context.watch<PrivacyModeStore>().current.coverShouldBlur) {
      return child;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: ImageFiltered(
        imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: child,
      ),
    );
  }
}
