part of 'settings_page.dart';

mixin _SettingsStorageSubpageMixin on _SettingsPageStateBase {
  bool _clearingCache = false;

  Future<void> _copyDirectoryPath(AppLocalizations l10n, String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    if (!mounted) return;
    ref
        .read(noticeCenterProvider.notifier)
        .show(l10n.commonCopied, tone: NoticeTone.info);
  }

  Future<void> _clearMediaCache() async {
    if (_clearingCache) return;
    _clearingCache = true;
    try {
      await ref.read(sessionViewProvider.notifier).clearMediaCache();
    } finally {
      _clearingCache = false;
    }
  }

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

  Widget _buildStorageSubpageContent(AppLocalizations l10n) {
    final storePath = ref.watch(storePathProvider);
    final dataDir = p.dirname(storePath);
    final cacheDir = ref.watch(cacheDirProvider);
    final logDir = logDirectoryFor(storePath).path;

    SettingsTile directoryTile({
      required IconData icon,
      required String title,
      required String path,
    }) => SettingsTile(
      icon: icon,
      title: title,
      trailing: IconButton(
        onPressed: () => unawaited(_copyDirectoryPath(l10n, path)),
        iconSize: IconSizes.small,
        style: ButtonStyle.from(
          foregroundColor: context.scheme.onSurfaceVariant,
          padding: const EdgeInsets.all(4),
          minimumSize: const Size.square(32),
        ),
        icon: Icon(
          Icons.copy_rounded,
          semanticLabel: l10n.settingsStorageCopyPath,
        ),
      ),
      onTap: () => unawaited(_copyDirectoryPath(l10n, path)),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        generateSection(
          title: l10n.settingsStorageDirectories,
          items: [
            directoryTile(
              icon: Icons.folder_outlined,
              title: l10n.settingsStorageDataDir,
              path: dataDir,
            ),
            directoryTile(
              icon: Icons.cached_rounded,
              title: l10n.settingsStorageCacheDir,
              path: cacheDir,
            ),
            directoryTile(
              icon: Icons.description_outlined,
              title: l10n.settingsStorageLogDir,
              path: logDir,
            ),
          ],
        ),
        generateSection(
          title: l10n.settingsStorageCleanup,
          items: [
            SettingsTile(
              icon: Icons.cleaning_services_outlined,
              title: l10n.settingsClearCache,
              onTap: () => unawaited(_clearMediaCache()),
            ),
            SettingsTile(
              icon: Icons.delete_sweep_outlined,
              title: l10n.settingsClearChatHistory,
              onTap: () => unawaited(_confirmClearChatHistory(context, l10n)),
            ),
          ],
        ),
      ],
    );
  }
}
