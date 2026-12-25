import 'dart:async';

import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Card,
        Chip,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../../core/notices.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../core/stream_publisher.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

/// User selection returned from [showScreenSharePickerAndStart].
@immutable
class ScreenSharePickerSelection {
  const ScreenSharePickerSelection({
    required this.sourceId,
    required this.sourceName,
    this.sourceType = SourceType.Screen,
    required this.resolution,
    required this.frameRate,
    this.shareAudio = false,
  });

  final String sourceId;
  final String sourceName;
  final SourceType sourceType;
  final ScreenShareResolutionPreset resolution;
  final ScreenShareFrameRatePreset frameRate;
  final bool shareAudio;
}

Future<ScreenAudioCapabilities> _loadCapabilitiesSafely(
  StreamPublisherController publisher,
) async {
  try {
    return await publisher.getScreenAudioCapabilities();
  } catch (_) {
    return ScreenAudioCapabilities.unsupported;
  }
}

String _describeAudioOption(
  AppLocalizations l10n,
  ScreenAudioCapabilities capabilities,
  SourceType sourceType,
) {
  if (sourceType == SourceType.Window) {
    if (capabilities.windowAudioSupported) {
      return l10n.streamPickerAudioScopeWindow;
    }
    if (capabilities.windowUnsupportedReason == 'wayland_portal') {
      return l10n.streamPickerWindowAudioUnsupportedSession;
    }
    return l10n.streamPickerWindowAudioUnsupportedSystem;
  }
  if (!capabilities.screenAudioSupported) {
    return l10n.streamPickerScreenAudioUnsupportedSystem;
  }
  if (!capabilities.screenAudioExcludesSelf) {
    return l10n.streamPickerAudioScopeSystemWithEcho;
  }
  return l10n.streamPickerAudioScopeSystem;
}

/// Starts screen sharing for the current platform: Android routes directly
/// through video-only MediaProjection using saved capture preferences, and
/// desktop opens the screen/window source picker modal first.
Future<bool> showScreenSharePickerAndStart(
  BuildContext context,
  WidgetRef ref,
) async {
  final l10n = AppLocalizations.of(context);
  if (ref.read(androidSessionServiceProvider).isSupported) {
    final prefs = ref.read(preferencesProvider);
    return ref
        .read(sessionViewProvider.notifier)
        .startScreenShare(
          sourceId: androidScreenShareSourceId,
          sourceName: l10n.streamAndroidDefaultSourceName,
          sourceType: SourceType.Screen,
          resolution: prefs.screenShareResolution,
          frameRate: prefs.screenShareFrameRate,
          audio: false,
        );
  }
  final selection = await showAppModal<ScreenSharePickerSelection>(
    context,
    title: l10n.streamPickerTitle,
    builder: (_) => const ScreenSharePickerSheet(),
  );
  if (selection == null || !context.mounted) {
    return false;
  }
  return ref
      .read(sessionViewProvider.notifier)
      .startScreenShare(
        sourceId: selection.sourceId,
        sourceName: selection.sourceName,
        sourceType: selection.sourceType,
        resolution: selection.resolution,
        frameRate: selection.frameRate,
        audio: selection.shareAudio,
      );
}

/// Toggles local screen sharing from UI triggers.
Future<void> toggleScreenShare(BuildContext context, WidgetRef ref) async {
  if (ref.read(streamPublisherProvider).isActive) {
    await ref.read(sessionViewProvider.notifier).stopScreenShare();
  } else {
    await showScreenSharePickerAndStart(context, ref);
  }
}

/// Modal body for picking a screen or window to share along with resolution,
/// frame rate, and optional audio capture.
class ScreenSharePickerSheet extends ConsumerStatefulWidget {
  const ScreenSharePickerSheet({super.key});

  @override
  ConsumerState<ScreenSharePickerSheet> createState() =>
      _ScreenSharePickerSheetState();
}

