import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models.dart';
import '../../../core/power_mode.dart';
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

class _MicTestMeterState extends ConsumerState<MicTestMeter> {
  static const _historyLength = 16;

  bool _isForeground = true;
  bool _isTickerEnabled = true;
  ProviderSubscription<bool>? _foregroundSub;
  ProviderSubscription<AsyncValue<VoiceLevels>>? _levelsSub;

  /// 最近约 320ms 的拾音电平，每个新读数左移一格。
  List<double> _history = List.filled(_historyLength, 0);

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
      _syncListening();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isTickerEnabled = TickerMode.valuesOf(context).enabled;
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
          final sample = levels.mic.clamp(0.0, 1.0).toDouble();
          if (sample == 0.0 && !_history.any((value) => value != 0.0)) {
            return;
          }
          setState(() {
            _history = [..._history.skip(1), sample];
          });
        },
      );
      return;
    }
    final hadSub = _levelsSub != null;
    _levelsSub?.close();
    _levelsSub = null;
    if (_history.any((value) => value != 0.0)) {
      _history = List.filled(_historyLength, 0);
      if (hadSub && mounted) {
        setState(() {});
      }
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
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SignalRibbon(
      values: _history,
      color: context.scheme.primary,
      verticalInset: 4,
    ),
  );
}
