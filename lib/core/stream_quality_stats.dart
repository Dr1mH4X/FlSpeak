import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Real-time inbound video quality metrics displayed in the viewer stats HUD.
@immutable
class StreamQualityStats {
  const StreamQualityStats({
    this.width,
    this.height,
    this.fps,
    this.bitrateKbps,
    this.packetLossPercent,
    this.codec,
  });

  final int? width;
  final int? height;
  final double? fps;
  final double? bitrateKbps;
  final double? packetLossPercent;
  final String? codec;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StreamQualityStats &&
          width == other.width &&
          height == other.height &&
          fps == other.fps &&
          bitrateKbps == other.bitrateKbps &&
          packetLossPercent == other.packetLossPercent &&
          codec == other.codec;

  @override
  int get hashCode =>
      Object.hash(width, height, fps, bitrateKbps, packetLossPercent, codec);
}

/// Previous inbound video counters used to derive instantaneous bitrate and loss.
@immutable
class InboundVideoSample {
  const InboundVideoSample({
    required this.timestampUs,
    required this.bytesReceived,
    required this.packetsReceived,
    required this.packetsLost,
  });

  final double timestampUs;
  final int bytesReceived;
  final int packetsReceived;
  final int packetsLost;
}

/// flutter_webrtc native platforms (Darwin, Android, Windows, Linux) fill
/// `StatsReport.timestamp` from libwebrtc `timestamp_us`, i.e. microseconds.
double _statsIntervalSeconds(double fromUs, double toUs) =>
    (toUs - fromUs) / Duration.microsecondsPerSecond;

int? _statInt(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.round();
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

double? _statDouble(Object? raw) {
  if (raw is num) return raw.toDouble();
  if (raw is String) return double.tryParse(raw.trim());
  return null;
}

/// Extracts inbound video resolution, FPS, bitrate, packet loss, and codec
/// from WebRTC `getStats()` reports.
({StreamQualityStats stats, InboundVideoSample? sample}) parseInboundVideoStats(
  List<StatsReport> reports, {
  InboundVideoSample? previous,
  int? fallbackWidth,
  int? fallbackHeight,
}) {
  final codecsById = <String, String>{};
  StatsReport? videoInbound;

  for (final report in reports) {
    final type = report.type.toLowerCase();
    if (type == 'codec') {
      final mime = report.values['mimeType']?.toString().trim() ?? '';
      if (mime.isNotEmpty) {
        final slash = mime.indexOf('/');
        final shortName = slash >= 0 ? mime.substring(slash + 1) : mime;
        if (shortName.isNotEmpty) {
          codecsById[report.id] = shortName.toUpperCase();
        }
      }
      continue;
    }
    if (type == 'inbound-rtp') {
      final kind = (report.values['kind'] ?? report.values['mediaType'] ?? '')
          .toString()
          .toLowerCase();
      if (kind == 'video') {
        videoInbound = report;
      }
    }
  }

  if (videoInbound == null) {
    return (
      stats: StreamQualityStats(
        width: fallbackWidth != null && fallbackWidth > 0
            ? fallbackWidth
            : null,
        height: fallbackHeight != null && fallbackHeight > 0
            ? fallbackHeight
            : null,
      ),
      sample: previous,
    );
  }

  final values = videoInbound.values;
  final rawWidth = _statInt(values['frameWidth']);
  final rawHeight = _statInt(values['frameHeight']);
  final width = rawWidth != null && rawWidth > 0
      ? rawWidth
      : (fallbackWidth != null && fallbackWidth > 0 ? fallbackWidth : null);
  final height = rawHeight != null && rawHeight > 0
      ? rawHeight
      : (fallbackHeight != null && fallbackHeight > 0 ? fallbackHeight : null);
  final fps = _statDouble(values['framesPerSecond']);

  final codecId = values['codecId']?.toString();
  final codec =
      (codecId != null ? codecsById[codecId] : null) ??
      _normalizeCodecLabel(values['decoderImplementation']?.toString());

  final bytesReceived = _statInt(values['bytesReceived']);
  final packetsReceived = _statInt(values['packetsReceived']);
  final packetsLost = _statInt(values['packetsLost']);
  final timestampUs = videoInbound.timestamp;

  double? bitrateKbps;
  double? packetLossPercent;
  InboundVideoSample? nextSample = previous;

  if (bytesReceived != null && packetsReceived != null && packetsLost != null) {
    nextSample = InboundVideoSample(
      timestampUs: timestampUs,
      bytesReceived: bytesReceived,
      packetsReceived: packetsReceived,
      packetsLost: packetsLost,
    );
    if (previous != null && timestampUs > previous.timestampUs) {
      final deltaSec = _statsIntervalSeconds(previous.timestampUs, timestampUs);
      if (deltaSec > 0) {
        final deltaBytes = bytesReceived - previous.bytesReceived;
        if (deltaBytes >= 0) {
          bitrateKbps = (deltaBytes * 8.0) / deltaSec / 1000.0;
        }
      }
      final deltaRecv = packetsReceived - previous.packetsReceived;
      final deltaLost = packetsLost - previous.packetsLost;
      if (deltaRecv >= 0 && deltaLost >= 0 && (deltaRecv + deltaLost) > 0) {
        packetLossPercent = (deltaLost * 100.0) / (deltaRecv + deltaLost);
      }
    }
    if (packetLossPercent == null &&
        packetsReceived >= 0 &&
        packetsLost >= 0 &&
        (packetsReceived + packetsLost) > 0) {
      packetLossPercent =
          (packetsLost * 100.0) / (packetsReceived + packetsLost);
    }
  }

  return (
    stats: StreamQualityStats(
      width: width,
      height: height,
      fps: fps,
      bitrateKbps: bitrateKbps,
      packetLossPercent: packetLossPercent,
      codec: codec,
    ),
    sample: nextSample,
  );
}

String? _normalizeCodecLabel(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final upper = trimmed.toUpperCase();
  if (upper.contains('AV1')) return 'AV1';
  if (upper.contains('VP9')) return 'VP9';
  if (upper.contains('VP8')) return 'VP8';
  if (upper.contains('H265') || upper.contains('HEVC')) return 'H265';
  if (upper.contains('H264') || upper.contains('AVC')) return 'H264';
  return null;
}

/// Offsets after ICE connects at which debug builds log one WebRTC diagnostics
/// snapshot: startup, bandwidth ramp-up, and steady state.
const webRtcDiagnosticsCheckpoints = <Duration>[
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 10),
];

