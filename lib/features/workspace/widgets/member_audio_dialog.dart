import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        Slider,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

Future<void> showMemberLocalAudio(BuildContext context, ClientView client) =>
    showAppModal<void>(
      context,
      title: AppLocalizations.of(context).memberLocalAudio,
      builder: (_) => _MemberLocalAudioForm(uid: client.uid),
    );

class _MemberLocalAudioForm extends ConsumerStatefulWidget {
  const _MemberLocalAudioForm({required this.uid});

  final String uid;

  @override
  ConsumerState<_MemberLocalAudioForm> createState() =>
      _MemberLocalAudioFormState();
}

class _MemberLocalAudioFormState extends ConsumerState<_MemberLocalAudioForm> {
  static const int _minOffset = -100;
  static const int _maxOffset = 100;
  static const int _divisions = _maxOffset - _minOffset;

  int? _draggingOffset;
  bool? _draggingMuted;
  SessionController? _controller;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(sessionViewProvider.notifier);
  }

  @override
  void dispose() {
    if (_draggingOffset case final pendingOffset?) {
      final controller = _controller;
      if (controller != null) {
        unawaited(
          controller.setMemberAudio(
            widget.uid,
            volumeOffsetPercent: pendingOffset,
            muted: _draggingMuted ?? false,
            persist: true,
          ),
        );
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final memberAudio = ref.watch(
      sessionViewProvider.select((view) => view.memberAudioFor(widget.uid)),
    );
    final committedOffset = memberAudio?.volumeOffsetPercent ?? 0;
    final committedMuted = memberAudio?.muted ?? false;
    final effectiveOffset = (_draggingOffset ?? committedOffset).clamp(
      _minOffset,
      _maxOffset,
    );
    final effectiveMuted = _draggingMuted ?? committedMuted;
    final formatted = formatSignedPercent(effectiveOffset);
    final labelStyle = AppTextStyle.subheadline
        .of(context)
        .copyWith(color: scheme.onSurface);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.memberLocalMute,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: labelStyle,
              ),
            ),
            Switch(
              key: const ValueKey('member-audio-mute'),
              semanticLabel: l10n.memberLocalMute,
              value: effectiveMuted,
              onChanged: (value) {
                final currentOffset = effectiveOffset;
                setState(() {
                  _draggingOffset = null;
                  _draggingMuted = null;
                });
                unawaited(
                  ref
                      .read(sessionViewProvider.notifier)
                      .setMemberAudio(
                        widget.uid,
                        volumeOffsetPercent: currentOffset,
                        muted: value,
                        persist: true,
                      ),
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.memberLocalVolume,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: labelStyle,
              ),
            ),
            if (effectiveOffset != 0) ...[
              TonalButtonTheme(
                size: TonalButtonSize.section,
                child: ElasticPress(
                  child: IconButton(
                    key: const ValueKey('member-audio-reset'),
                    onPressed: () {
                      setState(() {
                        _draggingOffset = null;
                        _draggingMuted = null;
                      });
                      unawaited(
                        ref
                            .read(sessionViewProvider.notifier)
                            .setMemberAudio(
                              widget.uid,
                              volumeOffsetPercent: 0,
                              muted: committedMuted,
                              persist: true,
                            ),
                      );
                    },
                    icon: Semantics(
                      label: l10n.memberLocalVolumeReset,
                      child: const GlyphIcon(AppGlyphs.reset),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
            Text(
              formatted,
              key: const ValueKey('member-audio-value'),
              style: AppTextStyle.subheadline
                  .of(context, emphasized: effectiveOffset != 0)
                  .copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
            ),
          ],
        ),
        MergeSemantics(
          child: Semantics(
            label: l10n.memberLocalVolume,
            child: Slider(
              key: const ValueKey('member-audio-slider'),
              min: _minOffset.toDouble(),
              max: _maxOffset.toDouble(),
              divisions: _divisions,
              value: effectiveOffset.toDouble(),
              label: formatted,
              onChanged: (value) {
                final nextOffset = value.round().clamp(_minOffset, _maxOffset);
                final nextMuted = effectiveMuted && nextOffset <= _minOffset;
                setState(() {
                  _draggingOffset = nextOffset;
                  _draggingMuted = nextMuted;
                });
                unawaited(
                  ref
                      .read(sessionViewProvider.notifier)
                      .setMemberAudio(
                        widget.uid,
                        volumeOffsetPercent: nextOffset,
                        muted: nextMuted,
                        persist: false,
                      ),
                );
              },
              onChangeEnd: (value) {
                final nextOffset = value.round().clamp(_minOffset, _maxOffset);
                final nextMuted = effectiveMuted && nextOffset <= _minOffset;
                setState(() {
                  _draggingOffset = null;
                  _draggingMuted = null;
                });
                unawaited(
                  ref
                      .read(sessionViewProvider.notifier)
                      .setMemberAudio(
                        widget.uid,
                        volumeOffsetPercent: nextOffset,
                        muted: nextMuted,
                        persist: true,
                      ),
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
