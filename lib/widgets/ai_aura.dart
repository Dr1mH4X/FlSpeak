import 'dart:math' as math;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../core/preferences.dart';
import '../theme/app_motion.dart';

/// 识别 `TeamSpeakClaw` 专属交互的 `app_name` 标识（忽略大小写与首尾空白）。
const String tsClawAppName = 'teamspeakclaw';

/// 判断成员是否为经 OpenProtocol 宣称的 `TeamSpeakClaw` 助手节点。
bool isTsClawClient(ClientView client) {
  if (client.clientType == ClientType.standard ||
      client.clientType == ClientType.flSpeak) {
    return false;
  }
  final normalized = client.appName?.trim().toLowerCase();
  if (normalized == null || normalized.isEmpty) {
    return false;
  }
  return normalized == tsClawAppName ||
      normalized.startsWith('$tsClawAppName v');
}

/// 读取 `TeamSpeakClaw` 宣称的触发前缀（去除首尾空白；未宣称时返回 `null`）。
String? tsClawTriggerPrefixOf(ClientView client) {
  if (!isTsClawClient(client)) {
    return null;
  }
  final prefix = client.botCommandPrefix?.trim();
  if (prefix == null || prefix.isEmpty) {
    return null;
  }
  return prefix;
}

bool _isWhitespaceUnit(int unit) =>
    unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D;

bool _isAsciiWordUnit(int unit) =>
    (unit >= 0x30 && unit <= 0x39) ||
    (unit >= 0x41 && unit <= 0x5A) ||
    (unit >= 0x61 && unit <= 0x7A) ||
    unit == 0x5F;

bool _startsWithIgnoreCase(String text, String prefix) {
  if (text.length < prefix.length) {
    return false;
  }
  return text.substring(0, prefix.length).toLowerCase() == prefix.toLowerCase();
}

/// 判断输入文本是否命中该 `TeamSpeakClaw` 节点宣称的频道触发前缀。
bool matchesTsClawTriggerPrefix(String text, ClientView client) {
  if (text.isEmpty || !isTsClawClient(client)) {
    return false;
  }
  final prefix = tsClawTriggerPrefixOf(client);
  if (prefix != null) {
    if (!_startsWithIgnoreCase(text, prefix)) {
      return false;
    }
    if (text.length == prefix.length) {
      return prefix.length > 1 || client.botCommands.isEmpty;
    }
    final lastPrefixUnit = prefix.codeUnitAt(prefix.length - 1);
    final nextUnit = text.codeUnitAt(prefix.length);
    if (_isAsciiWordUnit(lastPrefixUnit)) {
      if (!_isAsciiWordUnit(nextUnit)) {
        return true;
      }
      final rest = text.substring(prefix.length);
      for (final cmd in client.botCommands) {
        if (cmd.name.isEmpty) {
          continue;
        }
        if (_startsWithIgnoreCase(rest, cmd.name) &&
            (rest.length == cmd.name.length ||
                _isWhitespaceUnit(rest.codeUnitAt(cmd.name.length)))) {
          return true;
        }
      }
      return false;
    }
    // 单字符标点前缀（如 `!`）且声明了明确命令列表时，只匹配该节点自身命令，
    // 避免与同频道其他机器人（如 `!play`）冲突。
    if (prefix.length == 1 && client.botCommands.isNotEmpty) {
      final rest = text.substring(prefix.length);
      for (final cmd in client.botCommands) {
        if (cmd.name.isEmpty) {
          continue;
        }
        if (_startsWithIgnoreCase(rest, cmd.name) &&
            (rest.length == cmd.name.length ||
                _isWhitespaceUnit(rest.codeUnitAt(cmd.name.length)))) {
          return true;
        }
      }
      return false;
    }
    // 纯标点触发前缀忽略连续重复标点（如 `!!!`）。
    return nextUnit != lastPrefixUnit;
  }
  if (client.botCommands.isEmpty || !text.startsWith('/')) {
    return false;
  }
  final rest = text.substring(1);
  for (final cmd in client.botCommands) {
    if (cmd.name.isEmpty) {
      continue;
    }
    if (_startsWithIgnoreCase(rest, cmd.name) &&
        (rest.length == cmd.name.length ||
            _isWhitespaceUnit(rest.codeUnitAt(cmd.name.length)))) {
      return true;
    }
  }
  return false;
}

