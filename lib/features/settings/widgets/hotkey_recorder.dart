import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/hotkeys.dart';
import '../../../core/platform/global_hotkey.dart';
import '../../../core/preferences.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';

/// 快捷键录制面板：按下受支持的键盘主键或鼠标侧键即保存并关闭，Esc 取消。
///
/// 校验规则全部由 [validateHotkeyKeyIdRecording] 决定，面板只负责取键与展示反馈。
class HotkeyRecorder extends ConsumerStatefulWidget {
  const HotkeyRecorder({
    required this.action,
    required this.currentBinding,
    super.key,
  });

  final HotkeyAction action;
  final HotkeyBinding? currentBinding;

  @override
  ConsumerState<HotkeyRecorder> createState() => _HotkeyRecorderState();
}

class _HotkeyRecorderState extends ConsumerState<HotkeyRecorder> {
  final _focus = FocusNode();
  final Map<int, int> _pointerButtons = <int, int>{};
  ModalRoute<Object?>? _route;
  HotkeyRecordingError? _error;
  bool _modifierHeld = false;
  bool _primaryTriggeredWhileModifierHeld = false;
  bool _dismissed = false;

  bool get _isInactive => _dismissed || !mounted || _route?.isCurrent == false;

  @override
  void initState() {
    super.initState();
    // 挂在窗口级指针路由上，确保光标停留在原设置行、标题栏或遮罩上按下鼠标侧键也能捕获。
    GestureBinding.instance.pointerRouter.addGlobalRoute(_handlePointer);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_handlePointer);
    _pointerButtons.clear();
    _focus.dispose();
    super.dispose();
  }

  void _dismiss() {
    if (_isInactive) {
      return;
    }
    _dismissed = true;
    Navigator.of(context).pop();
  }

  String _errorMessage(
    AppLocalizations l10n,
    HotkeyRecordingError error,
  ) => switch (error) {
    HotkeyRecordingError.modifierOnly => l10n.settingsHotkeyRecordModifierOnly,
    HotkeyRecordingError.unsupportedKey => l10n.settingsHotkeyRecordUnsupported,
    HotkeyRecordingError.modifiersNotAllowed =>
      l10n.settingsHotkeyRecordModifierNotAllowed,
    HotkeyRecordingError.conflict => l10n.settingsHotkeyRecordConflict,
  };

  void _commitKeyId(int keyId, int modifiers) {
    if (_isInactive) {
      return;
    }
    final result = validateHotkeyKeyIdRecording(
      action: widget.action,
      keyId: keyId,
      modifiers: modifiers,
      bindings: ref.read(preferencesProvider).hotkeys,
    );
    final binding = result.binding;
    if (binding == null) {
      setState(() => _error = result.error);
      return;
    }
    ref.read(preferencesProvider.notifier).setHotkey(widget.action, binding);
    _dismiss();
  }

  void _handleSideButtonMask(int newlyPressed) {
    final keyId = HotkeyMouseButtons.keyIdForButtonMask(newlyPressed);
    if (keyId == null) {
      return;
    }
    final modifiers = HotkeyModifiers.fromHardwareKeyboard();
    if (_modifierHeld || modifiers != HotkeyModifiers.none) {
      _primaryTriggeredWhileModifierHeld = true;
    }
    _commitKeyId(keyId, modifiers);
  }

  void _handlePointer(PointerEvent event) {
    if (_isInactive) {
      return;
    }
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointerButtons.remove(event.pointer);
      return;
    }
    if (event is! PointerDownEvent && event is! PointerMoveEvent) {
      return;
    }
    final prev = _pointerButtons[event.pointer] ?? 0;
    final current = event.buttons;
    if (event is PointerMoveEvent && prev == current) {
      return;
    }
    _pointerButtons[event.pointer] = current;
    _handleSideButtonMask(current & ~prev);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (_isInactive || event is KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (HotkeyModifiers.isModifierKey(event.logicalKey)) {
        if (_modifierHeld &&
            HotkeyModifiers.fromHardwareKeyboard() == HotkeyModifiers.none) {
          final showModifierOnly = !_primaryTriggeredWhileModifierHeld;
          _modifierHeld = false;
          _primaryTriggeredWhileModifierHeld = false;
          if (showModifierOnly) {
            setState(() => _error = HotkeyRecordingError.modifierOnly);
          }
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _dismiss();
      return KeyEventResult.handled;
    }
    if (HotkeyModifiers.isModifierKey(event.logicalKey)) {
      if (!_modifierHeld) {
        _modifierHeld = true;
        _primaryTriggeredWhileModifierHeld = false;
      }
      return KeyEventResult.handled;
    }
    final modifiers = HotkeyModifiers.fromHardwareKeyboard();
    if (_modifierHeld || modifiers != HotkeyModifiers.none) {
      _primaryTriggeredWhileModifierHeld = true;
    }
    _commitKeyId(event.logicalKey.keyId, modifiers);
    return KeyEventResult.handled;
  }

  void _clear() {
    if (_isInactive) {
      return;
    }
    ref.read(preferencesProvider.notifier).setHotkey(widget.action, null);
    _dismiss();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final current = widget.currentBinding;
    final error = _error;

    return Focus(
      key: const ValueKey('hotkey-recorder'),
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Icon(
                  Icons.keyboard_rounded,
                  size: IconSizes.toolbar,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.settingsPttHotkeyRecordHint,
                    style: context.texts.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _errorMessage(l10n, error),
                key: const ValueKey('hotkey-recorder-error'),
                style: context.texts.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
          if (current != null) ...[
            const SizedBox(height: 8),
            ModalActionBar(
              actions: [
                ModalAction(
                  key: const ValueKey('hotkey-recorder-clear'),
                  label: l10n.settingsPttHotkeyClear,
                  tone: ModalActionTone.destructive,
                  onPressed: _clear,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 打开指定动作的录制面板（仅桌面端）；录制期间暂停全部快捷键触发。
Future<void> pickHotkey(
  BuildContext context,
  WidgetRef ref,
  HotkeyAction action,
) async {
  if (!isDesktopHotkeyPlatform()) return;
  if (ref.read(hotkeyRecordingProvider)) return;
  final l10n = AppLocalizations.of(context);
  final current = ref.read(preferencesProvider).hotkeyFor(action);
  final recording = ref.read(hotkeyRecordingProvider.notifier);
  recording.setRecording(true);
  try {
    await showAppModal<void>(
      context,
      title: l10n.settingsPttHotkeyRecordTitle,
      builder: (context) =>
          HotkeyRecorder(action: action, currentBinding: current),
    );
  } finally {
    recording.setRecording(false);
  }
}
