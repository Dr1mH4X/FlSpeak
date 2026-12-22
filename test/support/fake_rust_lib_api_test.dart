import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_rust_lib_api.dart';

class _CustomVersionApi extends FakeRustLibApi {
  _CustomVersionApi(this.version);

  final String version;

  @override
  String crateApiUpdateAppVersion() => version;
}

void main() {
  test('flutter_test_config installs FakeRustLibApi without marking native Rust initialized', () {
    expect(RustLib.isInitialized, isTrue);
    expect(RustLib.isNativeInitialized, isFalse);
    expect(isRustLibInitialized, isFalse);
  });

  test('default FakeRustLibApi mirrors the synchronous Rust FFI contract boundaries', () {
    expect(maxAvatarBytes(), 1048576);
    expect(maxChatImageBytes(), 20971520);
    expect(maxCloudChatImageBytes(), 5242880);
    expect(historyLimit(), 500);
    expect(defaultMaxStreamViewers(), 0);

    // Bel (0x07) is not escaped by TeamSpeak ServerQuery; space and UTF-8 bytes follow wire length.
    expect(tsEscapedLen(text: 'a b\x07'), 5);
    expect(tsEscapedLen(text: 'a/b|c'), 7);
    expect(tsEscapedLen(text: '\x08\x0b\x0c\n\r\t\\'), 14);
    expect(tsEscapedLen(text: 'é'), 2);
    expect(tsEscapedLen(text: '€'), 3);
    expect(tsEscapedLen(text: '😀'), 4);

    // 9150-byte command line budget minus 160-byte fixed overhead leaves 8990 escaped bytes.
    final maxEscaped = '${'a' * 8986}\r\n';
    expect(tsEscapedLen(text: maxEscaped), 8990);
    expect(streamOfferFitsCommand(sdp: maxEscaped), isTrue);

    final oversized = '${'a' * 8987}\r\n';
    expect(tsEscapedLen(text: oversized), 8991);
    expect(streamOfferFitsCommand(sdp: oversized), isFalse);

    expect(streamOfferFitsCommand(sdp: ' ' * 4495), isTrue);
    expect(streamOfferFitsCommand(sdp: ' ' * 4496), isFalse);
  });

  test('un-overridden FFI methods fail fast with UnimplementedError', () {
    expect(appVersion, throwsA(isA<UnimplementedError>()));
    expect(hasPersistentSession, throwsA(isA<UnimplementedError>()));
    expect(
      () => initSettings(storePath: '/tmp/unused.json'),
      throwsA(isA<UnimplementedError>()),
    );
    expect(
      () => fetchImage(
        url: 'https://example.com/a.png',
        allowUntrustedNetwork: false,
        bypassNegativeCache: false,
      ),
      throwsA(isA<UnimplementedError>()),
    );
  });

  group('overrideRustLibApi scoping', () {
    test(
      'replaces the active mock for the current test and restores on tear-down',
      () {
        overrideRustLibApi(_CustomVersionApi('9.9.9'));
        expect(appVersion(), '9.9.9');
        expect(isRustLibInitialized, isFalse);
        // Synchronous contract methods remain inherited from FakeRustLibApi.
        expect(historyLimit(), 500);
      },
    );

    test('previous test override does not leak into subsequent tests', () {
      expect(appVersion, throwsA(isA<UnimplementedError>()));
    });

    test('supports nested overrides inside a single test', () {
      overrideRustLibApi(_CustomVersionApi('1.0.0'));
      expect(appVersion(), '1.0.0');

      overrideRustLibApi(_CustomVersionApi('2.0.0'));
      expect(appVersion(), '2.0.0');
    });

    test('restores default mock cleanly after nested overrides', () {
      expect(appVersion, throwsA(isA<UnimplementedError>()));
    });
  });
}