/// 判断输入文本是否包含对指定昵称的 `@` 提及（位于行首或空白之后，避免误匹配邮箱）。
bool matchesTsClawMention(String text, String nickname) {
  final target = nickname.trim();
  if (text.isEmpty || target.isEmpty) {
    return false;
  }
  final lowerText = text.toLowerCase();
  final lowerTarget = target.toLowerCase();
  final targetEndsWord = _isAsciiWordUnit(
    lowerTarget.codeUnitAt(lowerTarget.length - 1),
  );
  var searchFrom = 0;
  while (searchFrom < lowerText.length) {
    final atIndex = lowerText.indexOf('@', searchFrom);
    if (atIndex < 0) {
      return false;
    }
    final validStart =
        atIndex == 0 || _isWhitespaceUnit(lowerText.codeUnitAt(atIndex - 1));
    final nameStart = atIndex + 1;
    final nameEnd = nameStart + lowerTarget.length;
    if (validStart &&
        nameEnd <= lowerText.length &&
        lowerText.startsWith(lowerTarget, nameStart)) {
      if (nameEnd == lowerText.length) {
        return true;
      }
      final nextUnit = lowerText.codeUnitAt(nameEnd);
      if (_isWhitespaceUnit(nextUnit) ||
          (targetEndsWord && !_isAsciiWordUnit(nextUnit)) ||
          _isMentionBoundaryPunctuation(nextUnit)) {
        return true;
      }
    }
    searchFrom = atIndex + 1;
  }
  return false;
}

bool _isMentionBoundaryPunctuation(int unit) =>
    unit == 0x2C || // ,
    unit == 0x2E || // .
    unit == 0x3A || // :
    unit == 0x3B || // ;
    unit == 0x21 || // !
    unit == 0x3F || // ?
    unit == 0xFF0C || // ，
    unit == 0x3002 || // 。
    unit == 0xFF1A || // ：
    unit == 0xFF1B || // ；
    unit == 0xFF01 || // ！
    unit == 0xFF1F; // ？

/// 聊天输入框 AI 光晕所处状态。
enum AiComposerAuraMode {
  /// 常态：未触发 AI 交互。
  off,

  /// 待命微光：私聊 `TeamSpeakClaw` 且未聚焦、无草稿。
  standby,

  /// 唤醒流光：频道命中触发前缀 / `@` 提及，或私聊聚焦 / 有草稿。
  active,

  /// 思考呼吸：私聊 `TeamSpeakClaw` 且对端处于输入中。
  thinking,
}

/// 根据当前聊天范围、输入草稿、焦点与在场 `TeamSpeakClaw` 节点解析输入框光晕状态。
AiComposerAuraMode resolveAiComposerAuraMode({
  required ChatScope scope,
  required bool canSend,
  required String text,
  required bool hasFocus,
  required bool hasAttachment,
  required ClientView? selectedRecipient,
  required bool isSelectedRecipientTyping,
  required List<ClientView> channelTsClawClients,
}) {
  if (!canSend) {
    return AiComposerAuraMode.off;
  }
  switch (scope) {
    case ChatScope.server:
      return AiComposerAuraMode.off;
    case ChatScope.direct:
      final recipient = selectedRecipient;
      if (recipient == null || !isTsClawClient(recipient)) {
        return AiComposerAuraMode.off;
      }
      if (isSelectedRecipientTyping) {
        return AiComposerAuraMode.thinking;
      }
      if (hasFocus || text.trim().isNotEmpty || hasAttachment) {
        return AiComposerAuraMode.active;
      }
      return AiComposerAuraMode.standby;
    case ChatScope.channel:
      if (channelTsClawClients.isEmpty || text.isEmpty) {
        return AiComposerAuraMode.off;
      }
      for (final bot in channelTsClawClients) {
        if (matchesTsClawTriggerPrefix(text, bot) ||
            matchesTsClawMention(text, bot.nickname)) {
          return AiComposerAuraMode.active;
        }
      }
      return AiComposerAuraMode.off;
  }
}

/// FlSpeak 专属三色棱镜调色板：固定品牌红粉 + 桥梁蓝 + 生态绿。
///
/// 红粉（~338°）与绿（~154°）在色轮上近乎正互补，闭环扫描按
/// `红粉 → 蓝 → 绿 → 蓝 → 红粉` 对称排布，避免 sRGB 插值经过灰浊中段。
@immutable
class AiAuraPalette {
  const AiAuraPalette({
    required this.rose,
    required this.blue,
    required this.green,
    required this.isDark,
  });