/// Cumulative counters captured at one diagnostics checkpoint so the next
/// checkpoint can report per-interval averages instead of lifetime averages.
@immutable
class WebRtcDiagnosticsSample {
  const WebRtcDiagnosticsSample({
    required this.timestampUs,
    required this.counters,
  });

  final double timestampUs;
  final Map<String, double> counters;
}

/// Sanitized diagnostics fields plus the sample to pass to the next checkpoint.
typedef WebRtcDiagnostics = ({
  Map<String, dynamic> fields,
  WebRtcDiagnosticsSample? sample,
});

const _viewerCounterKeys = <String>[
  'jitterBufferDelay',
  'jitterBufferTargetDelay',
  'jitterBufferMinimumDelay',
  'jitterBufferEmittedCount',
  'totalDecodeTime',
  'totalProcessingDelay',
  'framesDecoded',
  'bytesReceived',
];

const _publisherCounterKeys = <String>[
  'totalEncodeTime',
  'framesEncoded',
  'totalPacketSendDelay',
  'packetsSent',
  'bytesSent',
];

double? _round1(double? value) =>
    value != null && value.isFinite ? (value * 10).roundToDouble() / 10 : null;

bool? _statBool(Object? raw) {
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  if (raw is String) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') return true;
    if (normalized == 'false' || normalized == '0') return false;
  }
  return null;
}

Map<String, String> _extractCodecNames(List<StatsReport> reports) {
  final codecs = <String, String>{};
  for (final report in reports) {
    if (report.type.toLowerCase() != 'codec') continue;
    final mime = report.values['mimeType']?.toString().trim() ?? '';
    if (mime.isEmpty) continue;
    final slash = mime.indexOf('/');
    final shortName = slash >= 0 ? mime.substring(slash + 1) : mime;
    if (shortName.isNotEmpty) {
      codecs[report.id] = shortName.toUpperCase();
    }
  }
  return codecs;
}

