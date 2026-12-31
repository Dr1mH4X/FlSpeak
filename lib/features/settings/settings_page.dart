import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        Scaffold,
        Slider,
        Switch,
        TextButton;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;

import '../../core/logging/log_export.dart';
import '../../core/logging/logger.dart';
import '../../core/models.dart';
import '../../core/notices.dart';
import '../../core/hotkey_runtime.dart';
import '../../core/hotkeys.dart';
import '../../core/platform/desktop_tray.dart';
import '../../core/platform/file_export.dart';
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
import 'widgets/hotkey_recorder.dart';
import 'widgets/image_host_settings_view.dart';
import 'widgets/mic_test_meter.dart';
import 'widgets/settings_dialogs.dart';
import 'widgets/settings_section.dart';
import 'widgets/theme_settings_view.dart';

part 'settings_general_subpages.dart';
part 'settings_sound_cues_subpage.dart';
part 'settings_storage_subpage.dart';
part 'settings_voice_subpage.dart';

enum SettingsCategory {
  voice,
  soundCues,
  screenShare,
  appearance,
  hotkeys,
  imageUpload,
  storage,
  about,
}

/// 设置项页面：宽屏为左侧全局导航侧边栏 + 右侧分组总览；窄屏为分组总览。
/// 二级终末页通过 `showExtend(forceFull: true)` 整页推入，窄屏为 CardPageRoute，
/// 宽屏为 FadePageRoute。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key, this.initialCategory, this.asDetail = false});

  /// 整页推入的二级终末页初始分类；一级总览页为 null。
  final SettingsCategory? initialCategory;

  /// 独立推入的详情页：返回键退栈而不是回到总览。
  final bool asDetail;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

abstract class _SettingsPageStateBase extends ConsumerState<SettingsPage> {
  SettingsCategory? _activeCategory;

  /// 页面销毁时 `ref` 已不可用，提前持有会话控制器用于收尾测试麦克风。
  late final SessionController _session;

  @override
  void initState() {
    super.initState();
    _activeCategory = widget.initialCategory;
    _session = ref.read(sessionViewProvider.notifier);
    if (isDesktopHotkeyPlatform()) {
      ref.read(hotkeyStatusesProvider.notifier).requestRetry();
    }
  }

