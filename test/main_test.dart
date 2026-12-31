import 'package:flutter/painting.dart' show ImageCache;
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/main.dart'
    show
        configureDesktopImageCache,
        desktopImageCacheMaxBytes,
        desktopImageCacheMaxEntries;

void main() {
  group('configureDesktopImageCache', () {
    test('sets 32 MiB and 200 entry caps on desktop platforms', () {
      final cache = ImageCache();
      configureDesktopImageCache(imageCache: cache, isDesktop: true);

      expect(desktopImageCacheMaxBytes, 32 * 1024 * 1024);
      expect(desktopImageCacheMaxEntries, 200);
      expect(cache.maximumSizeBytes, desktopImageCacheMaxBytes);
      expect(cache.maximumSize, desktopImageCacheMaxEntries);
    });

    test('leaves imageCache limits untouched on non-desktop platforms', () {
      final cache = ImageCache()
        ..maximumSizeBytes = 64 * 1024 * 1024
        ..maximumSize = 512;

      configureDesktopImageCache(imageCache: cache, isDesktop: false);

      expect(cache.maximumSizeBytes, 64 * 1024 * 1024);
      expect(cache.maximumSize, 512);
    });
  });
}
