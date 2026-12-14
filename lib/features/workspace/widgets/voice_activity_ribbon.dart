import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models.dart';
import '../../../core/power_mode.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/signal_ribbon.dart';

/// 所选声源的响度历史：50Hz 电平经 `SignalRibbonController` 原地更新并仅触发独立画布重绘，
/// 零 Widget 树重建；应用进入后台或 `TickerMode` 关闭时自动停止监听。
class VoiceActivityRibbon extends ConsumerStatefulWidget {
  const VoiceActivityRibbon({super.key});

  @override
  ConsumerState<VoiceActivityRibbon> createState() =>
      _VoiceActivityRibbonState();
}

class _VoiceActivityRibbonState extends ConsumerState<VoiceActivityRibbon> {
  static const _historyLength = 24;

  final SignalRibbonController _controller = SignalRibbonController(
    length: _historyLength,
  );
  bool _isForeground = true;
  bool _isTickerEnabled = true;
  VoiceMeterSource _source = VoiceMeterSource.microphone;
  bool _connected = false;
  bool _inChannel = false;
  (String?, int)? _connectionKey;
  ProviderSubscription<bool>? _foregroundSub;
  ProviderSubscription<VoiceMeterSource>? _sourceSub;
  ProviderSubscription<
    ({bool connected, String? serverId, int epoch, int? channelId})
  >?
  _connectionSub;
  ProviderSubscription<Stream<VoiceLevels>>? _levelsProviderSub;
  StreamSubscription<VoiceLevels>? _levelsStreamSub;

  bool get _isActive => _isForeground && _isTickerEnabled;

  double _sampleFor(VoiceLevels levels) {
    if (!_connected || !_isActive) {
      return 0.0;
    }
    return switch (_source) {
      VoiceMeterSource.microphone => _inChannel ? levels.mic : 0.0,
      VoiceMeterSource.received => levels.received,
    };
  }

  @override
  void initState() {
    super.initState();
    _isForeground = ref.read(isAppForegroundProvider);
    _source = ref.read(preferencesProvider).voiceMeterSource;
    final view = ref.read(sessionViewProvider);
    _connected = view.connected;
    _inChannel = view.selfChannelId != null;
    _connectionKey = (view.activeServerId, view.connectionEpoch);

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
    _sourceSub = ref.listenManual<VoiceMeterSource>(
      preferencesProvider.select((prefs) => prefs.voiceMeterSource),
      (_, nextSource) {
        if (_source == nextSource) {
          return;
        }
        _source = nextSource;
        _controller.clear();
      },
    );
    _connectionSub = ref.listenManual(
      sessionViewProvider.select(
        (v) => (
          connected: v.connected,
          serverId: v.activeServerId,
          epoch: v.connectionEpoch,
          channelId: v.selfChannelId,
        ),
      ),
      (_, next) {
        final nextKey = (next.serverId, next.epoch);
        final nextInChannel = next.channelId != null;
        final shouldReset =
            !next.connected ||
            nextKey != _connectionKey ||
            nextInChannel != _inChannel;
        _connected = next.connected;
        _inChannel = nextInChannel;
        _connectionKey = nextKey;
        if (shouldReset) {
          _controller.clear();
        }
      },
    );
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
      _controller.push(_sampleFor(levels));
    });
    if (prev != null) {
      unawaited(prev.cancel());
    }
  }

  void _syncListening() {
    if (_isActive) {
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
    _sourceSub?.close();
    _sourceSub = null;
    _connectionSub?.close();
    _connectionSub = null;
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
  Widget build(BuildContext context) {
    // 音频线程已经完成平滑；界面直接绘制，避免插值再次延迟峰值。
    return ExcludeSemantics(
      child: SignalRibbon(
        controller: _controller,
        color: context.scheme.primary,
      ),
    );
  }
}
