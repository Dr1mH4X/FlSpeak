import 'package:flspeak/core/stream_quality_stats.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

List<StatsReport> _transportReports(double timestampUs) => [
  StatsReport('transport-1', 'transport', timestampUs, {
    'selectedCandidatePairId': 'pair-1',
  }),
  StatsReport('pair-1', 'candidate-pair', timestampUs, {
    'localCandidateId': 'local-1',
    'remoteCandidateId': 'remote-1',
    'currentRoundTripTime': 0.0024,
    'availableOutgoingBitrate': 2500000,
    'nominated': true,
    'state': 'succeeded',
  }),
  StatsReport('local-1', 'local-candidate', timestampUs, {
    'candidateType': 'host',
    'address': '192.168.1.10',
    'port': 50000,
  }),
  StatsReport('remote-1', 'remote-candidate', timestampUs, {
    'candidateType': 'host',
    'address': '192.168.1.20',
    'port': 50001,
  }),
  StatsReport('codec-h264', 'codec', timestampUs, {'mimeType': 'video/H264'}),
];

StatsReport _inbound(double timestampUs, Map<String, dynamic> values) =>
    StatsReport('in-video', 'inbound-rtp', timestampUs, {
      'kind': 'video',
      'codecId': 'codec-h264',
      ...values,
    });

StatsReport _outbound(double timestampUs, Map<String, dynamic> values) =>
    StatsReport('out-video', 'outbound-rtp', timestampUs, {
      'kind': 'video',
      'codecId': 'codec-h264',
      ...values,
    });

void main() {
  group('parseViewerDiagnostics', () {
    test('reports transport, decoder, and lifetime averages on the first checkpoint', () {
      final result = parseViewerDiagnostics([
        ..._transportReports(2000000),
        _inbound(2000000, {
          'decoderImplementation': 'VideoToolbox',
          'powerEfficientDecoder': true,
          'frameWidth': 1920,
          'frameHeight': 1080,
          'framesPerSecond': 29.8,
          'jitterBufferDelay': 4.5,
          'jitterBufferTargetDelay': 3.0,
          'jitterBufferMinimumDelay': 1.0,
          'jitterBufferEmittedCount': 50,
          'totalDecodeTime': 0.25,
          'totalProcessingDelay': 5.0,
          'framesDecoded': 50,
          'framesReceived': 52,
          'keyFramesDecoded': 1,
          'pliCount': 0,
          'jitter': 0.004,
          'bytesReceived': 500000,
        }),
      ]);

      final fields = result.fields;
      expect(fields['local_candidate_type'], 'host');
      expect(fields['remote_candidate_type'], 'host');
      expect(fields['rtt_ms'], 2.4);
      expect(fields['codec'], 'H264');
      expect(fields['decoder'], 'VideoToolbox');
      expect(fields['power_efficient_decoder'], isTrue);
      expect(fields['width'], 1920);
      expect(fields['height'], 1080);
      expect(fields['fps'], 29.8);
      expect(fields['jitter_buffer_ms'], 90.0);
      expect(fields['jitter_buffer_target_ms'], 60.0);
      expect(fields['jitter_buffer_minimum_ms'], 20.0);
      expect(fields['decode_ms'], 5.0);
      expect(fields['processing_ms'], 100.0);
      expect(fields['network_jitter_ms'], 4.0);
      expect(fields['frames_received'], 52);
      expect(fields['key_frames_decoded'], 1);
      expect(fields['pli_sent'], 0);
      expect(fields.containsKey('bitrate_kbps'), isFalse);
      expect(result.sample, isNotNull);
    });

    test(
      'reports interval averages and bitrate relative to the previous sample',
      () {
        final first = parseViewerDiagnostics([
          _inbound(2000000, {
            'jitterBufferDelay': 4.5,
            'jitterBufferEmittedCount': 50,
            'totalDecodeTime': 0.25,
            'framesDecoded': 50,
            'bytesReceived': 500000,
          }),
        ]);
        final second = parseViewerDiagnostics([
          _inbound(5000000, {
            'jitterBufferDelay': 6.3,
            'jitterBufferEmittedCount': 140,
            'totalDecodeTime': 0.52,
            'framesDecoded': 140,
            'bytesReceived': 1250000,
          }),
        ], previous: first.sample);

        expect(second.fields['jitter_buffer_ms'], 20.0);
        expect(second.fields['decode_ms'], 3.0);
        expect(second.fields['bitrate_kbps'], 2000.0);
      },
    );

    test('never exposes candidate addresses or ports', () {
      final fields = parseViewerDiagnostics(_transportReports(2000000)).fields;
      final rendered = fields.values.join(' ');
      expect(rendered, isNot(contains('192.168.')));
      expect(fields.keys, isNot(contains('address')));
      expect(fields.keys, isNot(contains('port')));
    });

    test('returns empty fields without stats', () {
      final result = parseViewerDiagnostics(const []);
      expect(result.fields, isEmpty);
      expect(result.sample, isNull);
    });
  });

  group('parsePublisherDiagnostics', () {
    test('reports encoder, bandwidth estimate, and keyframe feedback', () {
      final result = parsePublisherDiagnostics([
        ..._transportReports(2000000),
        _outbound(2000000, {
          'encoderImplementation': 'VideoToolbox',
          'powerEfficientEncoder': 1,
          'frameWidth': 413,
          'frameHeight': 269,
          'framesPerSecond': 29.0,
          'totalEncodeTime': 0.3,
          'framesEncoded': 60,
          'framesSent': 58,
          'keyFramesEncoded': 3,
          'hugeFramesSent': 1,
          'pliCount': 2,
          'firCount': 0,
          'nackCount': 4,
          'targetBitrate': 300000,
          'totalPacketSendDelay': 1.2,
          'packetsSent': 400,
          'qualityLimitationReason': 'bandwidth',
          'qualityLimitationResolutionChanges': 2,
        }),
      ]);

      final fields = result.fields;
      expect(fields['codec'], 'H264');
      expect(fields['encoder'], 'VideoToolbox');
      expect(fields['power_efficient_encoder'], isTrue);
      expect(fields['available_outgoing_kbps'], 2500.0);
      expect(fields['target_kbps'], 300.0);
      expect(fields['encode_ms'], 5.0);
      expect(fields['packet_send_delay_ms'], 3.0);
      expect(fields['frames_encoded'], 60);
      expect(fields['frames_sent'], 58);
      expect(fields['key_frames_encoded'], 3);
      expect(fields['huge_frames_sent'], 1);
      expect(fields['pli_received'], 2);
      expect(fields['fir_received'], 0);
      expect(fields['nack_received'], 4);
      expect(fields['quality_limitation'], 'bandwidth');
      expect(fields['quality_limitation_resolution_changes'], 2);
    });

    test('reports interval pacing delay and send bitrate relative to the previous sample', () {
      final first = parsePublisherDiagnostics([
        _outbound(2000000, {
          'totalPacketSendDelay': 1.2,
          'packetsSent': 400,
          'bytesSent': 250000,
        }),
      ]);
      final second = parsePublisherDiagnostics([
        _outbound(4000000, {
          'totalPacketSendDelay': 1.6,
          'packetsSent': 800,
          'bytesSent': 1000000,
        }),
      ], previous: first.sample);

      expect(second.fields['packet_send_delay_ms'], 1.0);
      expect(second.fields['bitrate_kbps'], 3000.0);
    });

    test('returns empty fields without stats', () {
      final result = parsePublisherDiagnostics(const []);
      expect(result.fields, isEmpty);
      expect(result.sample, isNull);
    });
  });
}
