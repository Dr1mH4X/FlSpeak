import 'dart:async';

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
import 'widgets/hotkey_recorder.dart';
import 'widgets/image_host_settings_view.dart';
import 'widgets/mic_test_meter.dart';
import 'widgets/settings_dialogs.dart';
import 'widgets/settings_section.dart';
import 'widgets/theme_settings_view.dart';

part 'settings_general_subpages.dart';
part 'settings_sound_cues_subpage.dart';
part 'settings_voice_subpage.dart';

enum SettingsCategory { appearance, general, about }

enum GeneralSubcategory { voice, soundCues, hotkeys, screenShare, imageUpload }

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

abstract class _SettingsPageStateBase extends ConsumerState<SettingsPage> {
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
}

class _SettingsPageState extends _SettingsPageStateBase
    with
        _SettingsGeneralSubpagesMixin,
        _SettingsSoundCuesSubpageMixin,
        _SettingsVoiceSubpageMixin {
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

  Future<void> _confirmClearChatHistory(
    BuildContext context,
    AppLocalizations l10n,
  ) async {
    final scheme = context.scheme;
    final confirmed = await showAppModal<bool>(
      context,
      title: l10n.settingsClearChatHistoryTitle,
      builder: (modalContext) => Text(
        l10n.settingsClearChatHistoryBody,
        style: modalContext.texts.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
          height: 1.5,
        ),
      ),
      footer: (modalContext) => Flexible(
        child: Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton(
              onPressed: () => Navigator.of(modalContext).pop(false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              style: ButtonStyle.from(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(modalContext).pop(true),
              child: Text(l10n.settingsClearChatHistoryConfirm),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && mounted) {
      await ref.read(sessionViewProvider.notifier).clearChatHistory();
    }
  }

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
              SettingsTile(
                icon: Icons.notifications_active_outlined,
                title: l10n.settingsSoundCues,
                onTap: () =>
                    _enterGeneralSubcategory(GeneralSubcategory.soundCues),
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
                onTap: () =>
                    _enterGeneralSubcategory(GeneralSubcategory.imageUpload),
              ),
              SettingsTile(
                icon: Icons.delete_sweep_outlined,
                title: l10n.settingsClearChatHistory,
                onTap: () => unawaited(_confirmClearChatHistory(context, l10n)),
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
      GeneralSubcategory.soundCues => l10n.settingsSoundCues,
      GeneralSubcategory.hotkeys => l10n.settingsHotkeys,
      GeneralSubcategory.screenShare => l10n.settingsScreenShare,
      GeneralSubcategory.imageUpload => l10n.imageHostTitle,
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
          GeneralSubcategory.soundCues => _buildSoundCuesSubpageContent(l10n),
          GeneralSubcategory.hotkeys =>
            showHotkeys
                ? _buildHotkeysSubpageContent(l10n)
                : const SizedBox.shrink(),
          GeneralSubcategory.screenShare => _buildScreenShareSubpageContent(
            l10n,
          ),
          GeneralSubcategory.imageUpload => const ImageHostSettingsView(),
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
