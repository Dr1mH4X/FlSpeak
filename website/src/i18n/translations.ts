export type Locale = 'zh' | 'en';

export const translations = {
  zh: {
    appTitle: 'FlSpeak',
    skipToMain: '跳至主要内容',
    navChangelog: '更新日志',
    navGithub: 'GitHub 仓库',
    langSwitchLabel: '切换语言为 English',
    langBadge: 'EN',
    themeSwitchToLight: '切换为浅色模式',
    themeSwitchToDark: '切换为深色模式',

    // Hero
    eyebrowReleased: '{tag} 现已发布',
    heroTitlePrefix: '适用于',
    heroPlatformTriggerAria: '选择目标操作系统平台，当前为 {platform}',
    heroLede: '另一个多平台、开源的 TeamSpeak 客户端。',
    ctaDownloadFor: '下载 {platform} 版',
    heroIosNotice: '当前设备为 iOS，FlSpeak 暂未提供 iOS 构建，可在上方切换桌面端或 Android 版本。',

    // Platforms
    platformWindows: 'Windows',
    platformMacos: 'macOS',
    platformLinux: 'Linux',
    platformAndroid: 'Android',
    platformPopupTitle: '选择目标平台',
    platformSubWindows: 'Windows 10 / 11 · x64 与 ARM64',
    platformSubMacos: 'macOS 13+ · Apple Silicon 与 Intel',
    platformSubLinux: '主流发行版 · x64 与 ARM64',
    platformSubAndroid: 'Android 8.0+ · ARM64',
    chipAppleSilicon: 'Apple Silicon',
    chipIntel: 'Intel',
    chipUniversal: '通用架构',

    // FactsGrid (Bento Showcase)
    featuresEyebrow: '设计细节',
    featuresHeading: '克制，轻量，但该有的都在',
    fact1Title: '无头托盘 · ~8 MB 内存',
    fact1Body: '隐藏至系统托盘 30 秒后自动卸载 Flutter 界面引擎，仅保留 Rust 音频与协议核心驻留后台，实测占用 5–10 MB。',
    fact2Title: 'tsclient-rs 驱动',
    fact2Body: '基于 tsclient-rs 强力驱动，补齐低占用的最后一块拼图。',
    fact3Title: '开源 · AGPL-3.0',
    fact3Body: '以 AGPL-3.0 协议完整开源，覆盖 Windows、macOS、Linux 与 Android。',
    fact4Title: 'OpenProtocol',
    fact4Body: '客户端间开放扩展协议：自动识别对端客户端与机器人身份，并在输入框原生弹出机器人指令补全。',
    fact4FootnotePrefix: '原生适配 TSClaw，同样支持 ',
    fact4FootnoteLink: 'teamspeak-music-bot',

    // Changelog Section
    changelogIndex: '02',
    changelogTitle: '更新日志',
    changelogStats: '共 {count} 个版本节点 · 始于 {since}',
    changelogNoStats: '基于 Git 真实提交历史自动生成',
    changelogLead: '',
    changelogSearchPlaceholder: '搜索功能、修复、模块或 Commit Hash…',
    changelogSearchShortcutHint: '按 / 搜索',
    changelogSearchStats: '{versions} 个版本中有 {matches} 条匹配',
    changelogSearchNoMatch: '没有找到与 “{query}” 匹配的更新记录',
    changelogClearSearch: '清除',
    changelogLatestBadge: '最新',
    changelogCommitNodeBadge: '提交快照',
    changelogViewOnGithub: '在 GitHub 查看',
    changelogCatBreaking: '升级注意',
    changelogCatFeat: '新增',
    changelogCatFix: '修复',
    changelogCatPerf: '优化',
    changelogCatRevert: '回滚',
    changelogCatOther: '其他',
    changelogSummaryTitle: '版本主线',
    changelogContributorsTitle: '贡献者',
    changelogRawCommitsTitle: '完整提交记录',
    changelogExpandCommits: '展开提交记录 ({count} 条)',
    changelogCollapseCommits: '收起提交记录',
    changelogViewAllHistory: '查看往期所有版本更新 ({total} 个版本) →',
    changelogBackToHome: '返回首页',
    changelogTocTitle: '版本目录',
    changelogAllReleasesTitle: '版本发布历史',
    changelogAllReleasesSubtitle: 'FlSpeak 的所有正式版本发布与开发日志',
    changelogLatestReleaseHeading: '最新版本发布',
    changelogShowMore: '显示更早的版本（还有 {remaining} 个）',
    changelogEmptyTitle: '暂无更新日志记录',
    changelogEmptyBody: '当前未能读取到版本历史记录，请直接前往 GitHub 查看最新提交。',
    changelogViewCommits: '查看 GitHub Commits',

    // Footer
    footerLicense: '基于 GNU Affero General Public License v3.0 (AGPL-3.0) 开源发布。',
    footerLinkGithub: 'GitHub',
    footerLinkReleases: 'Releases',
    footerLinkIssues: '问题反馈',
    footerLinkLicense: 'AGPL-3.0 协议',
    footerPoweredBy: '协议底层由 tsclient-rs 驱动',
  },
  en: {
    appTitle: 'FlSpeak',
    skipToMain: 'Skip to main content',
    navChangelog: 'Changelog',
    navGithub: 'GitHub Repository',
    langSwitchLabel: 'Switch language to 中文',
    langBadge: '中',
    themeSwitchToLight: 'Switch to light theme',
    themeSwitchToDark: 'Switch to dark theme',

    // Hero
    eyebrowReleased: '{tag} released',
    heroTitlePrefix: 'for',
    heroPlatformTriggerAria: 'Select target operating system, currently {platform}',
    heroLede: 'Yet another teamspeak client, multi-platform and open-source.',
    ctaDownloadFor: 'Download for {platform}',
    heroIosNotice: 'iOS detected. FlSpeak does not offer an iOS build yet — switch to a desktop or Android package above.',

    // Platforms
    platformWindows: 'Windows',
    platformMacos: 'macOS',
    platformLinux: 'Linux',
    platformAndroid: 'Android',
    platformPopupTitle: 'Select platform',
    platformSubWindows: 'Windows 10 / 11 · x64 & ARM64',
    platformSubMacos: 'macOS 13+ · Apple Silicon & Intel',
    platformSubLinux: 'Major distros · x64 & ARM64',
    platformSubAndroid: 'Android 8.0+ · ARM64',
    chipAppleSilicon: 'Apple Silicon',
    chipIntel: 'Intel',
    chipUniversal: 'Universal',

    // FactsGrid (Bento Showcase)
    featuresEyebrow: 'Built for everyday voice',
    featuresHeading: 'Light in the tray, sharp in the room',
    fact1Title: '~8 MB in Tray',
    fact1Body: 'Hide FlSpeak to the system tray and it unloads the Flutter UI engine after 30s, keeping the Rust voice core live at ~5–10 MB RAM.',
    fact2Title: 'Powered by tsclient-rs',
    fact2Body: 'Powered by tsclient-rs — the final piece of a truly lightweight footprint.',
    fact3Title: 'Open Source · AGPL-3.0',
    fact3Body: 'Fully open source under AGPL-3.0 across Windows, macOS, Linux, and Android.',
    fact4Title: 'OpenProtocol',
    fact4Body: 'Open peer and bot discovery built on tsclient-rs — surface client badges and native command autocomplete right above the composer.',
    fact4FootnotePrefix: 'Built with TSClaw, and also supports ',
    fact4FootnoteLink: 'teamspeak-music-bot',

    // Changelog Section
    changelogIndex: '02',
    changelogTitle: 'Changelog',
    changelogStats: '{count} nodes · Since {since}',
    changelogNoStats: 'Generated directly from real Git commit history',
    changelogLead: '',
    changelogSearchPlaceholder: 'Search features, fixes, scopes, or commit hashes…',
    changelogSearchShortcutHint: 'Press / to search',
    changelogSearchStats: '{matches} matches across {versions} versions',
    changelogSearchNoMatch: 'No changelog entries matched “{query}”',
    changelogClearSearch: 'Clear',
    changelogLatestBadge: 'Latest',
    changelogCommitNodeBadge: 'Commit Snapshot',
    changelogViewOnGithub: 'View on GitHub',
    changelogCatBreaking: 'Breaking Changes',
    changelogCatFeat: 'Features',
    changelogCatFix: 'Bug Fixes',
    changelogCatPerf: 'Performance',
    changelogCatRevert: 'Reverts',
    changelogCatOther: 'Others',
    changelogSummaryTitle: 'Overview',
    changelogContributorsTitle: 'Contributors',
    changelogRawCommitsTitle: 'Commit Log',
    changelogExpandCommits: 'Show commit details ({count} commits)',
    changelogCollapseCommits: 'Hide commit details',
    changelogViewAllHistory: 'View all past releases ({total} versions) →',
    changelogBackToHome: 'Back to Home',
    changelogTocTitle: 'Versions',
    changelogAllReleasesTitle: 'Release History',
    changelogAllReleasesSubtitle: 'All release notes and development logs for FlSpeak',
    changelogLatestReleaseHeading: 'Latest Release',
    changelogShowMore: 'Show earlier versions ({remaining} more)',
    changelogEmptyTitle: 'No changelog entries available',
    changelogEmptyBody: 'No commit history or release notes could be loaded at this time. Visit GitHub to browse commits directly.',
    changelogViewCommits: 'Browse GitHub Commits',

    // Footer
    footerLicense: 'Released under the GNU Affero General Public License v3.0 (AGPL-3.0).',
    footerLinkGithub: 'GitHub',
    footerLinkReleases: 'Releases',
    footerLinkIssues: 'Issues',
    footerLinkLicense: 'AGPL-3.0 License',
    footerPoweredBy: 'Protocol layer powered by tsclient-rs',
  },
} as const;

export type TranslationKey = keyof typeof translations.zh;

// 编译期保证 zh 与 en 的词条键集合完全一致。
type _AssertSameKeys<
  A extends Record<string, string>,
  B extends Record<string, string>,
> = Exclude<keyof A, keyof B> extends never
  ? Exclude<keyof B, keyof A> extends never
    ? true
    : never
  : never;
const _translationKeysAligned: _AssertSameKeys<
  typeof translations.zh,
  typeof translations.en
> = true;
void _translationKeysAligned;

export function formatTranslation(
  locale: Locale,
  key: TranslationKey,
  vars?: Record<string, string | number>
): string {
  const dict = translations[locale] ?? translations.zh;
  const template: string = dict[key] ?? translations.zh[key] ?? String(key);
  if (!vars) return template;
  return template.replace(/\{(\w+)\}/g, (_, token: string) => {
    const val = vars[token];
    return val === undefined || val === null ? '' : String(val);
  });
}
