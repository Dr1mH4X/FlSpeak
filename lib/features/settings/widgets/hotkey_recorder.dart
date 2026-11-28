import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide TextButton;

import '../../../core/hotkeys.dart';
import '../../../core/platform/global_hotkey.dart';
import '../../../core/preferences.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

/// 快捷键录制面板：按下受支持的主键即保存并关闭，Esc 取消。
///
/// 校验规则全部由 [validateHotkeyRecording] 决定，面板只负责取键与展示反馈。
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
  HotkeyRecordingError? _error;
  bool _modifierHeld = false;
  bool _primaryTriggeredWhileModifierHeld = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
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

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is KeyRepeatEvent) {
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
      Navigator.of(context).pop();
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
    final result = validateHotkeyRecording(
      action: widget.action,
      key: event.logicalKey,
      modifiers: modifiers,
      bindings: ref.read(preferencesProvider).hotkeys,
    );
    final binding = result.binding;
    if (binding == null) {
      setState(() => _error = result.error);
      return KeyEventResult.handled;
    }
    ref.read(preferencesProvider.notifier).setHotkey(widget.action, binding);
    Navigator.of(context).pop();
    return KeyEventResult.handled;
  }

  void _clear() {
    ref.read(preferencesProvider.notifier).setHotkey(widget.action, null);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final current = widget.currentBinding;
    final error = _error;

    return Focus(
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
                style: context.texts.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
          if (current != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _clear,
                child: Text(l10n.settingsPttHotkeyClear),
              ),
            ),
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
