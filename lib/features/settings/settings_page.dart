import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart'
    hide IconButton, Scaffold, Slider, Switch, TextButton;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/notices.dart';
import '../../core/hotkey_runtime.dart';
import '../../core/hotkeys.dart';
import '../../core/platform/desktop_tray.dart';
import '../../core/platform/global_hotkey.dart';
import '../../core/preferences.dart';
import '../../core/providers.dart';
import '../../core/update_check.dart';
import '../../l10n/app_localizations.dart';
import '../../router.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_navigation_sidebar.dart';
import '../../widgets/common.dart';
import '../../widgets/compact_navigation_shell.dart';
import '../../widgets/prism.dart';
import '../../widgets/scaffold/scaffold.dart';
import '../../widgets/update_dot.dart';
import 'settings_state.dart';
import 'widgets/about_card.dart';
import 'widgets/image_host_dialog.dart';
import 'widgets/hotkey_recorder.dart';
import 'widgets/mic_test_meter.dart';
import 'widgets/settings_dialogs.dart';
import 'widgets/settings_section.dart';
import 'widgets/theme_settings_view.dart';

enum SettingsCategory { appearance, general, about }

enum GeneralSubcategory { voice, hotkeys, screenShare }

/// 设置项页面：宽屏为左侧全局导航侧边栏 + 右侧总览；窄屏为总览。
/// 二三级详情通过 `showExtend(forceFull: true)` 整页推入，窄屏为 CardPageRoute，
/// 宽屏为 FadePageRoute。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({
    super.key,
    this.initialCategory,
    this.initialGeneralSubcategory,
    this.asDetail = false,
  });

  /// 整页推入的二级/三级页初始层级；总览页两者都为 null。
  final SettingsCategory? initialCategory;
  final GeneralSubcategory? initialGeneralSubcategory;

  /// 独立推入的详情页：返回键退栈而不是回到总览。
  final bool asDetail;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  SettingsCategory? _activeCategory;
  GeneralSubcategory? _activeGeneralSubcategory;

  /// 页面销毁时 `ref` 已不可用，提前持有会话控制器用于收尾测试麦克风。
  late final SessionController _session;

  @override
  void initState() {
    super.initState();
    _activeCategory = widget.initialCategory;
    _activeGeneralSubcategory = widget.initialGeneralSubcategory;
    _session = ref.read(sessionViewProvider.notifier);
    if (isDesktopHotkeyPlatform()) {
      ref.read(hotkeyStatusesProvider.notifier).requestRetry();
    }
  }

  @override
  void dispose() {
    // 离开「语音」设置页即结束测试麦克风。
    if (_activeGeneralSubcategory == GeneralSubcategory.voice) {
      unawaited(_session.stopMicTestIfActive());
    }
    super.dispose();
  }

  void _openDetail(SettingsPage page) {
    unawaited(
      showExtend<void>(
        context,
        props: const ExtendProps(forceFull: true),
        builder: (_) => page,
      ),
    );
  }

  void _enterCategory(SettingsCategory category) {
    _openDetail(SettingsPage(initialCategory: category, asDetail: true));
  }

  void _enterGeneralSubcategory(GeneralSubcategory subcategory) {
    _openDetail(
      SettingsPage(
        initialCategory: SettingsCategory.general,
        initialGeneralSubcategory: subcategory,
        asDetail: true,
      ),
    );
  }

  void _back() {
    if (widget.asDetail) {
      unawaited(Navigator.of(context).maybePop());
      return;
    }
    final router = GoRouter.maybeOf(context);
    if (router != null && router.canPop()) {
      router.pop();
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else if (CompactRootTabScope.maybeOf(context)?.onExitToHome
        case final exitToHome?) {
      exitToHome();
    } else if (router != null) {
      final view = ref.read(sessionViewProvider);
      router.go(view.connected ? AppRoutes.workspace : AppRoutes.connect);
    }
  }

  Future<void> _pickAudioDevice({required bool output}) async {
    final l10n = AppLocalizations.of(context);
    final choice = await showAppModal<AudioDeviceChoice>(
      context,
      title: output ? l10n.settingsOutputDevice : l10n.settingsInputDevice,
      builder: (context) => _AudioDevicePicker(output: output),
    );
    if (!mounted || choice == null) {
      return;
    }
    final controller = ref.read(audioDevicesProvider.notifier);
    await _applyAudioChange(
      () => output
          ? controller.selectOutput(choice.device)
          : controller.selectInput(choice.device),
    );
  }

  Future<void> _applyAudioChange(Future<void> Function() change) async {
    try {
      await change();
    } on CoreError catch (error) {
      if (!mounted) {
        return;
      }
      ref
          .read(noticeCenterProvider.notifier)
          .show(describeCoreError(error, AppLocalizations.of(context)));
    }
  }

  Future<void> _authorizeHotkey() async {
    switch (defaultTargetPlatform) {
      case TargetPlatform.macOS:
        const hotkey = GlobalHotkey();
        final granted = await hotkey.requestPermission();
        if (granted) {
          if (mounted) {
            ref
                .read(hotkeyStatusesProvider.notifier)
                .requestRetry(manual: true);
          }
          return;
        }
        await hotkey.openPermissionSettings();
      case TargetPlatform.linux:
        ref.read(hotkeyStatusesProvider.notifier).requestRetry(manual: true);
      case TargetPlatform.windows:
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return;
    }
  }

  String _hotkeyActionTitle(AppLocalizations l10n, HotkeyAction action) =>
      switch (action) {
        HotkeyAction.toggleMic => l10n.settingsHotkeyToggleMic,
        HotkeyAction.toggleSpeaker => l10n.settingsHotkeyToggleSpeaker,
        HotkeyAction.pushToTalk => l10n.settingsHotkeyPushToTalk,
        HotkeyAction.toggleAway => l10n.settingsHotkeyToggleAway,
        HotkeyAction.toggleVoiceMode => l10n.settingsHotkeyToggleVoiceMode,
      };

  IconData _hotkeyActionIcon(HotkeyAction action) => switch (action) {
    HotkeyAction.toggleMic => Icons.mic_rounded,
    HotkeyAction.toggleSpeaker => Icons.volume_up_rounded,
    HotkeyAction.pushToTalk => Icons.record_voice_over_rounded,
    HotkeyAction.toggleAway => Icons.nights_stay_outlined,
    HotkeyAction.toggleVoiceMode => Icons.campaign_outlined,
  };

  String _hotkeySubtitle(
    AppLocalizations l10n,
    HotkeyBinding? binding,
    HotkeyActionStatus? status,
  ) {
    if (binding == null) return l10n.settingsPttHotkeyNone;
    final label = binding.formatLabel();
    return switch (status?.state) {
      HotkeyRegistrationState.permissionDenied =>
        switch (defaultTargetPlatform) {
          TargetPlatform.macOS =>
            '$label · ${l10n.settingsPttHotkeyPermissionRequired}',
          TargetPlatform.linux =>
            '$label · ${l10n.settingsPttHotkeyPortalPermissionRequired}',
          TargetPlatform.windows =>
            '$label · ${l10n.settingsPttHotkeyInAppOnly}',
          TargetPlatform.android ||
          TargetPlatform.iOS ||
          TargetPlatform.fuchsia => label,
        },
      HotkeyRegistrationState.unsupportedPlatform ||
      HotkeyRegistrationState.unsupportedKey ||
      HotkeyRegistrationState.conflict ||
      HotkeyRegistrationState.failed =>
        '$label · ${l10n.settingsPttHotkeyInAppOnly}',
      HotkeyRegistrationState.inactive ||
      HotkeyRegistrationState.registered ||
      null => label,
    };
  }

  Widget _hotkeyTile(
    AppLocalizations l10n, {
    required HotkeyAction action,
    required HotkeyBinding? binding,
    required HotkeyActionStatus? status,
    String? title,
  }) {
    return SettingsTile(
      icon: _hotkeyActionIcon(action),
      title: title ?? _hotkeyActionTitle(l10n, action),
      subtitle: _hotkeySubtitle(l10n, binding, status),
      trailing: binding != null && status?.needsPermission == true
          ? TonalButton(
              size: TonalButtonSize.compact,
              label: l10n.settingsPttHotkeyGrantPermission,
              onPressed: () => unawaited(_authorizeHotkey()),
            )
          : null,
      onTap: () => unawaited(pickHotkey(context, ref, action)),
    );
  }

  Widget _buildOverviewContent(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      generateSection(
        items: [
          Consumer(
            builder: (context, ref, _) {
              final locale = ref.watch(
                preferencesProvider.select((p) => p.locale),
              );
              return SettingsOptionsTile<String?>(
                icon: Icons.translate_rounded,
                title: l10n.settingsLanguage,
                options: const [null, 'zh', 'en'],
                value: locale,
                textBuilder: (value) => _localeLabel(l10n, value),
                onChanged: (value) {
                  if (!mounted) return;
                  ref.read(preferencesProvider.notifier).setLocale(value);
                },
              );
            },
          ),
          SettingsTile(
            icon: Icons.palette_outlined,
            title: l10n.settingsTheme,
            onTap: () => _enterCategory(SettingsCategory.appearance),
          ),
          SettingsTile(
            icon: Icons.tune_rounded,
            title: l10n.settingsGeneral,
            onTap: () => _enterCategory(SettingsCategory.general),
          ),
          Consumer(
            builder: (context, ref, _) {
              final latestVersion = ref.watch(
                updateProvider.select(
                  (update) => update.available ? update.latestVersion : null,
                ),
              );
              return SettingsTile(
                icon: Icons.info_outline_rounded,
                title: l10n.settingsAbout,
                badge: latestVersion == null
                    ? null
                    : UpdateDot(
                        semanticLabel: l10n.updateAvailableBadge(latestVersion),
                      ),
                onTap: () => _enterCategory(SettingsCategory.about),
              );
            },
          ),
        ],
      ),
    ],
  );

  Widget _buildGeneralMenuContent(
    AppLocalizations l10n, {
    required bool showHotkeys,
    required bool showDesktopTray,
  }) => Consumer(
    builder: (context, ref, _) {
      final (:closeToTray, :autoCheckUpdate, :logLevel) = ref.watch(
        preferencesProvider.select(
          (p) => (
            closeToTray: p.closeToTray,
            autoCheckUpdate: p.autoCheckUpdate,
            logLevel: p.logLevel,
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          generateSection(
            items: [
              SettingsTile(
                icon: Icons.headphones_outlined,
                title: l10n.settingsVoice,
                onTap: () => _enterGeneralSubcategory(GeneralSubcategory.voice),
              ),
              if (showHotkeys)
                SettingsTile(
                  icon: Icons.keyboard_alt_outlined,
                  title: l10n.settingsHotkeys,
                  onTap: () =>
                      _enterGeneralSubcategory(GeneralSubcategory.hotkeys),
                ),
              SettingsTile(
                icon: Icons.screen_share_outlined,
                title: l10n.settingsScreenShare,
                onTap: () =>
                    _enterGeneralSubcategory(GeneralSubcategory.screenShare),
              ),
              SettingsTile(
                icon: Icons.cloud_upload_outlined,
                title: l10n.imageHostTitle,
                onTap: () => showImageHostSettings(context),
              ),
              if (showDesktopTray)
                SettingsTile(
                  icon: Icons.close_fullscreen_rounded,
                  title: l10n.settingsCloseToTray,
                  trailing: Switch(
                    value: closeToTray,
                    onChanged: ref
                        .read(preferencesProvider.notifier)
                        .setCloseToTray,
                  ),
                  onTap: () => ref
                      .read(preferencesProvider.notifier)
                      .setCloseToTray(!closeToTray),
                ),
              SettingsTile(
                icon: Icons.update_rounded,
                title: l10n.settingsAutoCheckUpdate,
                trailing: Switch(
                  value: autoCheckUpdate,
                  onChanged: ref
                      .read(preferencesProvider.notifier)
                      .setAutoCheckUpdate,
                ),
                onTap: () => ref
                    .read(preferencesProvider.notifier)
                    .setAutoCheckUpdate(!autoCheckUpdate),
              ),
              SettingsOptionsTile<AppLogLevel>(
                icon: Icons.bug_report_outlined,
                title: l10n.settingsLogLevel,
                options: AppLogLevel.values,
                value: logLevel,
                textBuilder: (level) => level.id,
                onChanged: (level) {
                  if (!mounted) return;
                  ref.read(preferencesProvider.notifier).setLogLevel(level);
                },
              ),
            ],
          ),
        ],
      );
    },
  );

  Widget _buildVoiceSubpageContent(
    AppLocalizations l10n, {
    required bool showHotkeys,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Consumer(
        builder: (context, ref, _) {
          final (:pttMode, :testingMic) = ref.watch(
            sessionViewProvider.select(
              (v) => (pttMode: v.pttMode, testingMic: v.testingMic),
            ),
          );
          final noiseSuppression = ref.watch(
            preferencesProvider.select((p) => p.noiseSuppression),
          );
          final activeAction = pttMode
              ? HotkeyAction.pushToTalk
              : HotkeyAction.toggleMic;
          return generateSection(
            title: l10n.settingsVoiceMicrophone,
            items: [
              SettingsTile(
                icon: Icons.record_voice_over_rounded,
                title: l10n.settingsPttMode,
                trailing: Switch(
                  value: pttMode,
                  onChanged: (enabled) => unawaited(
                    ref.read(sessionViewProvider.notifier).setPttMode(enabled),
                  ),
                ),
                onTap: () => unawaited(
                  ref.read(sessionViewProvider.notifier).setPttMode(!pttMode),
                ),
              ),
              if (showHotkeys)
                Consumer(
                  builder: (context, ref, _) {
                    final binding = ref.watch(
                      preferencesProvider.select(
                        (p) => p.hotkeyFor(activeAction),
                      ),
                    );
                    final status = ref.watch(
                      hotkeyStatusesProvider.select(
                        (statuses) => statuses[activeAction],
                      ),
                    );
                    return _hotkeyTile(
                      l10n,
                      action: activeAction,
                      binding: binding,
                      status: status,
                      title: activeAction == HotkeyAction.pushToTalk
                          ? l10n.settingsPttHotkey
                          : l10n.settingsMicHotkey,
                    );
                  },
                ),
              SettingsTile(
                icon: Icons.settings_voice_rounded,
                title: l10n.settingsNoiseSuppression,
                trailing: Switch(
                  value: noiseSuppression,
                  onChanged: ref
                      .read(preferencesProvider.notifier)
                      .setNoiseSuppression,
                ),
                onTap: () => ref
                    .read(preferencesProvider.notifier)
                    .setNoiseSuppression(!noiseSuppression),
              ),
              const _MicGainTile(),
              SettingsTile(
                icon: Icons.hearing_rounded,
                title: l10n.settingsMicTest,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (testingMic) ...[
                      const SizedBox(
                        width: 88,
                        height: 28,
                        child: MicTestMeter(),
                      ),
                      const SizedBox(width: 8),
                    ],
                    TonalButton(
                      size: TonalButtonSize.compact,
                      label: testingMic
                          ? l10n.settingsMicTestStop
                          : l10n.settingsMicTestStart,
                      onPressed: () => unawaited(
                        ref
                            .read(sessionViewProvider.notifier)
                            .setMicTest(!testingMic),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
      Consumer(
        builder: (context, ref, _) {
          final devicesView = ref.watch(audioDevicesProvider).asData?.value;
          return generateSection(
            title: l10n.settingsVoiceDevices,
            items: [
              SettingsTile(
                icon: Icons.mic_rounded,
                title: l10n.settingsInputDevice,
                subtitle:
                    devicesView?.currentInputName ?? l10n.settingsDeviceDefault,
                onTap: () => unawaited(_pickAudioDevice(output: false)),
              ),
              SettingsTile(
                icon: Icons.volume_up_rounded,
                title: l10n.settingsOutputDevice,
                subtitle:
                    devicesView?.currentOutputName ??
                    l10n.settingsDeviceDefault,
                onTap: () => unawaited(_pickAudioDevice(output: true)),
              ),
            ],
          );
        },
      ),
      Consumer(
        builder: (context, ref, _) {
          final voiceMeterSource = ref.watch(
            preferencesProvider.select((p) => p.voiceMeterSource),
          );
          return generateSection(
            items: [
              SettingsOptionsTile<VoiceMeterSource>(
                icon: Icons.graphic_eq_rounded,
                title: l10n.settingsVoiceMeter,
                options: VoiceMeterSource.values,
                value: voiceMeterSource,
                textBuilder: (source) => _voiceMeterLabel(l10n, source),
                onChanged: (source) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setVoiceMeterSource(source);
                },
              ),
            ],
          );
        },
      ),
    ],
  );

  Widget _buildHotkeysSubpageContent(AppLocalizations l10n) => Consumer(
    builder: (context, ref, _) {
      final hotkeys = ref.watch(preferencesProvider.select((p) => p.hotkeys));
      final hotkeyStatuses = ref.watch(hotkeyStatusesProvider);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          generateSection(
            title: l10n.settingsHotkeysSection,
            items: [
              for (final action in HotkeyAction.values)
                _hotkeyTile(
                  l10n,
                  action: action,
                  binding: hotkeys[action],
                  status: hotkeyStatuses[action],
                ),
            ],
          ),
        ],
      );
    },
  );

  Widget _buildScreenShareSubpageContent(AppLocalizations l10n) => Consumer(
    builder: (context, ref, _) {
      final (:resolution, :frameRate, :codec, :degradation) = ref.watch(
        preferencesProvider.select(
          (p) => (
            resolution: p.screenShareResolution,
            frameRate: p.screenShareFrameRate,
            codec: p.screenShareCodec,
            degradation: p.screenShareDegradation,
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          generateSection(
            title: l10n.settingsScreenShareCapture,
            items: [
              SettingsOptionsTile<ScreenShareResolutionPreset>(
                icon: Icons.hd_rounded,
                title: l10n.settingsScreenShareResolution,
                options: ScreenShareResolutionPreset.values,
                value: resolution,
                textBuilder: (preset) =>
                    _screenShareResolutionLabel(l10n, preset),
                onChanged: (preset) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setScreenShareResolution(preset);
                },
              ),
              SettingsOptionsTile<ScreenShareFrameRatePreset>(
                icon: Icons.speed_rounded,
                title: l10n.settingsScreenShareFrameRate,
                options: ScreenShareFrameRatePreset.values,
                value: frameRate,
                textBuilder: (preset) =>
                    _screenShareFrameRateLabel(l10n, preset),
                onChanged: (preset) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setScreenShareFrameRate(preset);
                },
              ),
            ],
          ),
          generateSection(
            title: l10n.settingsScreenShareEncoding,
            items: [
              SettingsOptionsTile<ScreenShareCodecPreference>(
                icon: Icons.memory_rounded,
                title: l10n.settingsScreenShareCodec,
                options: ScreenShareCodecPreference.values,
                value: codec,
                textBuilder: (value) => _screenShareCodecLabel(l10n, value),
                onChanged: (value) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setScreenShareCodec(value);
                },
              ),
              SettingsOptionsTile<ScreenShareDegradationPreference>(
                icon: Icons.network_check_rounded,
                title: l10n.settingsScreenShareDegradation,
                options: ScreenShareDegradationPreference.values,
                value: degradation,
                textBuilder: (value) =>
                    _screenShareDegradationLabel(l10n, value),
                onChanged: (value) {
                  if (!mounted) return;
                  ref
                      .read(preferencesProvider.notifier)
                      .setScreenShareDegradation(value);
                },
              ),
            ],
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final compact = context.isCompact;

    final showHotkeys = isDesktopHotkeyPlatform();
    final showDesktopTray = isDesktopTrayPlatform();

    final isSubPage =
        _activeCategory != null || _activeGeneralSubcategory != null;

    final String pageTitle = switch (_activeGeneralSubcategory) {
      GeneralSubcategory.voice => l10n.settingsVoice,
      GeneralSubcategory.hotkeys => l10n.settingsHotkeys,
      GeneralSubcategory.screenShare => l10n.settingsScreenShare,
      null => switch (_activeCategory) {
        SettingsCategory.appearance => l10n.settingsTheme,
        SettingsCategory.general => l10n.settingsGeneral,
        SettingsCategory.about => l10n.settingsAbout,
        null => l10n.settingsTitle,
      },
    };

    final Widget activeContent;
    if (!isSubPage) {
      activeContent = _buildOverviewContent(l10n);
    } else {
      activeContent = switch (_activeCategory) {
        SettingsCategory.appearance => const ThemeSettingsView(),
        SettingsCategory.general => switch (_activeGeneralSubcategory) {
          null => _buildGeneralMenuContent(
            l10n,
            showHotkeys: showHotkeys,
            showDesktopTray: showDesktopTray,
          ),
          GeneralSubcategory.voice => _buildVoiceSubpageContent(
            l10n,
            showHotkeys: showHotkeys,
          ),
          GeneralSubcategory.hotkeys =>
            showHotkeys
                ? _buildHotkeysSubpageContent(l10n)
                : const SizedBox.shrink(),
          GeneralSubcategory.screenShare => _buildScreenShareSubpageContent(
            l10n,
          ),
        },
        SettingsCategory.about => const AboutCard(),
        null => const SizedBox.shrink(),
      };
    }

    final Color pageColor = context.pageColor;
    final safePadding = MediaQuery.paddingOf(context);
    final Widget pageContent = Material(
      color: pageColor,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          (compact ? 16.0 : 32.0) + safePadding.left,
          context.appBarInset + 16.0,
          (compact ? 16.0 : 32.0) + safePadding.right,
          40.0 + CompactBottomInsetScope.of(context) + safePadding.bottom,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: activeContent,
          ),
        ),
      ),
    );

    final Widget rightContent = SurfaceScope(
      level: SurfaceLevel.page,
      child: Scaffold(
        backgroundColor: pageColor,
        title: pageTitle,
        backAction: widget.asDetail ? _back : null,
        showBackButton: widget.asDetail,
        body: pageContent,
      ),
    );

    final tabScope = CompactRootTabScope.maybeOf(context);
    final isActiveTab = tabScope == null || tabScope.activeTabIndex == 2;
    final hasRouteBack =
        (GoRouter.maybeOf(context)?.canPop() ?? false) ||
        Navigator.of(context).canPop();
    final canPopAtOverview =
        !widget.asDetail &&
        _activeCategory == null &&
        _activeGeneralSubcategory == null &&
        (hasRouteBack || tabScope?.onExitToHome == null);
    final showSidebar = !compact && !widget.asDetail;

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              _back();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: PopScope(
            canPop: widget.asDetail || !isActiveTab || canPopAtOverview,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop || !isActiveTab) return;
              _back();
            },
            child: Material(
              color: pageColor,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showSidebar)
                    const AppNavigationSidebar(
                      selectedDestination: AppNavDestination.settings,
                    ),
                  Expanded(
                    child: SidebarContentInset(
                      hasSidebar: showSidebar,
                      child: rightContent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AudioDevicePicker extends ConsumerWidget {
  const _AudioDevicePicker({required this.output});

  final bool output;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final devices = ref.watch(audioDevicesProvider);
    return devices.when(
      loading: () => Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: ActivityIndicator(size: 16),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                l10n.settingsAudioLoading,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
      error: (error, stackTrace) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: IconSizes.medium,
              color: context.scheme.error,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.settingsAudioUnavailable,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => ref.invalidate(audioDevicesProvider),
              child: Text(l10n.commonRetry),
            ),
          ],
        ),
      ),
      data: (available) {
        final list = output ? available.outputs : available.inputs;
        final selectedId = output
            ? available.currentOutputId
            : available.currentInputId;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsOptionRow(
              label: l10n.settingsDeviceDefault,
              selected: selectedId == null,
              onTap: () =>
                  Navigator.of(context).pop(const AudioDeviceChoice(null)),
            ),
            for (final device in list)
              SettingsOptionRow(
                label: device.name,
                selected: device.id == selectedId,
                onTap: () =>
                    Navigator.of(context).pop(AudioDeviceChoice(device)),
              ),
          ],
        );
      },
    );
  }
}