class _ScreenSharePickerSheetState
    extends ConsumerState<ScreenSharePickerSheet> {
  SourceType _activeTab = SourceType.Screen;
  List<DesktopCapturerSource> _sources = const [];
  String? _selectedSourceId;
  bool _loading = true;
  bool _capabilitiesLoaded = false;
  ScreenAudioCapabilities _capabilities = ScreenAudioCapabilities.unsupported;
  bool _shareAudioPreference = true;
  late ScreenShareResolutionPreset _resolution;
  late ScreenShareFrameRatePreset _frameRate;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(preferencesProvider);
    _resolution = prefs.screenShareResolution;
    _frameRate = prefs.screenShareFrameRate;
    unawaited(_loadSources());
    unawaited(_loadCapabilities());
  }

  Future<void> _loadCapabilities() async {
    final capabilities = await _loadCapabilitiesSafely(
      ref.read(streamPublisherProvider.notifier),
    );
    if (!mounted) return;
    setState(() {
      _capabilities = capabilities;
      _capabilitiesLoaded = true;
    });
  }

  Future<void> _loadSources() async {
    setState(() => _loading = true);
    try {
      final fetched = await ref
          .read(streamPublisherProvider.notifier)
          .getDesktopSources(
            types: const [SourceType.Screen, SourceType.Window],
            thumbnailSize: ThumbnailSize(320, 180),
          );
      if (!mounted) return;
      setState(() {
        _sources = fetched;
        _loading = false;
        final hasScreen = fetched.any((s) => s.type == SourceType.Screen);
        final hasWindow = fetched.any((s) => s.type == SourceType.Window);
        if (_activeTab == SourceType.Screen && !hasScreen && hasWindow) {
          _activeTab = SourceType.Window;
        } else if (_activeTab == SourceType.Window && !hasWindow && hasScreen) {
          _activeTab = SourceType.Screen;
        }
        _syncSelectedSource();
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sources = const [];
        _selectedSourceId = null;
        _loading = false;
      });
      ref
          .read(noticeCenterProvider.notifier)
          .show(AppLocalizations.of(context).streamPickerLoadFailed);
    }
  }

  void _syncSelectedSource() {
    final filtered = _filteredSources;
    if (filtered.isEmpty) {
      _selectedSourceId = null;
      return;
    }
    if (_selectedSourceId == null ||
        !filtered.any((s) => s.id == _selectedSourceId)) {
      _selectedSourceId = filtered.first.id;
    }
  }

  List<DesktopCapturerSource> get _filteredSources =>
      _sources.where((s) => s.type == _activeTab).toList(growable: false);

  DesktopCapturerSource? get _selectedSource {
    final id = _selectedSourceId;
    if (id == null) return null;
    for (final source in _sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  void _switchTab(SourceType tab) {
    if (_activeTab == tab) return;
    setState(() {
      _activeTab = tab;
      _syncSelectedSource();
    });
  }

  void _submit() {
    final source = _selectedSource;
    if (source == null) return;
    final shareAudio =
        _capabilities.supportsSourceType(source.type) && _shareAudioPreference;
    Navigator.of(context).pop(
      ScreenSharePickerSelection(
        sourceId: source.id,
        sourceName: source.name,
        sourceType: source.type,
        resolution: _resolution,
        frameRate: _frameRate,
        shareAudio: shareAudio,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final filtered = _filteredSources;
    final selected = _selectedSource;
    final activeSourceType = selected?.type ?? _activeTab;
    final audioSupported = _capabilities.supportsSourceType(activeSourceType);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: SegmentedControl<SourceType>(
                segments: [
                  (SourceType.Screen, l10n.streamPickerScreens),
                  (SourceType.Window, l10n.streamPickerWindows),
                ],
                value: _activeTab,
                onChanged: _switchTab,
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              key: const ValueKey('screen-share-refresh-sources'),
              onPressed: _loading ? null : _loadSources,
              icon: Icon(
                Icons.refresh_rounded,
                size: IconSizes.toolbar,
                semanticLabel: l10n.streamPickerRefresh,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 196, maxHeight: 280),
          child: _loading
              ? const Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: ActivityIndicator(size: 24),
                  ),
                )
              : filtered.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.desktop_access_disabled_rounded,
                          size: 32,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l10n.streamPickerEmpty,
                          textAlign: TextAlign.center,
                          style: context.texts.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : GridView.builder(
                  shrinkWrap: true,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 1.32,
                  ),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final source = filtered[index];
                    final isSelected = source.id == _selectedSourceId;
                    return _SourceCard(
                      key: ValueKey('screen-source-${source.id}'),
                      source: source,
                      selected: isSelected,
                      onTap: () =>
                          setState(() => _selectedSourceId = source.id),
                    );
                  },
                ),
        ),
        const SizedBox(height: 14),
        _CaptureQualityCard(
          resolution: _resolution,
          frameRate: _frameRate,
          onResolutionChanged: (preset) => setState(() => _resolution = preset),
          onFrameRateChanged: (preset) => setState(() => _frameRate = preset),
        ),
        if (_capabilities.isAnyAudioSupported) ...[
          const SizedBox(height: 10),
          _AudioShareOptionCard(
            enabled: audioSupported,
            value: audioSupported && _shareAudioPreference,
            description: _describeAudioOption(
              l10n,
              _capabilities,
              activeSourceType,
            ),
            onChanged: audioSupported
                ? (value) => setState(() => _shareAudioPreference = value)
                : null,
          ),
        ],
        const SizedBox(height: 16),
        _PickerActionButtons(
          onSubmit: selected == null || _loading || !_capabilitiesLoaded
              ? null
              : _submit,
        ),
        const SizedBox(height: 6),
      ],
    );
  }
}

