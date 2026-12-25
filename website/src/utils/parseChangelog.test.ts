import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { parseHashRoute } from '../hooks/useUrlState.ts';
import { formatTranslation, translations } from '../i18n/translations.ts';
import {
  classifyAllAssets,
  classifyReleaseAsset,
  findRecommendedAsset,
  formatBytesToMb,
  getExpectedAssetFilename,
  parseArchFromStrings,
  parseOsFromUserAgent,
} from './detectDevice.ts';
import {
  buildChangelogFromCommits,
  filterChangelogVersions,
  parseChangelogMarkdown,
  splitHighlightSegments,
} from './parseChangelog.ts';

const __dirname = dirname(fileURLToPath(import.meta.url));

test('parseChangelogMarkdown extracts version headers, categories, scopes, and commit hashes', () => {
  const md = `# Changelog

## [0.2.0](https://github.com/Dr1mH4X/FlSpeak/compare/v0.1.0...v0.2.0) (2026-10-29)

### Breaking Changes

* **proto:** enforce strict self-hosted suffix boundary ([a1b2c3d](https://github.com/Dr1mH4X/FlSpeak/commit/a1b2c3d4e5f60000))

### Features

* **audio:** add dual-thread full-duplex cpal engine (f9e8d7c)

### Bug Fixes

* fix reconnect actor race condition
`;

  const parsed = parseChangelogMarkdown(md);
  assert.equal(parsed.length, 1);
  assert.equal(parsed[0].version, 'v0.2.0');
  assert.equal(parsed[0].anchorId, 'v0.2.0');
  assert.equal(parsed[0].date, '2026-10-29');
  assert.equal(parsed[0].year, '2026');
  assert.equal(parsed[0].isTagRelease, true);
  assert.equal(parsed[0].sections.length, 3);

  const breaking = parsed[0].sections[0];
  assert.equal(breaking.category, 'breaking');
  assert.equal(breaking.items[0].scope, 'proto');
  assert.equal(
    breaking.items[0].description,
    'enforce strict self-hosted suffix boundary'
  );
  assert.equal(breaking.items[0].shortHash, 'a1b2c3d');

  const feat = parsed[0].sections[1];
  assert.equal(feat.category, 'feat');
  assert.equal(feat.items[0].scope, 'audio');
  assert.equal(feat.items[0].shortHash, 'f9e8d7c');
});

test('buildChangelogFromCommits groups conventional commits by date and filters non-conventional noise', () => {
  const commits = [
    {
      sha: '13a27739988776655',
      date: '2026-10-31',
      message: 'feat(workspace): add voice activity ribbon meter',
    },
    {
      sha: '99887766554433221',
      date: '2026-10-31',
      message: 'fix(session)!: serialize client calls in LocalSet actor',
    },
    {
      sha: '00000000000000000',
      date: '2026-10-31',
      message: 'Merge pull request #12 from feature/branch',
    },
  ];

  const versions = buildChangelogFromCommits(commits);
  assert.equal(versions.length, 1);
  assert.equal(versions[0].version, 'main@13a2773');
  assert.equal(versions[0].isTagRelease, false);
  assert.equal(versions[0].sections.length, 2);
  assert.equal(versions[0].sections[0].category, 'breaking');
  assert.equal(versions[0].sections[1].category, 'feat');
});

test('filterChangelogVersions and splitHighlightSegments accurately filter and highlight matches', () => {
  const versions = buildChangelogFromCommits([
    {
      sha: '13a27739988776655',
      date: '2026-10-31',
      message: 'feat(audio): add Opus softclip limiter',
    },
    {
      sha: 'ef10a219988776655',
      date: '2026-10-30',
      message: 'fix(ui): preserve workspace state on theme switch',
    },
  ]);

  const res = filterChangelogVersions(versions, 'opus');
  assert.equal(res.matchedVersionsCount, 1);
  assert.equal(res.matchedItemsCount, 1);
  assert.equal(res.versions[0].version, 'main@13a2773');

  const segs = splitHighlightSegments('add Opus softclip limiter', 'opus');
  assert.equal(segs.length, 3);
  assert.deepEqual(segs[1], { text: 'Opus', highlighted: true });
});

