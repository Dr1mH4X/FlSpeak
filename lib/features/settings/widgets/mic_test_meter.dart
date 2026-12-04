import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models.dart';
import '../../../core/providers.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/signal_ribbon.dart';

/// 测试麦克风期间的拾音电平：只消费 `mic` 分量，50Hz 读数只重建这块画布；
/// 应用切入后台或祖先 `TickerMode` 关闭时停止监听，测试本身不受影响。
class MicTestMeter extends ConsumerStatefulWidget {
  const MicTestMeter({super.key});

  @override
  ConsumerState<MicTestMeter> createState() => _MicTestMeterState();
}

class _MicTestMeterState extends ConsumerState<MicTestMeter>
    with WidgetsBindingObserver {
  static const _historyLength = 16;

  bool _isForeground = true;
  bool _isTickerEnabled = true;
  ProviderSubscription<AsyncValue<VoiceLevels>>? _levelsSub;

  /// 最近约 320ms 的拾音电平，每个新读数左移一格。
  List<double> _history = List.filled(_historyLength, 0);

  static bool _isLifecycleVisible(AppLifecycleState? state) => switch (state) {
    AppLifecycleState.hidden ||
    AppLifecycleState.paused ||
    AppLifecycleState.detached => false,
    AppLifecycleState.resumed || AppLifecycleState.inactive || null => true,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isForeground = _isLifecycleVisible(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isTickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncListening();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isForeground = _isLifecycleVisible(state);
    if (_isForeground == isForeground) {
      return;
    }
    _isForeground = isForeground;
    _syncListening();
  }

  void _syncListening() {
    if (_isForeground && _isTickerEnabled) {
      _levelsSub ??= ref.listenManual<AsyncValue<VoiceLevels>>(
        voiceLevelsProvider,
        (_, next) {
          final levels = next.value;
          if (levels == null || !mounted) {
            return;
          }
          setState(() {
            _history = [
              ..._history.skip(1),
              levels.mic.clamp(0.0, 1.0).toDouble(),
            ];
          });
        },
      );
      return;
    }
    _levelsSub?.close();
    _levelsSub = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _levelsSub?.close();
    _levelsSub = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SignalRibbon(
      values: _history,
      color: context.scheme.primary,
      verticalInset: 4,
    ),
  );
}
