import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models.dart';
import '../../../core/power_mode.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/signal_ribbon.dart';

/// 所选声源的响度历史；电平与连接标记只重建这块画布，并在后台/遮挡时休眠。
class VoiceActivityRibbon extends ConsumerStatefulWidget {
  const VoiceActivityRibbon({super.key});

  @override
  ConsumerState<VoiceActivityRibbon> createState() =>
      _VoiceActivityRibbonState();
}

class _VoiceActivityRibbonState extends ConsumerState<VoiceActivityRibbon> {
  bool _isForeground = true;
  bool _isTickerEnabled = true;
  ProviderSubscription<bool>? _foregroundSub;
  ProviderSubscription<AsyncValue<VoiceLevels>>? _levelsSub;
  VoiceLevels _levels = VoiceLevels.silent;

  bool get _isActive => _isForeground && _isTickerEnabled;

  @override
  void initState() {
    super.initState();
    _isForeground = ref.read(isAppForegroundProvider);
    _foregroundSub = ref.listenManual<bool>(isAppForegroundProvider, (
      _,
      isForeground,
    ) {
      if (_isForeground == isForeground) {
        return;
      }
      _isForeground = isForeground;
      _syncListening(notify: true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isTickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncListening(notify: false);
  }

  void _syncListening({required bool notify}) {
    if (_isActive) {
      if (_levelsSub != null) {
        return;
      }
      var firingImmediately = true;
      _levelsSub = ref.listenManual<AsyncValue<VoiceLevels>>(
        voiceLevelsProvider,
        (_, next) {
          final levels = next.value;
          if (levels == null || !mounted || identical(levels, _levels)) {
            return;
          }
          if (firingImmediately && !notify) {
            _levels = levels;
            return;
          }
          setState(() => _levels = levels);
        },
        fireImmediately: true,
      );
      firingImmediately = false;
      if (notify && mounted) {
        setState(() {});
      }
      return;
    }

    final hadSub = _levelsSub != null;
    _levelsSub?.close();
    _levelsSub = null;
    if ((hadSub || !identical(_levels, VoiceLevels.silent)) &&
        notify &&
        mounted) {
      setState(() => _levels = VoiceLevels.silent);
    } else {
      _levels = VoiceLevels.silent;
    }
  }

  @override
  void dispose() {
    _foregroundSub?.close();
    _foregroundSub = null;
    _levelsSub?.close();
    _levelsSub = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final source = ref.watch(
      preferencesProvider.select((prefs) => prefs.voiceMeterSource),
    );
    final connection = ref.watch(
      sessionViewProvider.select(
        (view) => (
          connected: view.connected,
          serverId: view.activeServerId,
          epoch: view.connectionEpoch,
          channelId: view.selfChannelId,
        ),
      ),
    );
    return ExcludeSemantics(
      child: _Ribbon(
        key: ValueKey((connection.serverId, connection.epoch)),
        levels: _isActive ? _levels : VoiceLevels.silent,
        source: source,
        connected: connection.connected && _isActive,
        inChannel: connection.channelId != null,
      ),
    );
  }
}

class _Ribbon extends StatefulWidget {
  const _Ribbon({
    required this.levels,
    required this.source,
    required this.connected,
    required this.inChannel,
    super.key,
  });

  final VoiceLevels levels;
  final VoiceMeterSource source;
  final bool connected;
  final bool inChannel;

  @override
  State<_Ribbon> createState() => _RibbonState();
}

class _RibbonState extends State<_Ribbon> {
  static const _historyLength = 24;

  /// 最近约 480ms 的电平，每个新读数左移一格。
  List<double> _history = List.filled(_historyLength, 0);

  double get _level {
    if (!widget.connected) {
      return 0;
    }
    return switch (widget.source) {
      VoiceMeterSource.microphone => widget.inChannel ? widget.levels.mic : 0,
      VoiceMeterSource.received => widget.levels.received,
    };
  }

  @override
  void initState() {
    super.initState();
    _history = [..._history.skip(1), _level.clamp(0.0, 1.0).toDouble()];
  }

  @override
  void didUpdateWidget(covariant _Ribbon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.connected) {
      _history = List.filled(_historyLength, 0);
      return;
    }
    final switched = widget.source != oldWidget.source;
    final channelChanged = widget.inChannel != oldWidget.inChannel;
    if (switched || channelChanged) {
      _history = List.filled(_historyLength, 0);
    }
    // 每个电平事件都是新对象；其他无关重建保持同一对象，
    // 不会把历史推快。
    if (switched ||
        channelChanged ||
        !identical(widget.levels, oldWidget.levels)) {
      final sample = _level.clamp(0.0, 1.0).toDouble();
      if (switched ||
          channelChanged ||
          sample != 0.0 ||
          _history.any((value) => value != 0.0)) {
        _history = [..._history.skip(1), sample];
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 音频线程已经完成平滑；界面直接绘制，避免插值再次延迟峰值。
    return SignalRibbon(values: _history, color: context.scheme.primary);
  }
}