StatsReport? _findVideoRtp(List<StatsReport> reports, String rtpType) {
  for (final report in reports) {
    if (report.type.toLowerCase() != rtpType) continue;
    final kind = (report.values['kind'] ?? report.values['mediaType'] ?? '')
        .toString()
        .toLowerCase();
    if (kind == 'video') return report;
  }
  return null;
}

({
  String? localType,
  String? remoteType,
  double? rttMs,
  double? availableOutgoingKbps,
})
_extractSelectedCandidatePair(List<StatsReport> reports) {
  String? selectedPairId;
  final pairsById = <String, StatsReport>{};
  final localCandidates = <String, String>{};
  final remoteCandidates = <String, String>{};

  for (final report in reports) {
    final type = report.type.toLowerCase();
    if (type == 'transport') {
      final pairId = report.values['selectedCandidatePairId']?.toString();
      if (pairId != null && pairId.isNotEmpty) {
        selectedPairId = pairId;
      }
    } else if (type == 'candidate-pair') {
      pairsById[report.id] = report;
    } else if (type == 'local-candidate') {
      final candType = report.values['candidateType']?.toString();
      if (candType != null && candType.isNotEmpty) {
        localCandidates[report.id] = candType;
      }
    } else if (type == 'remote-candidate') {
      final candType = report.values['candidateType']?.toString();
      if (candType != null && candType.isNotEmpty) {
        remoteCandidates[report.id] = candType;
      }
    }
  }

  StatsReport? selected = selectedPairId != null
      ? pairsById[selectedPairId]
      : null;
  if (selected == null) {
    for (final pair in pairsById.values) {
      if (pair.values['selected'] == true) {
        selected = pair;
        break;
      }
    }
  }
  if (selected == null) {
    for (final pair in pairsById.values) {
      final state = pair.values['state']?.toString().toLowerCase();
      if (pair.values['nominated'] == true && state == 'succeeded') {
        selected = pair;
        break;
      }
    }
  }
  if (selected == null) {
    return (
      localType: null,
      remoteType: null,
      rttMs: null,
      availableOutgoingKbps: null,
    );
  }
  final localId = selected.values['localCandidateId']?.toString();
  final remoteId = selected.values['remoteCandidateId']?.toString();
  final rttSec = _statDouble(selected.values['currentRoundTripTime']);
  final outgoingBps = _statDouble(selected.values['availableOutgoingBitrate']);
  return (
    localType: localId != null ? localCandidates[localId] : null,
    remoteType: remoteId != null ? remoteCandidates[remoteId] : null,
    rttMs: rttSec != null ? _round1(rttSec * 1000.0) : null,
    availableOutgoingKbps: outgoingBps != null
        ? _round1(outgoingBps / 1000.0)
        : null,
  );
}

Map<String, dynamic> _transportFields(List<StatsReport> reports) {
  final pair = _extractSelectedCandidatePair(reports);
  return <String, dynamic>{
    'local_candidate_type': ?pair.localType,
    'remote_candidate_type': ?pair.remoteType,
    'rtt_ms': ?pair.rttMs,
    'available_outgoing_kbps': ?pair.availableOutgoingKbps,
  };
}

WebRtcDiagnosticsSample _captureSample(
  StatsReport report,
  List<String> counterKeys,
) {
  final counters = <String, double>{};
  for (final key in counterKeys) {
    final value = _statDouble(report.values[key]);
    if (value != null) counters[key] = value;
  }
  return WebRtcDiagnosticsSample(
    timestampUs: report.timestamp,
    counters: counters,
  );
}

/// Average of `numeratorKey / denominatorKey` in milliseconds over the
/// interval since [previous], or since the stream started without one.
double? _intervalAverageMs(
  WebRtcDiagnosticsSample current,
  WebRtcDiagnosticsSample? previous,
  String numeratorKey,
  String denominatorKey,
) {
  final numerator = current.counters[numeratorKey];
  final denominator = current.counters[denominatorKey];
  if (numerator == null || denominator == null) return null;
  final deltaNumerator = numerator - (previous?.counters[numeratorKey] ?? 0.0);
  final deltaDenominator =
      denominator - (previous?.counters[denominatorKey] ?? 0.0);
  if (deltaDenominator <= 0 || deltaNumerator < 0) return null;
  return _round1(deltaNumerator / deltaDenominator * 1000.0);
}