  /// 亮色棱镜：直接使用应用固定品牌红粉 `#C44D78` + 蓝 + 翡翠绿。
  static const AiAuraPalette light = AiAuraPalette(
    rose: Color(defaultPrimaryColor),
    blue: Color(0xFF007AFF),
    green: Color(0xFF1F9D68),
    isDark: false,
  );

  /// 暗色 / 纯黑 OLED：在品牌红粉色相上微提亮度以保持深底通透感。
  static const AiAuraPalette dark = AiAuraPalette(
    rose: Color(0xFFE85D90),
    blue: Color(0xFF4DA3FF),
    green: Color(0xFF3FBF87),
    isDark: true,
  );

  static AiAuraPalette of(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  final Color rose;
  final Color blue;
  final Color green;
  final bool isDark;

  static const List<double> sweepStops = <double>[
    0.00,
    0.08,
    0.26,
    0.43,
    0.57,
    0.74,
    0.92,
    1.00,
  ];

  List<Color> get linearColors => <Color>[rose, blue, green];

  List<Color> sweepColors(double alpha) {
    final a = alpha.clamp(0.0, 1.0);
    final r = rose.withValues(alpha: a);
    final b = blue.withValues(alpha: a);
    final g = green.withValues(alpha: a);
    return <Color>[r, r, b, g, g, b, r, r];
  }
}

RSuperellipse _clampedSuperellipse(Rect rect, BorderRadius radius) {
  final limit = Radius.circular(rect.shortestSide / 2);
  final clamped = BorderRadius.only(
    topLeft: radius.topLeft.clamp(maximum: limit),
    topRight: radius.topRight.clamp(maximum: limit),
    bottomLeft: radius.bottomLeft.clamp(maximum: limit),
    bottomRight: radius.bottomRight.clamp(maximum: limit),
  );
  return clamped.toRSuperellipse(rect);
}

/// 频道树、成员详情与补全列表复用的静态三色星芒徽标（零 Ticker 开销）。
class AiClientBadge extends StatelessWidget {
  const AiClientBadge({this.size = 13, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    final palette = AiAuraPalette.of(Theme.of(context).brightness);
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: palette.linearColors,
      ).createShader(bounds),
      child: Icon(Icons.auto_awesome_rounded, size: size, color: Colors.white),
    );
  }
}

/// 聊天输入框棱镜流光边与克制外晕容器。
///
/// 仅在叶级 `RepaintBoundary` 内重绘，不触发父级或消息列表重建；
/// 后台休眠（`TickerMode`）自动停帧，减少动效模式降级为静态三色棱镜边。
class AiComposerAura extends StatefulWidget {
  const AiComposerAura({
    required this.mode,
    required this.borderRadius,
    required this.child,
    this.restingBorderColor,
    this.compact = false,
    super.key,
  });

  final AiComposerAuraMode mode;
  final BorderRadius borderRadius;

  /// 常态下沿超椭圆绘制的静态轮廓色；传入时随光晕渐入无缝淡出。
  final Color? restingBorderColor;

  /// 窄屏紧凑底栏启用更收敛的外晕扩散，避免触碰底栏边界。
  final bool compact;
  final Widget child;

  @override
  State<AiComposerAura> createState() => _AiComposerAuraState();
}

