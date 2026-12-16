import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models.dart';
import '../../../core/power_mode.dart';
import '../../../core/providers.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/signal_ribbon.dart';

/// 测试麦克风期间的拾音电平：只消费 `mic` 分量，50Hz 读数通过 `SignalRibbonController`
/// 独立重绘而不重建 Widget 树；应用切入后台或祖先 `TickerMode` 关闭时停止监听。
class MicTestMeter extends ConsumerStatefulWidget {
  const MicTestMeter({super.key});

  @override
  ConsumerState<MicTestMeter> createState() => _MicTestMeterState();
}

class _MicTestMeterState extends ConsumerState<MicTestMeter> {
  static const _historyLength = 16;

  final SignalRibbonController _controller = SignalRibbonController(
    length: _historyLength,
  );
  bool _isForeground = true;
  bool _isTickerEnabled = true;
  ProviderSubscription<bool>? _foregroundSub;
  ProviderSubscription<Stream<VoiceLevels>>? _levelsProviderSub;
  StreamSubscription<VoiceLevels>? _levelsStreamSub;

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

  void _attachLevelsStream(Stream<VoiceLevels> stream) {
    final prev = _levelsStreamSub;
    _levelsStreamSub = stream.listen((levels) {
      if (!mounted) {
        return;
      }
      _controller.push(levels.mic);
    });
    if (prev != null) {
      unawaited(prev.cancel());
    }
  }

  void _syncListening() {
    if (_isForeground && _isTickerEnabled) {
      _levelsProviderSub ??= ref.listenManual<Stream<VoiceLevels>>(
        voiceLevelsProvider,
        (_, nextStream) {
          if (!mounted) {
            return;
          }
          _attachLevelsStream(nextStream);
        },
        fireImmediately: true,
      );
      return;
    }
    _levelsProviderSub?.close();
    _levelsProviderSub = null;
    final pendingCancel = _levelsStreamSub?.cancel();
    _levelsStreamSub = null;
    if (pendingCancel != null) {
      unawaited(pendingCancel);
    }
    _controller.clear();
  }

  @override
  void dispose() {
    _foregroundSub?.close();
    _foregroundSub = null;
    _levelsProviderSub?.close();
    _levelsProviderSub = null;
    final pendingCancel = _levelsStreamSub?.cancel();
    _levelsStreamSub = null;
    if (pendingCancel != null) {
      unawaited(pendingCancel);
    }
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SignalRibbon(
      controller: _controller,
      color: context.scheme.primary,
      verticalInset: 4,
    ),
  );
}
