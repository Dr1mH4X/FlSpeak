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
      footer: (modalContext) => ModalActionBar(
        actions: [
          ModalAction(
            key: const ValueKey('settings-clear-chat-cancel'),
            label: l10n.commonCancel,
            onPressed: () => Navigator.of(modalContext).pop(false),
          ),
          ModalAction(
            key: const ValueKey('settings-clear-chat-confirm'),
            label: l10n.settingsClearChatHistoryConfirm,
            tone: ModalActionTone.destructive,
            onPressed: () => Navigator.of(modalContext).pop(true),
          ),
        ],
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
      required String keyName,
    }) => SettingsTile(
      key: ValueKey(keyName),
      icon: icon,
      title: title,
      trailing: Semantics(
        container: true,
        label: l10n.settingsStorageCopyPath,
        child: ExcludeSemantics(
          child: IconButton(
            key: ValueKey('$keyName-copy'),
            onPressed: () => unawaited(_copyDirectoryPath(l10n, path)),
            iconSize: IconSizes.small,
            style: ButtonStyle.from(
              foregroundColor: context.scheme.onSurfaceVariant,
              padding: const EdgeInsets.all(4),
              minimumSize: const Size.square(32),
            ),
            icon: const Icon(Icons.copy_rounded),
          ),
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
              keyName: 'settings-storage-data-dir',
              icon: Icons.folder_outlined,
              title: l10n.settingsStorageDataDir,
              path: dataDir,
            ),
            directoryTile(
              keyName: 'settings-storage-cache-dir',
              icon: Icons.cached_rounded,
              title: l10n.settingsStorageCacheDir,
              path: cacheDir,
            ),
            directoryTile(
              keyName: 'settings-storage-log-dir',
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
              key: const ValueKey('settings-storage-clear-cache'),
              icon: Icons.cleaning_services_outlined,
              title: l10n.settingsClearCache,
              onTap: () => unawaited(_clearMediaCache()),
            ),
            SettingsTile(
              key: const ValueKey('settings-storage-clear-chat-history'),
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