class _AiComposerAuraState extends State<AiComposerAura>
    with TickerProviderStateMixin {
  static const Duration _flowPeriod = Duration(milliseconds: 6800);

  late final AnimationController _flow = AnimationController(
    vsync: this,
    duration: _flowPeriod,
  );
  late final AnimationController _level = AnimationController(
    vsync: this,
    value: _targetLevel(widget.mode),
    duration: Motion.spatialFast,
    reverseDuration: Motion.effectsDefault,
  );
  late final AnimationController _thinking = AnimationController(
    vsync: this,
    value: widget.mode == AiComposerAuraMode.thinking ? 1.0 : 0.0,
    duration: Motion.effectsDefault,
  );
  late final Listenable _repaint = Listenable.merge(<Listenable>[
    _flow,
    _level,
    _thinking,
  ]);

  bool _reduceMotion = false;
  bool _tickerEnabled = true;

  static double _targetLevel(AiComposerAuraMode mode) => switch (mode) {
    AiComposerAuraMode.off => 0.0,
    AiComposerAuraMode.standby => 0.44,
    AiComposerAuraMode.active => 1.0,
    AiComposerAuraMode.thinking => 1.0,
  };

  @override
  void initState() {
    super.initState();
    _level.addStatusListener(_handleLevelStatus);
  }

  void _handleLevelStatus(AnimationStatus status) {
    if ((status == AnimationStatus.dismissed ||
            status == AnimationStatus.completed) &&
        widget.mode == AiComposerAuraMode.off &&
        _level.value <= 0.001 &&
        _flow.isAnimating) {
      _flow.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncAnimations(snap: _reduceMotion);
  }

  @override
  void didUpdateWidget(covariant AiComposerAura oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode) {
      _syncAnimations(snap: _reduceMotion);
    }
  }

  void _syncAnimations({required bool snap}) {
    final targetLevel = _targetLevel(widget.mode);
    final targetThinking = widget.mode == AiComposerAuraMode.thinking
        ? 1.0
        : 0.0;

    if (snap || !_tickerEnabled) {
      _level.value = targetLevel;
      _thinking.value = targetThinking;
      _flow.stop();
      return;
    }

    if ((_level.value - targetLevel).abs() > 0.001) {
      final rising = targetLevel > _level.value;
      _level.animateTo(
        targetLevel,
        duration: rising ? Motion.spatialFast : Motion.effectsDefault,
        curve: rising ? Motion.effectsDefaultCurve : Motion.effectsFastCurve,
      );
    }

    if ((_thinking.value - targetThinking).abs() > 0.001) {
      _thinking.animateTo(
        targetThinking,
        duration: Motion.effectsDefault,
        curve: Motion.effectsDefaultCurve,
      );
    }

    final shouldFlow =
        widget.mode != AiComposerAuraMode.off || _level.value > 0.001;
    if (shouldFlow) {
      if (!_flow.isAnimating) {
        _flow.repeat();
      }
    } else if (_flow.isAnimating) {
      _flow.stop();
    }
  }

  @override
  void dispose() {
    _level.removeStatusListener(_handleLevelStatus);
    _flow.dispose();
    _level.dispose();
    _thinking.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AiAuraPalette.of(Theme.of(context).brightness);
    return RepaintBoundary(
      child: CustomPaint(
        painter: _AiComposerHaloPainter(
          repaint: _repaint,
          flow: _flow,
          level: _level,
          thinking: _thinking,
          palette: palette,
          borderRadius: widget.borderRadius,
          compact: widget.compact,
          reduceMotion: _reduceMotion,
        ),
        foregroundPainter: _AiComposerRimPainter(
          repaint: _repaint,
          flow: _flow,
          level: _level,
          thinking: _thinking,
          palette: palette,
          borderRadius: widget.borderRadius,
          restingBorderColor: widget.restingBorderColor,
          reduceMotion: _reduceMotion,
        ),
        child: widget.child,
      ),
    );
  }
}

class _AiComposerHaloPainter extends CustomPainter {
  _AiComposerHaloPainter({
    required Listenable repaint,
    required this.flow,
    required this.level,
    required this.thinking,
    required this.palette,
    required this.borderRadius,
    required this.compact,
    required this.reduceMotion,
  }) : super(repaint: repaint);

  final Animation<double> flow;
  final Animation<double> level;
  final Animation<double> thinking;
  final AiAuraPalette palette;
  final BorderRadius borderRadius;
  final bool compact;
  final bool reduceMotion;