/// Bitrate in kbps over the interval since [previous]; null on the first
/// checkpoint because the stream start time is not part of the stats.
double? _intervalBitrateKbps(
  WebRtcDiagnosticsSample current,
  WebRtcDiagnosticsSample? previous,
  String bytesKey,
) {
  final bytes = current.counters[bytesKey];
  final previousBytes = previous?.counters[bytesKey];
  if (previous == null || bytes == null || previousBytes == null) return null;
  final deltaSec = _statsIntervalSeconds(
    previous.timestampUs,
    current.timestampUs,
  );
  final deltaBytes = bytes - previousBytes;
  if (deltaSec <= 0 || deltaBytes < 0) return null;
  return _round1(deltaBytes * 8.0 / deltaSec / 1000.0);
}

void _putInt(Map<String, dynamic> fields, String key, Object? raw) {
  final value = _statInt(raw);
  if (value != null) fields[key] = value;
}

void _putFrameShape(Map<String, dynamic> fields, Map<dynamic, dynamic> values) {
  final width = _statInt(values['frameWidth']);
  final height = _statInt(values['frameHeight']);
  final fps = _round1(_statDouble(values['framesPerSecond']));
  if (width != null && width > 0) fields['width'] = width;
  if (height != null && height > 0) fields['height'] = height;
  if (fps != null) fields['fps'] = fps;
}

/// Extracts sanitized debug-only WebRTC viewer transport, jitter buffer, and
/// decode diagnostics (no IP addresses or ports). Interval averages cover the
/// span since [previous].
WebRtcDiagnostics parseViewerDiagnostics(
  List<StatsReport> reports, {
  WebRtcDiagnosticsSample? previous,
}) {
  final fields = _transportFields(reports);
  final inbound = _findVideoRtp(reports, 'inbound-rtp');
  if (inbound == null) return (fields: fields, sample: previous);

  final values = inbound.values;
  final codecId = values['codecId']?.toString();
  final decoder = values['decoderImplementation']?.toString().trim();
  final codec =
      (codecId != null ? _extractCodecNames(reports)[codecId] : null) ??
      _normalizeCodecLabel(decoder);
  if (codec != null) fields['codec'] = codec;
  if (decoder != null && decoder.isNotEmpty) fields['decoder'] = decoder;
  final powerEfficient = _statBool(values['powerEfficientDecoder']);
  if (powerEfficient != null) {
    fields['power_efficient_decoder'] = powerEfficient;
  }
  _putFrameShape(fields, values);

  final sample = _captureSample(inbound, _viewerCounterKeys);
  final intervalMetrics = <String, double?>{
    'bitrate_kbps': _intervalBitrateKbps(sample, previous, 'bytesReceived'),
    'jitter_buffer_ms': _intervalAverageMs(
      sample,
      previous,
      'jitterBufferDelay',
      'jitterBufferEmittedCount',
    ),
    'jitter_buffer_target_ms': _intervalAverageMs(
      sample,
      previous,
      'jitterBufferTargetDelay',
      'jitterBufferEmittedCount',
    ),
    'jitter_buffer_minimum_ms': _intervalAverageMs(
      sample,
      previous,
      'jitterBufferMinimumDelay',
      'jitterBufferEmittedCount',
    ),
    'decode_ms': _intervalAverageMs(
      sample,
      previous,
      'totalDecodeTime',
      'framesDecoded',
    ),
    'processing_ms': _intervalAverageMs(
      sample,
      previous,
      'totalProcessingDelay',
      'framesDecoded',
    ),
  };
  intervalMetrics.forEach((key, value) {
    if (value != null) fields[key] = value;
  });

  final jitterSec = _statDouble(values['jitter']);
  if (jitterSec != null) {
    fields['network_jitter_ms'] = _round1(jitterSec * 1000);
  }
  _putInt(fields, 'frames_received', values['framesReceived']);
  _putInt(fields, 'frames_decoded', values['framesDecoded']);
  _putInt(fields, 'frames_dropped', values['framesDropped']);
  _putInt(fields, 'key_frames_decoded', values['keyFramesDecoded']);
  _putInt(fields, 'packets_lost', values['packetsLost']);
  _putInt(fields, 'nack_sent', values['nackCount']);
  _putInt(fields, 'pli_sent', values['pliCount']);
  _putInt(fields, 'fir_sent', values['firCount']);
  _putInt(fields, 'freeze_count', values['freezeCount']);
  return (fields: fields, sample: sample);
}

