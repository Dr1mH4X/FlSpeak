import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// 环形传输进度指示器：支持不确定态旋转弧与平滑插值的确定态进度弧，并尊重减少动态效果偏好。
class ProgressRing extends StatefulWidget {
  const ProgressRing({
    this.progress,
    this.size = 32,
    this.strokeWidth = 2.5,
    this.color,
    this.trackColor,
    this.child,
    this.semanticLabel,
    super.key,
  });

  /// `null` 表示不确定态；`0.0..=1.0` 表示确定进度。
  final double? progress;
  final double size;
  final double strokeWidth;
  final Color? color;
  final Color? trackColor;
  final Widget? child;
  final String? semanticLabel;

  @override
  State<ProgressRing> createState() => _ProgressRingState();
}

class _ProgressRingState extends State<ProgressRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant ProgressRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final shouldSpin = widget.progress == null && !_reduceMotion;
    if (shouldSpin) {
      if (!_spin.isAnimating) {
        _spin.repeat();
      }
    } else if (_spin.isAnimating) {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeColor = widget.color ?? Theme.of(context).colorScheme.primary;
    final resolvedTrack =
        widget.trackColor ?? activeColor.withValues(alpha: 0.18);
    final progress = widget.progress?.clamp(0.0, 1.0);

    final Widget ring;
    if (progress == null) {
      ring = _reduceMotion
          ? CustomPaint(
              painter: _ProgressRingPainter(
                progress: null,
                rotation: 0,
                strokeWidth: widget.strokeWidth,
                color: activeColor,
                trackColor: resolvedTrack,
              ),
            )
          : AnimatedBuilder(
              animation: _spin,
              builder: (context, _) => CustomPaint(
                painter: _ProgressRingPainter(
                  progress: null,
                  rotation: _spin.value,
                  strokeWidth: widget.strokeWidth,
                  color: activeColor,
                  trackColor: resolvedTrack,
                ),
              ),
            );
    } else {
      ring = TweenAnimationBuilder<double>(
        tween: Tween<double>(end: progress),
        duration: _reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        builder: (context, value, _) => CustomPaint(
          painter: _ProgressRingPainter(
            progress: value,
            rotation: 0,
            strokeWidth: widget.strokeWidth,
            color: activeColor,
            trackColor: resolvedTrack,
          ),
        ),
      );
    }

    final content = SizedBox.square(
      dimension: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(child: ring),
          if (widget.child != null) widget.child!,
        ],
      ),
    );

    if (widget.semanticLabel == null) {
      return content;
    }
    return Semantics(
      label: widget.semanticLabel,
      value: progress == null ? null : '${(progress * 100).round()}%',
      child: content,
    );
  }
}

class _ProgressRingPainter extends CustomPainter {
  const _ProgressRingPainter({
    required this.progress,
    required this.rotation,
    required this.strokeWidth,
    required this.color,
    required this.trackColor,
  });

  final double? progress;
  final double rotation;
  final double strokeWidth;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    if (radius <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..color = trackColor;
    canvas.drawCircle(center, radius, trackPaint);

    final valuePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..color = color;

    final ratio = progress;
    if (ratio == null) {
      canvas.drawArc(
        rect,
        -math.pi / 2 + rotation * math.pi * 2,
        math.pi * 0.75,
        false,
        valuePaint,
      );
      return;
    }
    if (ratio <= 0) return;
    canvas.drawArc(rect, -math.pi / 2, ratio * math.pi * 2, false, valuePaint);
  }

  @override
  bool shouldRepaint(covariant _ProgressRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.rotation != rotation ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor;
}