  @override
  void paint(Canvas canvas, Size size) {
    final intensity = level.value.clamp(0.0, 1.0);
    if (size.isEmpty || intensity <= 0.001) {
      return;
    }
    final rect = Offset.zero & size;
    final shape = _clampedSuperellipse(rect, borderRadius);
    final angle = reduceMotion ? -math.pi / 4 : flow.value * 2 * math.pi;
    final breath = reduceMotion
        ? 0.0
        : (0.5 + 0.5 * math.sin(flow.value * 4 * math.pi)) * thinking.value;

    final outerBlur = (palette.isDark ? 14.0 : 10.0) * (compact ? 0.72 : 1.0);
    final innerBlur = (palette.isDark ? 5.0 : 3.5) * (compact ? 0.8 : 1.0);
    final outerInflate =
        (compact ? 1.5 : 2.5) * intensity * (1.0 + 0.25 * breath);
    final outerAlpha =
        (palette.isDark ? 0.24 : 0.12) * intensity * (1.0 + 0.34 * breath);
    final innerAlpha =
        (palette.isDark ? 0.34 : 0.18) * intensity * (1.0 + 0.22 * breath);

    final reach = outerBlur * 2.5 + outerInflate + 6.0;
    final clipPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(rect.inflate(reach))
      ..addRSuperellipse(shape);

    canvas
      ..save()
      ..clipPath(clipPath);

    final outerRect = rect.shift(Offset(0, compact ? 1.0 : 2.0));
    final outerShape = _clampedSuperellipse(
      outerRect,
      borderRadius,
    ).inflate(outerInflate);
    canvas.drawRSuperellipse(
      outerShape,
      Paint()
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, outerBlur)
        ..shader = SweepGradient(
          colors: palette.sweepColors(outerAlpha),
          stops: AiAuraPalette.sweepStops,
          transform: GradientRotation(angle),
        ).createShader(rect.inflate(outerInflate + outerBlur)),
    );

    canvas.drawRSuperellipse(
      shape.inflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 3.0 : 4.0
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, innerBlur)
        ..shader = SweepGradient(
          colors: palette.sweepColors(innerAlpha),
          stops: AiAuraPalette.sweepStops,
          transform: GradientRotation(angle),
        ).createShader(rect.inflate(innerBlur)),
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AiComposerHaloPainter oldDelegate) =>
      oldDelegate.palette != palette ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.compact != compact ||
      oldDelegate.reduceMotion != reduceMotion;
}

class _AiComposerRimPainter extends CustomPainter {
  _AiComposerRimPainter({
    required Listenable repaint,
    required this.flow,
    required this.level,
    required this.thinking,
    required this.palette,
    required this.borderRadius,
    required this.restingBorderColor,
    required this.reduceMotion,
  }) : super(repaint: repaint);

  final Animation<double> flow;
  final Animation<double> level;
  final Animation<double> thinking;
  final AiAuraPalette palette;
  final BorderRadius borderRadius;
  final Color? restingBorderColor;
  final bool reduceMotion;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final rect = Offset.zero & size;
    final shape = _clampedSuperellipse(rect, borderRadius);
    final intensity = level.value.clamp(0.0, 1.0);

    final resting = restingBorderColor;
    if (resting != null && intensity < 0.999) {
      final restingAlpha = resting.a * (1.0 - intensity).clamp(0.0, 1.0);
      if (restingAlpha > 0.001) {
        canvas.drawRSuperellipse(
          shape.deflate(0.5),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0
            ..color = resting.withValues(alpha: restingAlpha),
        );
      }
    }

    if (intensity <= 0.001) {
      return;
    }

    final angle = reduceMotion ? -math.pi / 4 : flow.value * 2 * math.pi;
    final breath = reduceMotion
        ? 0.0
        : (0.5 + 0.5 * math.sin(flow.value * 4 * math.pi)) * thinking.value;

    final strokeWidth = 1.2 + 0.65 * intensity + 0.2 * breath;
    final rimAlpha =
        ((palette.isDark ? 0.94 : 0.88) *
                (0.45 + 0.55 * intensity) *
                (1.0 + 0.1 * breath))
            .clamp(0.0, 1.0);

    canvas.drawRSuperellipse(
      shape.deflate(strokeWidth / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..shader = SweepGradient(
          colors: palette.sweepColors(rimAlpha),
          stops: AiAuraPalette.sweepStops,
          transform: GradientRotation(angle),
        ).createShader(rect),
    );

    // 棱镜微高光：沿顶部内弧叠一道极细柔光，贴合 prism_ui 玻璃折射质感。
    final sheenAlpha = (palette.isDark ? 0.24 : 0.30) * intensity;
    canvas.drawRSuperellipse(
      shape.deflate(strokeWidth + 0.35),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Colors.white.withValues(alpha: sheenAlpha),
            Colors.white.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.45],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(covariant _AiComposerRimPainter oldDelegate) =>
      oldDelegate.palette != palette ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.restingBorderColor != restingBorderColor ||
      oldDelegate.reduceMotion != reduceMotion;
}

/// `TeamSpeakClaw` 说话时的三色流光头像环与扩散光晕。
///
/// 2px 主环沿圆周慢速流转，外晕按头像尺寸自适应收敛以适配 26–56px 全档位；
/// 减少动效时保留静态三色环，后台休眠自动停帧。
class AiSpeakingHalo extends StatefulWidget {
  const AiSpeakingHalo({required this.size, required this.child, super.key});