test('classifyReleaseAsset and findRecommendedAsset classify setup.dart artifacts accurately', () => {
  const rawAssets = [
    {
      name: 'FlSpeak-0.2.0-windows-x64.zip',
      size: 18 * 1024 * 1024,
      browser_download_url: 'https://example.com/win.zip',
    },
    {
      name: 'FlSpeak-0.2.0-windows-x64-setup.exe',
      size: 14.5 * 1024 * 1024,
      browser_download_url: 'https://example.com/win.exe',
    },
    {
      name: 'FlSpeak-0.2.0-macos-arm64.app.tar.gz',
      size: 16 * 1024 * 1024,
      browser_download_url: 'https://example.com/mac.tar.gz',
    },
    {
      name: 'FlSpeak-0.2.0-linux-x64.tar.gz',
      size: 15 * 1024 * 1024,
      browser_download_url: 'https://example.com/linux.tar.gz',
    },
    {
      name: 'FlSpeak-0.2.0-android-arm64.apk',
      size: 22 * 1024 * 1024,
      browser_download_url: 'https://example.com/android.apk',
    },
    {
      name: 'SHA256SUMS.txt',
      size: 512,
      browser_download_url: 'https://example.com/SHA256SUMS.txt',
    },
  ];

  assert.equal(classifyReleaseAsset(rawAssets[5]), null);

  const classified = classifyAllAssets(rawAssets);
  assert.equal(classified.length, 5);

  const winRec = findRecommendedAsset(classified, 'windows', 'x64');
  assert.ok(winRec);
  assert.equal(winRec.badge, 'EXE');
  assert.equal(winRec.recommended, true);

  const macRec = findRecommendedAsset(classified, 'macos', 'arm64');
  assert.ok(macRec);
  assert.equal(macRec.platform, 'macos');
  assert.equal(macRec.macChip, 'apple-silicon');
  assert.equal(macRec.recommended, true);

  assert.equal(formatBytesToMb(15728640), '15.0 MB');
  assert.equal(
    parseOsFromUserAgent('Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)'),
    'macos'
  );
  assert.equal(parseArchFromStrings('Linux aarch64'), 'arm64');
  assert.equal(
    getExpectedAssetFilename('macos', 'arm64', 'v0.1.20'),
    'flspeak-0.1.20-macos-arm64.dmg'
  );
  assert.equal(
    getExpectedAssetFilename('macos', 'x64', 'v0.1.20'),
    'flspeak-0.1.20-macos-amd64.dmg'
  );
  assert.equal(
    getExpectedAssetFilename('android', 'arm64', 'v0.1.20'),
    'flspeak-0.1.20-android-arm64-v8a.apk'
  );
});

const CURATED_MULTI_RELEASE_FIXTURE = `# Changelog

## [v0.1.20](https://github.com/Dr1mH4X/FlSpeak/compare/v0.1.19...v0.1.20) (2026-12-10): 屏幕共享音频与桌面端托盘后台运行

桌面端新增屏幕共享音频与无头托盘驻留能力。

### 升级注意

* 首次开启系统音频共享需重新授予屏幕录制权限。

### 新增

* 支持跨平台屏幕共享立体声音频。

### 贡献者

* @Dr1mH4X

### Commits

#### 新增

* **stream:** add cross-platform screen-share audio passthrough ([3c9d3f5](https://github.com/Dr1mH4X/FlSpeak/commit/3c9d3f56f674011ef4faea16fd53da97773418e7))

## [v0.1.0](https://github.com/Dr1mH4X/FlSpeak/releases/tag/v0.1.0) (2026-10-31): 首个正式版本发布

FlSpeak 的首个正式版本，提供开源&跨平台的 TeamSpeak 客户端体验。

### 新增

* 支持 TeamSpeak 服务器连接与语音通话。

### 贡献者

* @Dr1mH4X
* @ZeroBlock0

### Commits

#### 新增

* **audio:** add dual-thread cpal engine ([13a2773](https://github.com/Dr1mH4X/FlSpeak/commit/13a27739988776655))
`;