/// Extracts sanitized debug-only WebRTC publisher transport, pacing, and
/// encode diagnostics (no IP addresses or ports). Interval averages cover the
/// span since [previous].
WebRtcDiagnostics parsePublisherDiagnostics(
  List<StatsReport> reports, {
  WebRtcDiagnosticsSample? previous,
}) {
  final fields = _transportFields(reports);
  final outbound = _findVideoRtp(reports, 'outbound-rtp');
  if (outbound == null) return (fields: fields, sample: previous);

  final values = outbound.values;
  final codecId = values['codecId']?.toString();
  final encoder = values['encoderImplementation']?.toString().trim();
  final codec =
      (codecId != null ? _extractCodecNames(reports)[codecId] : null) ??
      _normalizeCodecLabel(encoder);
  if (codec != null) fields['codec'] = codec;
  if (encoder != null && encoder.isNotEmpty) fields['encoder'] = encoder;
  final powerEfficient = _statBool(values['powerEfficientEncoder']);
  if (powerEfficient != null) {
    fields['power_efficient_encoder'] = powerEfficient;
  }
  _putFrameShape(fields, values);

  final sample = _captureSample(outbound, _publisherCounterKeys);
  final intervalMetrics = <String, double?>{
    'bitrate_kbps': _intervalBitrateKbps(sample, previous, 'bytesSent'),
    'encode_ms': _intervalAverageMs(
      sample,
      previous,
      'totalEncodeTime',
      'framesEncoded',
    ),
    'packet_send_delay_ms': _intervalAverageMs(
      sample,
      previous,
      'totalPacketSendDelay',
      'packetsSent',
    ),
  };
  intervalMetrics.forEach((key, value) {
    if (value != null) fields[key] = value;
  });

  final targetBps = _statDouble(values['targetBitrate']);
  if (targetBps != null) fields['target_kbps'] = _round1(targetBps / 1000);
  _putInt(fields, 'frames_encoded', values['framesEncoded']);
  _putInt(fields, 'frames_sent', values['framesSent']);
  _putInt(fields, 'key_frames_encoded', values['keyFramesEncoded']);
  _putInt(fields, 'huge_frames_sent', values['hugeFramesSent']);
  _putInt(fields, 'nack_received', values['nackCount']);
  _putInt(fields, 'pli_received', values['pliCount']);
  _putInt(fields, 'fir_received', values['firCount']);
  final qualityLimitation = values['qualityLimitationReason']
      ?.toString()
      .trim();
  if (qualityLimitation != null && qualityLimitation.isNotEmpty) {
    fields['quality_limitation'] = qualityLimitation;
  }
  _putInt(
    fields,
    'quality_limitation_resolution_changes',
    values['qualityLimitationResolutionChanges'],
  );
  return (fields: fields, sample: sample);
}

/// Isolated 1 Hz quality stats provider so stats updates only rebuild the
/// lightweight HUD leaf widget and never rebuild the video stage or banners.
class StreamQualityStatsNotifier extends Notifier<StreamQualityStats?> {
  @override
  StreamQualityStats? build() => null;

  void update(StreamQualityStats? value) {
    if (state != value) {
      state = value;
    }
  }

  void clear() {
    if (state != null) {
      state = null;
    }
  }
}

final streamQualityStatsProvider =
    NotifierProvider<StreamQualityStatsNotifier, StreamQualityStats?>(
      StreamQualityStatsNotifier.new,
    );