  final double size;
  final Widget child;

  @override
  State<AiSpeakingHalo> createState() => _AiSpeakingHaloState();
}

class _AiSpeakingHaloState extends State<AiSpeakingHalo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (_reduceMotion || !tickerEnabled) {
      _controller.stop();
      _controller.value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AiAuraPalette.of(Theme.of(context).brightness);
    return RepaintBoundary(
      child: CustomPaint(
        painter: _reduceMotion
            ? null
            : _AiSpeakingOuterHaloPainter(
                animation: _controller,
                palette: palette,
                avatarSize: widget.size,
              ),
        foregroundPainter: _AiSpeakingRingPainter(
          animation: _controller,
          palette: palette,
          reduceMotion: _reduceMotion,
        ),
        child: widget.child,
      ),
    );
  }
}

class _AiSpeakingOuterHaloPainter extends CustomPainter {
  _AiSpeakingOuterHaloPainter({
    required this.animation,
    required this.palette,
    required this.avatarSize,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final AiAuraPalette palette;
  final double avatarSize;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final center = size.center(Offset.zero);
    final baseRadius = math.min(size.width, size.height) / 2;
    final angle = animation.value * 2 * math.pi;
    final t = Curves.easeOutCubic.transform(animation.value);
    final maxSpread = math.min(6.0, avatarSize * 0.22);

    // 紧贴头像外缘的柔和三色辉光。
    final glowBlur = avatarSize >= 40 ? 4.5 : 2.8;
    final glowAlpha = palette.isDark ? 0.42 : 0.26;
    final glowRect = Rect.fromCircle(center: center, radius: baseRadius + 2.0);
    canvas.drawCircle(
      center,
      baseRadius + 0.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = avatarSize >= 40 ? 3.0 : 2.2
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, glowBlur)
        ..shader = SweepGradient(
          colors: palette.sweepColors(glowAlpha),
          stops: AiAuraPalette.sweepStops,
          transform: GradientRotation(angle),
        ).createShader(glowRect),
    );

    // 节奏同呼吸的三色外扩波纹。
    final pulseRadius = baseRadius + 1.0 + maxSpread * t;
    final pulseAlpha = (palette.isDark ? 0.54 : 0.38) * (1.0 - t);
    if (pulseAlpha > 0.005) {
      final pulseRect = Rect.fromCircle(center: center, radius: pulseRadius);
      canvas.drawCircle(
        center,
        pulseRadius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = (2.2 - 1.0 * t).clamp(0.8, 2.2)
          ..shader = SweepGradient(
            colors: palette.sweepColors(pulseAlpha),
            stops: AiAuraPalette.sweepStops,
            transform: GradientRotation(angle),
          ).createShader(pulseRect),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _AiSpeakingOuterHaloPainter oldDelegate) =>
      oldDelegate.animation != animation ||
      oldDelegate.palette != palette ||
      oldDelegate.avatarSize != avatarSize;
}

class _AiSpeakingRingPainter extends CustomPainter {
  _AiSpeakingRingPainter({
    required this.animation,
    required this.palette,
    required this.reduceMotion,
  }) : super(repaint: reduceMotion ? null : animation);

  final Animation<double> animation;
  final AiAuraPalette palette;
  final bool reduceMotion;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    const strokeWidth = 2.0;
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - strokeWidth / 2;
    if (radius <= 0) {
      return;
    }
    final rect = Rect.fromCircle(center: center, radius: radius);
    final angle = reduceMotion ? -math.pi / 4 : animation.value * 2 * math.pi;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..shader = SweepGradient(
          colors: palette.sweepColors(1.0),
          stops: AiAuraPalette.sweepStops,
          transform: GradientRotation(angle),
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(covariant _AiSpeakingRingPainter oldDelegate) =>
      oldDelegate.animation != animation ||
      oldDelegate.palette != palette ||
      oldDelegate.reduceMotion != reduceMotion;
}
