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
    required this.timestampMs,
    required this.bytesReceived,
    required this.packetsReceived,
    required this.packetsLost,
  });

  final double timestampMs;
  final int bytesReceived;
  final int packetsReceived;
  final int packetsLost;
}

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
  final timestampMs = videoInbound.timestamp;

  double? bitrateKbps;
  double? packetLossPercent;
  InboundVideoSample? nextSample = previous;

  if (bytesReceived != null && packetsReceived != null && packetsLost != null) {
    nextSample = InboundVideoSample(
      timestampMs: timestampMs,
      bytesReceived: bytesReceived,
      packetsReceived: packetsReceived,
      packetsLost: packetsLost,
    );
    if (previous != null && timestampMs > previous.timestampMs) {
      final deltaSec = (timestampMs - previous.timestampMs) / 1000.0;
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