class _CaptureQualityCard extends StatelessWidget {
  const _CaptureQualityCard({
    required this.resolution,
    required this.frameRate,
    required this.onResolutionChanged,
    required this.onFrameRateChanged,
  });

  final ScreenShareResolutionPreset resolution;
  final ScreenShareFrameRatePreset frameRate;
  final ValueChanged<ScreenShareResolutionPreset> onResolutionChanged;
  final ValueChanged<ScreenShareFrameRatePreset> onFrameRateChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;

    Widget buildPresetGroup({
      required String label,
      required List<Widget> chips,
    }) {
      return Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 2),
            child: Text(
              label,
              style: context.texts.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          ...chips,
        ],
      );
    }

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: surfaceColorFor(context.raisedSurfaceLevel, scheme),
        shape: AppShape.lg,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Wrap(
          spacing: 16,
          runSpacing: 10,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            buildPresetGroup(
              label: l10n.streamPickerResolution,
              chips: [
                for (final preset in ScreenShareResolutionPreset.values)
                  Chip(
                    key: ValueKey('screen-share-res-${preset.id}'),
                    label: preset.id,
                    selected: resolution == preset,
                    onPressed: () => onResolutionChanged(preset),
                  ),
              ],
            ),
            buildPresetGroup(
              label: l10n.streamPickerFrameRate,
              chips: [
                for (final preset in ScreenShareFrameRatePreset.values)
                  Chip(
                    key: ValueKey('screen-share-fps-${preset.fps}'),
                    label: '${preset.fps} FPS',
                    selected: frameRate == preset,
                    onPressed: () => onFrameRateChanged(preset),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AudioShareOptionCard extends StatelessWidget {
  const _AudioShareOptionCard({
    required this.enabled,
    required this.value,
    required this.description,
    required this.onChanged,
  });

  final bool enabled;
  final bool value;
  final String description;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;

    return DecoratedBox(
      key: const ValueKey('screen-share-audio-section'),
      decoration: ShapeDecoration(
        color: surfaceColorFor(context.raisedSurfaceLevel, scheme),
        shape: AppShape.lg,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.streamPickerShareAudio,
                    style: context.texts.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      color: enabled
                          ? scheme.onSurface
                          : scheme.onSurface.withValues(alpha: 0.38),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    description,
                    key: const ValueKey('screen-share-audio-description'),
                    style: context.texts.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Switch(
              key: const ValueKey('screen-share-audio-toggle'),
              value: value,
              onChanged: onChanged,
              semanticLabel: l10n.streamPickerShareAudio,
            ),
          ],
        ),
      ),
    );
  }
}

class _PickerActionButtons extends StatelessWidget {
  const _PickerActionButtons({required this.onSubmit});

  final VoidCallback? onSubmit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ModalActionBar(
      actions: [
        ModalAction(
          label: l10n.commonCancel,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        ModalAction(
          key: const ValueKey('screen-share-confirm-start'),
          label: l10n.streamPickerStart,
          tone: ModalActionTone.primary,
          onPressed: onSubmit,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              const Icon(Icons.screen_share_rounded, size: IconSizes.state),
              Text(l10n.streamPickerStart, maxLines: 1, softWrap: false),
            ],
          ),
        ),
      ],
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    required this.source,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final DesktopCapturerSource source;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final thumbnail = source.thumbnail;
    final hasThumbnail = thumbnail != null && thumbnail.isNotEmpty;

    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      selected: selected,
      enabled: true,
      label: source.name,
      onTap: onTap,
      child: ExcludeSemantics(
        child: Card(
          isSelected: selected,
          onPressed: onTap,
          padding: const EdgeInsets.all(8),
          shape: AppShape.md,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRSuperellipse(
                  borderRadius: AppRadius.sm,
                  child: ColoredBox(
                    color: scheme.surfaceContainerHighest,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (hasThumbnail)
                          Image.memory(
                            thumbnail,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => _SourceFallbackIcon(
                              type: source.type,
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        else
                          _SourceFallbackIcon(
                            type: source.type,
                            color: scheme.onSurfaceVariant,
                          ),
                        if (selected)
                          const Positioned(
                            top: 6,
                            right: 6,
                            child: SelectionBadge(),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                source.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.texts.labelMedium?.copyWith(
                  color: selected ? scheme.primary : scheme.onSurface,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceFallbackIcon extends StatelessWidget {
  const _SourceFallbackIcon({required this.type, required this.color});

  final SourceType type;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Icon(
        type == SourceType.Screen
            ? Icons.desktop_windows_rounded
            : Icons.web_asset_rounded,
        size: 28,
        color: color,
      ),
    );
  }
}
