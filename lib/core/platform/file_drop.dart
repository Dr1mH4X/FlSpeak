import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../logging/logger.dart';

enum DesktopFileDropKind { enter, update, leave, drop }

@immutable
class DesktopFileDropEvent {
  const DesktopFileDropEvent({
    required this.kind,
    this.position = Offset.zero,
    this.paths = const <String>[],
  });

  final DesktopFileDropKind kind;
  final Offset position;
  final List<String> paths;
}

typedef DroppedFilesValidation = ({
  List<String> files,
  int rejectedDirectories,
  int rejectedInvalid,
});

/// 过滤拖入的本地路径：只保留可读常规文件，拒绝目录与失效软链接。
DroppedFilesValidation validateDroppedFilePaths(Iterable<String> rawPaths) {
  final files = <String>[];
  var rejectedDirectories = 0;
  var rejectedInvalid = 0;
  final seen = <String>{};

  for (final raw in rawPaths) {
    final path = raw.trim();
    if (path.isEmpty || !seen.add(path)) continue;
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: true);
      if (type == FileSystemEntityType.file) {
        files.add(path);
      } else if (type == FileSystemEntityType.directory) {
        rejectedDirectories++;
      } else {
        rejectedInvalid++;
      }
    } on FileSystemException catch (e) {
      rejectedInvalid++;
      logWarn(
        'dropped file could not be inspected',
        target: 'app',
        fields: <String, dynamic>{
          'operation': 'validateDroppedFilePaths',
          'error_type': e.runtimeType.toString(),
          'os_error_code': e.osError?.errorCode,
        },
      );
    }
  }
  return (
    files: files,
    rejectedDirectories: rejectedDirectories,
    rejectedInvalid: rejectedInvalid,
  );
}

bool get isDesktopFileDropSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux);

/// 原生桌面拖拽通道（`flspeak/file_drop`）桥接层。
class DesktopFileDropChannel {
  DesktopFileDropChannel({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'flspeak/file_drop',
  );

  final MethodChannel _channel;
  final StreamController<DesktopFileDropEvent> _controller =
      StreamController<DesktopFileDropEvent>.broadcast();
  bool _bound = false;

  Stream<DesktopFileDropEvent> get events {
    _ensureBound();
    return _controller.stream;
  }

  void _ensureBound() {
    if (_bound || !isDesktopFileDropSupported) return;
    _bound = true;
    _channel.setMethodCallHandler(_handleCall);
  }

  Future<dynamic> _handleCall(MethodCall call) async {
    if (call.method != 'onDropEvent') return null;
    final raw = call.arguments;
    if (raw is! Map) return null;
    final kind = switch (raw['type']) {
      'enter' => DesktopFileDropKind.enter,
      'update' => DesktopFileDropKind.update,
      'leave' => DesktopFileDropKind.leave,
      'drop' => DesktopFileDropKind.drop,
      _ => null,
    };
    if (kind == null) return null;
    final x = (raw['x'] as num?)?.toDouble() ?? 0.0;
    final y = (raw['y'] as num?)?.toDouble() ?? 0.0;
    final rawPaths = raw['paths'];
    final paths = rawPaths is List
        ? rawPaths.whereType<String>().where((p) => p.isNotEmpty).toList()
        : const <String>[];
    if (!_controller.isClosed) {
      _controller.add(
        DesktopFileDropEvent(kind: kind, position: Offset(x, y), paths: paths),
      );
    }
    return null;
  }

  Future<void> releasePaths(List<String> paths) async {
    if (!isDesktopFileDropSupported || paths.isEmpty) return;
    try {
      await _channel.invokeMethod<bool>('releasePaths', paths);
    } on MissingPluginException {
      // Ignore in test or non-desktop environments.
    } on PlatformException catch (e) {
      // Best-effort security-scoped resource cleanup.
      logWarn(
        'releasing dropped file access failed',
        target: 'app',
        fields: <String, dynamic>{
          'operation': 'releasePaths',
          'code': e.code,
          'message': e.message,
          'path_count': paths.length,
        },
        error: e,
      );
    }
  }

  @visibleForTesting
  void dispose() {
    if (_bound) {
      _channel.setMethodCallHandler(null);
      _bound = false;
    }
    unawaited(_controller.close());
  }
}

final desktopFileDropChannelProvider = Provider<DesktopFileDropChannel>((ref) {
  final channel = DesktopFileDropChannel();
  ref.onDispose(channel.dispose);
  return channel;
});

final desktopFileDropEventsProvider = Provider<Stream<DesktopFileDropEvent>>(
  (ref) => ref.watch(desktopFileDropChannelProvider).events,
);

/// 通用桌面本地文件拖拽命中区域：按逻辑像素边界判定悬停，支持复用到频道文件与聊天输入。
class FileDropTarget extends ConsumerStatefulWidget {
  const FileDropTarget({
    required this.child,
    required this.onFilesDropped,
    this.onDraggingChanged,
    this.enabled = true,
    super.key,
  });

  final Widget child;
  final ValueChanged<List<String>> onFilesDropped;
  final ValueChanged<bool>? onDraggingChanged;
  final bool enabled;

  @override
  ConsumerState<FileDropTarget> createState() => _FileDropTargetState();
}

class _FileDropTargetState extends ConsumerState<FileDropTarget> {
  StreamSubscription<DesktopFileDropEvent>? _subscription;
  bool _draggingOver = false;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant FileDropTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _draggingOver) {
      _setDragging(false);
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  void _subscribe() {
    final stream = ref.read(desktopFileDropEventsProvider);
    _subscription = stream.listen(_handleEvent);
  }

  void _setDragging(bool value) {
    if (_draggingOver == value) return;
    _draggingOver = value;
    widget.onDraggingChanged?.call(value);
  }

  bool _containsGlobalPosition(Offset position) {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return false;
    final topLeft = renderObject.localToGlobal(Offset.zero);
    final bounds = topLeft & renderObject.size;
    return bounds.contains(position);
  }

  void _handleEvent(DesktopFileDropEvent event) {
    if (!mounted || !widget.enabled) {
      _setDragging(false);
      return;
    }
    switch (event.kind) {
      case DesktopFileDropKind.enter:
      case DesktopFileDropKind.update:
        _setDragging(_containsGlobalPosition(event.position));
      case DesktopFileDropKind.leave:
        _setDragging(false);
      case DesktopFileDropKind.drop:
        final inside = _containsGlobalPosition(event.position);
        _setDragging(false);
        if (inside && event.paths.isNotEmpty) {
          widget.onFilesDropped(event.paths);
        }
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