String _localeLabel(AppLocalizations l10n, String? locale) => switch (locale) {
  null => l10n.settingsLanguageSystem,
  'en' => 'English',
  'zh' => '中文',
  _ => locale,
};

String _voiceMeterLabel(AppLocalizations l10n, VoiceMeterSource source) =>
    switch (source) {
      VoiceMeterSource.microphone => l10n.settingsVoiceMeterMic,
      VoiceMeterSource.received => l10n.settingsVoiceMeterReceived,
    };

String formatMicGainDb(int gainDb) {
  final clamped = gainDb.clamp(-20, 20);
  return clamped > 0 ? '+$clamped dB' : '$clamped dB';
}

class _MicGainTile extends ConsumerStatefulWidget {
  const _MicGainTile();

  @override
  ConsumerState<_MicGainTile> createState() => _MicGainTileState();
}

class _MicGainTileState extends ConsumerState<_MicGainTile> {
  static const int _minGainDb = -20;
  static const int _maxGainDb = 20;
  static const int _divisions = _maxGainDb - _minGainDb;

  int? _draggingGainDb;
  SessionController? _controller;
  StreamSubscription<({bool input, bool output})>? _resetSub;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(sessionViewProvider.notifier);
    _resetSub = ref.read(audioDeviceResetBusProvider).stream.listen((event) {
      if (event.input && _draggingGainDb != null && mounted) {
        setState(() => _draggingGainDb = null);
      }
    });
  }

  @override
  void dispose() {
    _resetSub?.cancel();
    if (_draggingGainDb case final pending?) {
      final controller = _controller;
      if (controller != null) {
        unawaited(controller.setMicGain(pending, persist: true));
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final committedGainDb = ref.watch(
      sessionViewProvider.select((view) => view.micGainDb),
    );
    final effectiveGainDb = (_draggingGainDb ?? committedGainDb).clamp(
      _minGainDb,
      _maxGainDb,
    );
    final formatted = formatMicGainDb(effectiveGainDb);

    return DecorationListItem(
      leading: Icon(
        Icons.tune_rounded,
        size: IconSizes.standard,
        color: scheme.onSurfaceVariant,
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.settingsMicGain,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: scheme.onSurface),
                ),
              ),
              if (effectiveGainDb != 0) ...[
                TonalButtonTheme(
                  size: TonalButtonSize.section,
                  child: ElasticPress(
                    child: IconButton(
                      onPressed: () {
                        setState(() => _draggingGainDb = null);
                        unawaited(
                          ref
                              .read(sessionViewProvider.notifier)
                              .setMicGain(0, persist: true),
                        );
                      },
                      icon: Semantics(
                        label: l10n.settingsMicGainReset,
                        child: const GlyphIcon(AppGlyphs.reset),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                formatted,
                style: AppTextStyle.subheadline
                    .of(context, emphasized: effectiveGainDb != 0)
                    .copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
              ),
            ],
          ),
          MergeSemantics(
            child: Semantics(
              label: l10n.settingsMicGain,
              child: Slider(
                min: _minGainDb.toDouble(),
                max: _maxGainDb.toDouble(),
                divisions: _divisions,
                value: effectiveGainDb.toDouble(),
                label: formatted,
                onChanged: (value) {
                  final next = value.round().clamp(_minGainDb, _maxGainDb);
                  setState(() => _draggingGainDb = next);
                  unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .setMicGain(next, persist: false),
                  );
                },
                onChangeEnd: (value) {
                  final next = value.round().clamp(_minGainDb, _maxGainDb);
                  setState(() => _draggingGainDb = null);
                  unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .setMicGain(next, persist: true),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _screenShareResolutionLabel(
  AppLocalizations l10n,
  ScreenShareResolutionPreset preset,
) => switch (preset) {
  ScreenShareResolutionPreset.p720 => l10n.settingsScreenShareResolution720p,
  ScreenShareResolutionPreset.p1080 => l10n.settingsScreenShareResolution1080p,
};

String _screenShareFrameRateLabel(
  AppLocalizations l10n,
  ScreenShareFrameRatePreset preset,
) => switch (preset) {
  ScreenShareFrameRatePreset.fps30 => l10n.settingsScreenShareFrameRate30,
  ScreenShareFrameRatePreset.fps60 => l10n.settingsScreenShareFrameRate60,
};

String _screenShareCodecLabel(
  AppLocalizations l10n,
  ScreenShareCodecPreference codec,
) => switch (codec) {
  ScreenShareCodecPreference.vp8 => l10n.settingsScreenShareCodecVp8,
  ScreenShareCodecPreference.h264 => l10n.settingsScreenShareCodecH264,
};

String _screenShareDegradationLabel(
  AppLocalizations l10n,
  ScreenShareDegradationPreference degradation,
) => switch (degradation) {
  ScreenShareDegradationPreference.maintainResolution =>
    l10n.settingsScreenShareDegradationResolution,
  ScreenShareDegradationPreference.maintainFramerate =>
    l10n.settingsScreenShareDegradationFramerate,
};