test('bilingual translations and curated changelog satisfy brand and parsing invariants', () => {
  assert.equal(translations.zh.appTitle, 'FlSpeak');
  assert.equal(translations.en.appTitle, 'FlSpeak');
  assert.equal(
    translations.en.heroLede,
    'Yet another teamspeak client, multi-platform and open-source.'
  );
  assert.equal(
    translations.zh.heroLede,
    '另一个多平台、开源的 TeamSpeak 客户端。'
  );
  assert.equal(
    formatTranslation('en', 'ctaDownloadFor', { platform: 'macOS' }),
    'Download for macOS'
  );

  const parsedFixture = parseChangelogMarkdown(CURATED_MULTI_RELEASE_FIXTURE);
  assert.equal(parsedFixture.length, 2);
  assert.equal(parsedFixture[0].version, 'v0.1.20');
  assert.equal(parsedFixture[0].sections[0].category, 'breaking');

  const fixtureV010 = parsedFixture.find((v) => v.version === 'v0.1.0');
  assert.ok(fixtureV010);
  assert.equal(fixtureV010.year, '2026');
  assert.equal(fixtureV010.title, '首个正式版本发布');
  assert.ok(fixtureV010.summary?.includes('FlSpeak 的首个正式版本'));
  assert.deepEqual(fixtureV010.contributors, ['@Dr1mH4X', '@ZeroBlock0']);
  assert.ok(fixtureV010.rawSections && fixtureV010.rawSections.length > 0);

  const syncedChangelogPath = resolve(__dirname, '../../public/CHANGELOG.md');
  if (existsSync(syncedChangelogPath)) {
    const syncedMarkdown = readFileSync(syncedChangelogPath, 'utf8');
    const parsedReal = parseChangelogMarkdown(syncedMarkdown);
    assert.ok(
      parsedReal.length >= 1,
      `Expected at least 1 version release node, got ${parsedReal.length}`
    );
    const v010 = parsedReal.find((v) => v.version === 'v0.1.0');
    assert.ok(v010, 'Expected v0.1.0 release node in synced CHANGELOG.md');
    assert.equal(v010.year, '2026');
    assert.ok(v010.title?.startsWith('首个正式版本发布'));
    assert.ok(v010.summary?.includes('FlSpeak 的首个正式版本'));
    assert.deepEqual(v010.contributors, ['@Dr1mH4X', '@ZeroBlock0']);
    assert.ok(
      v010.rawSections && v010.rawSections.length > 0,
      'Expected rawSections commits to be present'
    );
  }
});

test('parseHashRoute accurately routes home, changelog, and deep version anchors', () => {
  assert.deepEqual(parseHashRoute(''), {
    view: 'home',
    targetVersion: null,
    anchor: null,
  });
  assert.deepEqual(parseHashRoute('#/'), {
    view: 'home',
    targetVersion: null,
    anchor: null,
  });
  assert.deepEqual(parseHashRoute('#features'), {
    view: 'home',
    targetVersion: null,
    anchor: 'features',
  });
  assert.deepEqual(parseHashRoute('#main-content'), {
    view: 'home',
    targetVersion: null,
    anchor: 'main-content',
  });
  assert.deepEqual(parseHashRoute('#/changelog'), {
    view: 'changelog',
    targetVersion: null,
    anchor: null,
  });
  assert.deepEqual(parseHashRoute('#changelog'), {
    view: 'changelog',
    targetVersion: null,
    anchor: null,
  });
  assert.deepEqual(parseHashRoute('#/changelog?v=v0.1.0'), {
    view: 'changelog',
    targetVersion: 'v0.1.0',
    anchor: null,
  });
  assert.deepEqual(parseHashRoute('#/changelog/v0.1.0'), {
    view: 'changelog',
    targetVersion: 'v0.1.0',
    anchor: null,
  });
  assert.deepEqual(parseHashRoute('#v0.1.0'), {
    view: 'changelog',
    targetVersion: 'v0.1.0',
    anchor: null,
  });
  assert.deepEqual(parseHashRoute('#main@3a1d37c'), {
    view: 'changelog',
    targetVersion: 'main@3a1d37c',
    anchor: null,
  });
});

test('filterChangelogVersions searches title, summary, and rawSections', () => {
  const versions = parseChangelogMarkdown(CURATED_MULTI_RELEASE_FIXTURE);

  const resTitle = filterChangelogVersions(versions, '首个正式版本');
  assert.equal(resTitle.matchedVersionsCount, 1);
  assert.equal(resTitle.versions[0].version, 'v0.1.0');

  const resSummary = filterChangelogVersions(versions, '无头托盘驻留');
  assert.equal(resSummary.matchedVersionsCount, 1);
  assert.equal(resSummary.versions[0].version, 'v0.1.20');

  const resRawCommit = filterChangelogVersions(versions, 'cpal');
  assert.equal(resRawCommit.matchedVersionsCount, 1);
  assert.equal(resRawCommit.versions[0].version, 'v0.1.0');

  const resCrossPlatform = filterChangelogVersions(versions, '跨平台');
  assert.equal(resCrossPlatform.matchedVersionsCount, 2);

  const syncedChangelogPath = resolve(__dirname, '../../public/CHANGELOG.md');
  if (existsSync(syncedChangelogPath)) {
    const syncedVersions = parseChangelogMarkdown(
      readFileSync(syncedChangelogPath, 'utf8')
    );
    const syncedTitle = filterChangelogVersions(syncedVersions, '首个正式版本');
    assert.ok(syncedTitle.versions.some((v) => v.version === 'v0.1.0'));

    const syncedSummary = filterChangelogVersions(syncedVersions, '跨平台');
    assert.ok(syncedSummary.matchedVersionsCount >= 1);
    assert.ok(syncedSummary.versions.some((v) => v.version === 'v0.1.0'));
  }
});