  @override
  void dispose() {
    // 离开「语音」设置页即结束测试麦克风。
    if (_activeCategory == SettingsCategory.voice) {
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
}

class _SettingsPageState extends _SettingsPageStateBase
    with
        _SettingsGeneralSubpagesMixin,
        _SettingsSoundCuesSubpageMixin,
        _SettingsStorageSubpageMixin,
        _SettingsVoiceSubpageMixin {
  Widget _buildOverviewContent(
    AppLocalizations l10n, {
    required bool showHotkeys,
    required bool showDesktopTray,
  }) => SectionColumn(
    children: [
      generateSection(
        title: l10n.settingsSectionCall,
        items: [
          SettingsTile(
            key: const ValueKey('settings-voice'),
            icon: Icons.headphones_outlined,
            title: l10n.settingsVoice,
            onTap: () => _enterCategory(SettingsCategory.voice),
          ),
          SettingsTile(
            key: const ValueKey('settings-sound-cues'),
            icon: Icons.notifications_active_outlined,
            title: l10n.settingsSoundCues,
            onTap: () => _enterCategory(SettingsCategory.soundCues),
          ),
          SettingsTile(
            key: const ValueKey('settings-screen-share'),
            icon: Icons.screen_share_outlined,
            title: l10n.settingsScreenShare,
            onTap: () => _enterCategory(SettingsCategory.screenShare),
          ),
        ],
      ),
      generateSection(
        title: l10n.settingsSectionPreferences,
        items: [
          SettingsTile(
            key: const ValueKey('settings-theme'),
            icon: Icons.palette_outlined,
            title: l10n.settingsTheme,
            onTap: () => _enterCategory(SettingsCategory.appearance),
          ),
          Consumer(
            builder: (context, ref, _) {
              final locale = ref.watch(
                preferencesProvider.select((p) => p.locale),
              );
              return SettingsOptionsTile<String?>(
                key: const ValueKey('settings-language'),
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
          if (showHotkeys)
            SettingsTile(
              key: const ValueKey('settings-hotkeys'),
              icon: Icons.keyboard_alt_outlined,
              title: l10n.settingsHotkeys,
              onTap: () => _enterCategory(SettingsCategory.hotkeys),
            ),
          if (showDesktopTray)
            Consumer(
              builder: (context, ref, _) {
                final closeToTray = ref.watch(
                  preferencesProvider.select((p) => p.closeToTray),
                );
                return SettingsTile(
                  key: const ValueKey('settings-close-to-tray'),
                  icon: Icons.close_fullscreen_rounded,
                  title: l10n.settingsCloseToTray,
                  trailing: Switch(
                    semanticLabel: l10n.settingsCloseToTray,
                    value: closeToTray,
                    onChanged: ref
                        .read(preferencesProvider.notifier)
                        .setCloseToTray,
                  ),
                  onTap: () => ref
                      .read(preferencesProvider.notifier)
                      .setCloseToTray(!closeToTray),
                );
              },
            ),
        ],
      ),
      generateSection(
        title: l10n.settingsSectionData,
        items: [
          SettingsTile(
            key: const ValueKey('settings-image-upload'),
            icon: Icons.cloud_upload_outlined,
            title: l10n.imageHostTitle,
            onTap: () => _enterCategory(SettingsCategory.imageUpload),
          ),
          SettingsTile(
            key: const ValueKey('settings-storage'),
            icon: Icons.storage_outlined,
            title: l10n.settingsStorage,
            onTap: () => _enterCategory(SettingsCategory.storage),
          ),
          Consumer(
            builder: (context, ref, _) {
              final logLevel = ref.watch(
                preferencesProvider.select((p) => p.logLevel),
              );
              return SettingsOptionsTile<AppLogLevel>(
                key: const ValueKey('settings-log-level'),
                icon: Icons.bug_report_outlined,
                title: l10n.settingsLogLevel,
                options: AppLogLevel.values,
                value: logLevel,
                textBuilder: (level) => level.id,
                onChanged: (level) {
                  if (!mounted) return;
                  ref.read(preferencesProvider.notifier).setLogLevel(level);
                },
              );
            },
          ),
        ],
      ),
      generateSection(
        title: l10n.settingsSectionOther,
        items: [
          Consumer(
            builder: (context, ref, _) {
              final showServerQueryClients = ref.watch(
                preferencesProvider.select((p) => p.showServerQueryClients),
              );
              return SettingsTile(
                key: const ValueKey('settings-show-server-query-clients'),
                icon: Icons.terminal_rounded,
                title: l10n.settingsShowServerQueryClients,
                trailing: Switch(
                  semanticLabel: l10n.settingsShowServerQueryClients,
                  value: showServerQueryClients,
                  onChanged: ref
                      .read(preferencesProvider.notifier)
                      .setShowServerQueryClients,
                ),
                onTap: () => ref
                    .read(preferencesProvider.notifier)
                    .setShowServerQueryClients(!showServerQueryClients),
              );
            },
          ),
          Consumer(
            builder: (context, ref, _) {
              final autoCheckUpdate = ref.watch(
                preferencesProvider.select((p) => p.autoCheckUpdate),
              );
              return SettingsTile(
                key: const ValueKey('settings-auto-update'),
                icon: Icons.update_rounded,
                title: l10n.settingsAutoCheckUpdate,
                trailing: Switch(
                  semanticLabel: l10n.settingsAutoCheckUpdate,
                  value: autoCheckUpdate,
                  onChanged: ref
                      .read(preferencesProvider.notifier)
                      .setAutoCheckUpdate,
                ),
                onTap: () => ref
                    .read(preferencesProvider.notifier)
                    .setAutoCheckUpdate(!autoCheckUpdate),
              );
            },
          ),
          Consumer(
            builder: (context, ref, _) {
              final latestVersion = ref.watch(
                updateProvider.select(
                  (update) => update.available ? update.latestVersion : null,
                ),
              );
              return SettingsTile(
                key: const ValueKey('settings-about'),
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

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final compact = context.isCompact;

    final showHotkeys = isDesktopHotkeyPlatform();
    final showDesktopTray = isDesktopTrayPlatform();

    final String pageTitle = switch (_activeCategory) {
      SettingsCategory.voice => l10n.settingsVoice,
      SettingsCategory.soundCues => l10n.settingsSoundCues,
      SettingsCategory.screenShare => l10n.settingsScreenShare,
      SettingsCategory.appearance => l10n.settingsTheme,
      SettingsCategory.hotkeys => l10n.settingsHotkeys,
      SettingsCategory.imageUpload => l10n.imageHostTitle,
      SettingsCategory.storage => l10n.settingsStorage,
      SettingsCategory.about => l10n.settingsAbout,
      null => l10n.settingsTitle,
    };

    final Widget activeContent = switch (_activeCategory) {
      null => _buildOverviewContent(
        l10n,
        showHotkeys: showHotkeys,
        showDesktopTray: showDesktopTray,
      ),
      SettingsCategory.voice => _buildVoiceSubpageContent(
        l10n,
        showHotkeys: showHotkeys,
      ),
      SettingsCategory.soundCues => _buildSoundCuesSubpageContent(l10n),
      SettingsCategory.screenShare => _buildScreenShareSubpageContent(l10n),
      SettingsCategory.appearance => const ThemeSettingsView(),
      SettingsCategory.hotkeys =>
        showHotkeys
            ? _buildHotkeysSubpageContent(l10n)
            : const SizedBox.shrink(),
      SettingsCategory.imageUpload => const ImageHostSettingsView(),
      SettingsCategory.storage => _buildStorageSubpageContent(l10n),
      SettingsCategory.about => const AboutCard(),
    };

    final Color pageColor = context.pageColor;

    final Widget rightContent = SurfaceScope(
      level: SurfaceLevel.page,
      child: Scaffold(
        backgroundColor: pageColor,
        title: pageTitle,
        backAction: widget.asDetail ? _back : null,
        showBackButton: widget.asDetail,
        body: Builder(
          builder: (bodyContext) {
            final safePadding = MediaQuery.paddingOf(bodyContext);
            return Material(
              color: pageColor,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  (compact ? 16.0 : 32.0) + safePadding.left,
                  bodyContext.contentTopPadding,
                  (compact ? 16.0 : 32.0) + safePadding.right,
                  40.0 +
                      CompactBottomInsetScope.of(bodyContext) +
                      safePadding.bottom,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: activeContent,
                  ),
                ),
              ),
            );
          },
        ),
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
