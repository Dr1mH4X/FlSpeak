import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// 固定长度的信号历史控制器：原地更新采样并通过 `ChangeNotifier`
/// 直接触发 `CustomPainter` 重绘，避免 50Hz 读数引起 Widget 树重建与列表分配。
class SignalRibbonController extends ChangeNotifier {
  SignalRibbonController({required int length})
    : assert(length > 0),
      _values = List<double>.filled(length, 0.0);

  final List<double> _values;
  int _head = 0;
  bool _hasNonZero = false;

  int get length => _values.length;

  bool get hasNonZero => _hasNonZero;

  /// 按从旧到新顺序读取第 [index] 项（O(1) 无分配）。
  double valueAt(int index) => _values[(_head + index) % _values.length];

  /// 返回从旧到新排列的只读快照。
  List<double?> snapshot() {
    final length = _values.length;
    return List<double?>.generate(
      length,
      (index) => _values[(_head + index) % length],
      growable: false,
    );
  }

  /// 推入最新采样；已处于全零静止态且新采样仍为 0 时不触发冗余重绘。
  void push(double sample, {bool forceNotify = false}) {
    final clamped = sample.isNaN ? 0.0 : sample.clamp(0.0, 1.0).toDouble();
    if (!forceNotify && clamped == 0.0 && !_hasNonZero) {
      return;
    }
    final outgoing = _values[_head];
    _values[_head] = clamped;
    _head = (_head + 1) % _values.length;
    if (clamped != 0.0) {
      _hasNonZero = true;
    } else if (outgoing != 0.0) {
      var any = false;
      for (var i = 0; i < _values.length; i++) {
        if (_values[i] != 0.0) {
          any = true;
          break;
        }
      }
      _hasNonZero = any;
    }
    notifyListeners();
  }

  /// 清零全部采样；原本已全零时不触发冗余重绘。
  void clear({bool forceNotify = false}) {
    final hadNonZero = _hasNonZero;
    if (hadNonZero) {
      _values.fillRange(0, _values.length, 0.0);
      _head = 0;
      _hasNonZero = false;
    }
    if (hadNonZero || forceNotify) {
      notifyListeners();
    }
  }
}

/// 通用信号条：把一组 0–1 的采样画成居中的圆角竖条。
///
/// 语音电平与网络延迟共用同一绘制，避免两处各写一份波形。
class SignalRibbon extends StatelessWidget {
  const SignalRibbon({
    List<double?>? values,
    this.controller,
    required this.color,
    this.idleHeight = 3,
    this.barWidth = 4,
    this.minGap = 4,
    this.maxGap = 8,
    this.verticalInset = 8,
    super.key,
  }) : assert(
         (values == null) != (controller == null),
         'Provide either values or controller',
       ),
       _values = values;

  final List<double?>? _values;
  final SignalRibbonController? controller;
  final Color color;
  final double idleHeight;
  final double barWidth;
  final double minGap;
  final double maxGap;

  /// 上下留白；小尺寸轨迹可以收紧，让高低差更明显。
  final double verticalInset;

  /// 从旧到新排列的采样值；`null` 表示该时刻没有观测，绘制时留空。
  List<double?> get values => _values ?? controller!.snapshot();

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: SizedBox.expand(
      child: CustomPaint(
        painter: _SignalRibbonPainter(
          values: _values,
          controller: controller,
          color: color,
          idleHeight: idleHeight,
          barWidth: barWidth,
          minGap: minGap,
          maxGap: maxGap,
          verticalInset: verticalInset,
        ),
      ),
    ),
  );
}

class _SignalRibbonPainter extends CustomPainter {
  _SignalRibbonPainter({
    required this.values,
    required this.controller,
    required this.color,
    required this.idleHeight,
    required this.barWidth,
    required this.minGap,
    required this.maxGap,
    required this.verticalInset,
  }) : super(repaint: controller);

  final List<double?>? values;
  final SignalRibbonController? controller;
  final Color color;
  final double idleHeight;
  final double barWidth;
  final double minGap;
  final double maxGap;
  final double verticalInset;

  @override
  void paint(Canvas canvas, Size size) {
    final activeController = controller;
    final staticValues = values;
    final valueCount = activeController?.length ?? staticValues?.length ?? 0;
    if (size.isEmpty || valueCount == 0) {
      return;
    }
    final inset = math.min(12.0, size.width * 0.1);
    final available = size.width - inset * 2;
    final count = ((available + minGap) / (barWidth + minGap)).floor().clamp(
      1,
      40,
    );
    final gap = count == 1
        ? 0.0
        : ((available - count * barWidth) / (count - 1)).clamp(0.0, maxGap);
    final total = count * barWidth + (count - 1) * gap;
    final start = (size.width - total) / 2;
    final center = size.height / 2;
    final maxHeight = math.max(idleHeight, size.height - verticalInset * 2);
    final paint = Paint()..style = PaintingStyle.fill;

    for (var index = 0; index < count; index++) {
      final position = count == 1
          ? 0.0
          : index / (count - 1) * (valueCount - 1);
      final left = position.floor();
      final right = position.ceil();
      final double? leftValue = activeController != null
          ? activeController.valueAt(left)
          : staticValues![left];
      final double? rightValue = activeController != null
          ? activeController.valueAt(right)
          : staticValues![right];
      if (leftValue == null || rightValue == null) {
        continue;
      }
      final fraction = position - left;
      final level = (leftValue * (1 - fraction) + rightValue * fraction).clamp(
        0.0,
        1.0,
      );
      final height = idleHeight + level * (maxHeight - idleHeight);
      paint.color = color.withValues(alpha: 0.24 + level * 0.66);
      final rect = Rect.fromLTWH(
        start + index * (barWidth + gap),
        center - height / 2,
        barWidth,
        height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(barWidth / 2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SignalRibbonPainter oldDelegate) =>
      oldDelegate.controller != controller ||
      oldDelegate.color != color ||
      oldDelegate.idleHeight != idleHeight ||
      oldDelegate.barWidth != barWidth ||
      oldDelegate.minGap != minGap ||
      oldDelegate.maxGap != maxGap ||
      oldDelegate.verticalInset != verticalInset ||
      (controller == null && !listEquals(oldDelegate.values, values));
}
