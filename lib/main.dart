import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import 'app.dart';
import 'core/identity/identity.dart';
import 'core/logging/logger.dart';
import 'core/models.dart';
import 'core/platform/android_app_lifecycle.dart';
import 'core/platform/android_dns_sync.dart';
import 'core/platform/desktop_tray.dart';
import 'core/platform/desktop_window.dart';
import 'core/preferences.dart';
import 'core/providers.dart';
import 'core/session_bootstrap.dart';
import 'core/stream_viewer.dart';

/// 桌面端解码图像内存缓存字节上限（32 MiB）。
const int desktopImageCacheMaxBytes = 32 * 1024 * 1024;

/// 桌面端解码图像内存缓存条目上限。
const int desktopImageCacheMaxEntries = 200;

/// 收紧桌面端 `PaintingBinding.instance.imageCache` 上限，移动端保留框架默认值。
void configureDesktopImageCache({ImageCache? imageCache, bool? isDesktop}) {
  if (!(isDesktop ?? isDesktopWindowPlatform())) {
    return;
  }
  final cache = imageCache ?? PaintingBinding.instance.imageCache;
  cache.maximumSizeBytes = desktopImageCacheMaxBytes;
  cache.maximumSize = desktopImageCacheMaxEntries;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  configureDesktopImageCache();
  WindowChrome.attach();
  if (isDesktopWindowPlatform()) {
    unawaited(WindowChrome.setMinimumSize(desktopMinWindowSize));
  }
  if (isAndroidPlatform()) {
    unawaited(ensureWebRtcInitialized().catchError((Object _) {}));
    // Android 15 起系统强制 edge-to-edge；旧版本也统一成同一套 inset 行为，
    // 页面里的 SafeArea 才能在所有版本上对齐。
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
  await RustLib.init();

  final storePath = await resolveStorePath();
  final cacheDir = await resolveCacheDir(storePath);
  final preferencesPath = PreferencesStore.pathFor(storePath);
  initSettings(storePath: preferencesPath, cacheDir: cacheDir);
  final logDir = logDirectoryFor(storePath);
  final logging = await initLoggingPipeline(overrideLogDir: logDir);
  await AndroidDnsSync.initialize();
  final version = resolveDisplayVersion();
  final versionLabel = version.startsWith('v') ? version : 'v$version';
  logInfo(
    'FlSpeak $versionLabel started',
    target: 'app',
    fields: {'version': version},
  );

  final isDesktop = isDesktopTrayPlatform();
  final reattached = isDesktop && hasPersistentSession();
  final session = isDesktop
      ? CoreSession.attachOrInit(storePath: storePath)
      : CoreSession(storePath: storePath);
  final preferences = await PreferencesStore.load(
    preferencesPath,
    cacheDir: cacheDir,
    initializeSettings: false,
  );
  final initialSelfAvatarFuture = _loadInitialSelfAvatar(session);
  if (reattached) {
    setFrontendLogLevel(preferences.current.logLevel.talkerLevel);
    unawaited(
      syncLogLevel(
        preferences.current.logLevel.talkerLevel,
        rustLevelId: preferences.current.logLevel.id,
      ),
    );
  } else {
    await syncLogLevel(
      preferences.current.logLevel.talkerLevel,
      rustLevelId: preferences.current.logLevel.id,
    );
    await _preloadBuiltinSoundCues(session);
  }
  final bootstrap = await SessionBootstrap.capture(
    session,
    reattached: reattached,
  );
  if (!reattached) {
    logInfo(
      'cold start with a fresh session',
      target: 'app',
      fields: <String, dynamic>{'desktop': isDesktop},
    );
  }

  runApp(
    ProviderScope(
      overrides: [
        coreSessionProvider.overrideWithValue(session),
        preferencesStoreProvider.overrideWithValue(preferences),
        identityAvatarInitialLoadProvider.overrideWithValue(
          initialSelfAvatarFuture,
        ),
        storePathProvider.overrideWithValue(storePath),
        cacheDirProvider.overrideWithValue(cacheDir),
        loggingFailureProvider.overrideWithValue(logging.error),
        sessionBootstrapProvider.overrideWithValue(bootstrap),
      ],
      child: const TsClientApp(),
    ),
  );
  if (isDesktopWindowPlatform()) {
    unawaited(WindowChrome.notifyAppReady());
  }
}

Future<void> _preloadBuiltinSoundCues(CoreSession session) async {
  try {
    final assets = <CoreBuiltinSoundCueAsset>[];
    for (final cue in SoundCueKind.values) {
      final data = await rootBundle.load(cue.assetPath);
      assets.add(
        CoreBuiltinSoundCueAsset(
          cueId: cue.id,
          bytes: data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          ),
        ),
      );
    }
    await session.registerBuiltinSoundCues(assets: assets);
  } on Object catch (error) {
    logWarn(
      'failed to preload built-in sound cues',
      target: 'app',
      error: error,
    );
  }
}

Future<Uint8List?> _loadInitialSelfAvatar(CoreSession session) async {
  try {
    return await session.loadSelfAvatarSnapshot();
  } on Object catch (error) {
    logWarn(
      'failed to preload the self avatar snapshot',
      target: 'app',
      error: error,
    );
    return null;
  }
}
