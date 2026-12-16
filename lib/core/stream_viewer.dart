import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'logging/logger.dart';
import 'platform/desktop_window.dart';
import 'platform/screen_audio_channel.dart';
import 'power_mode.dart';
import 'preferences.dart';
import 'providers.dart';

export 'platform/screen_audio_channel.dart' show ScreenAudioCapabilities;

/// Default STUN server configuration for TS6 screen-share viewer and publisher connections.
/// Matches WebSpeak's official TeamSpeak STUN pair so ICE gathering finishes
/// promptly without flooding signaling.
const List<Map<String, dynamic>> defaultStreamIceServers = [
  {
    'urls': ['stun:turn.teamspeak.com:3478', 'stun:turn2.teamspeak.com:3478'],
  },
];

/// Default timeout for WebRTC offer/answer + ICE negotiation.
const Duration defaultStreamNegotiationTimeout = Duration(seconds: 15);

/// Reorders the `m=video` payload type list in [sdp] so [preferredCodec] (e.g.
/// `VP8` or `H264`, along with its associated `rtx` payload types) appears
/// first, while keeping `m=audio` and all MID attributes intact for TS6 native
/// client compatibility.
String preferCodecInSdp(String sdp, String preferredCodec) {
  if (sdp.isEmpty) return sdp;
  final targetCodec = preferredCodec.trim().toUpperCase();
  if (targetCodec.isEmpty) return sdp;
  final lineSeparator = sdp.contains('\r\n') ? '\r\n' : '\n';
  final lines = sdp.split(RegExp(r'\r?\n'));

  var videoSectionStart = -1;
  var videoSectionEnd = lines.length;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (videoSectionStart == -1) {
      if (line.startsWith('m=video ')) {
        videoSectionStart = i;
      }
    } else if (line.startsWith('m=')) {
      videoSectionEnd = i;
      break;
    }
  }

  if (videoSectionStart == -1) {
    return sdp;
  }

  final mLineParts = lines[videoSectionStart].trim().split(RegExp(r'\s+'));
  if (mLineParts.length <= 4) {
    return sdp;
  }

  final headerPrefix = mLineParts.sublist(0, 3);
  final payloadTypes = mLineParts.sublist(3);

  final matchingPts = <String>{};
  final rtxAptMap = <String, String>{};
  final rtpmapRegex = RegExp(
    r'^a=rtpmap:(\d+)\s+([^/\s]+)/',
    caseSensitive: false,
  );
  final fmtpAptRegex = RegExp(
    r'^a=fmtp:(\d+)\s+.*\bapt=(\d+)\b',
    caseSensitive: false,
  );

  for (var i = videoSectionStart + 1; i < videoSectionEnd; i++) {
    final line = lines[i].trim();
    final rtpmapMatch = rtpmapRegex.firstMatch(line);
    if (rtpmapMatch != null) {
      final pt = rtpmapMatch.group(1)!;
      final codec = rtpmapMatch.group(2)!.toUpperCase();
      if (codec == targetCodec) {
        matchingPts.add(pt);
      }
      continue;
    }
    final fmtpMatch = fmtpAptRegex.firstMatch(line);
    if (fmtpMatch != null) {
      final rtxPt = fmtpMatch.group(1)!;
      final aptPt = fmtpMatch.group(2)!;
      rtxAptMap[rtxPt] = aptPt;
    }
  }

  if (matchingPts.isEmpty) {
    return sdp;
  }

  final prioritizedPts = <String>{
    ...matchingPts,
    for (final entry in rtxAptMap.entries)
      if (matchingPts.contains(entry.value)) entry.key,
  };

  final preferredOrder = <String>[
    for (final pt in payloadTypes)
      if (prioritizedPts.contains(pt)) pt,
    for (final pt in payloadTypes)
      if (!prioritizedPts.contains(pt)) pt,
  ];

  lines[videoSectionStart] =
      '${headerPrefix.join(' ')} ${preferredOrder.join(' ')}';
  return lines.join(lineSeparator);
}

/// Reorders the `m=video` payload type list in [sdp] so `VP8` (and its
/// associated `rtx` payload types) appear first, while keeping `m=audio`
/// and all MID attributes intact for TS6 native client compatibility.
String preferVp8InSdp(String sdp) => preferCodecInSdp(sdp, 'VP8');

/// Inspects an SDP string to verify TS6 native compatibility invariants:
/// - Contains both `m=video` and `m=audio` sections.
/// - Video section precedes audio section (MID 0 = video, MID 1 = audio).
class SdpMediaLayout {
  const SdpMediaLayout({
    required this.hasVideo,
    required this.hasAudio,
    required this.videoMid,
    required this.audioMid,
    required this.videoIndex,
    required this.audioIndex,
  });

  final bool hasVideo;
  final bool hasAudio;
  final String? videoMid;
  final String? audioMid;
  final int videoIndex;
  final int audioIndex;

  bool get isTs6Compatible =>
      hasVideo &&
      hasAudio &&
      videoIndex >= 0 &&
      audioIndex > videoIndex &&
      (videoMid == null || videoMid == '0') &&
      (audioMid == null || audioMid == '1');
}

/// Parses the media section layout of [sdp].
SdpMediaLayout inspectSdpMediaLayout(String sdp) {
  final lines = sdp.split(RegExp(r'\r?\n'));
  var currentMedia = '';
  var sectionCounter = 0;
  var videoIndex = -1;
  var audioIndex = -1;
  String? videoMid;
  String? audioMid;

  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.startsWith('m=video ')) {
      currentMedia = 'video';
      if (videoIndex == -1) videoIndex = sectionCounter;
      sectionCounter++;
    } else if (line.startsWith('m=audio ')) {
      currentMedia = 'audio';
      if (audioIndex == -1) audioIndex = sectionCounter;
      sectionCounter++;
    } else if (line.startsWith('m=')) {
      currentMedia = 'other';
      sectionCounter++;
    } else if (line.startsWith('a=mid:')) {
      final mid = line.substring('a=mid:'.length).trim();
      if (currentMedia == 'video' && videoMid == null) {
        videoMid = mid;
      } else if (currentMedia == 'audio' && audioMid == null) {
        audioMid = mid;
      }
    }
  }

  return SdpMediaLayout(
    hasVideo: videoIndex != -1,
    hasAudio: audioIndex != -1,
    videoMid: videoMid,
    audioMid: audioMid,
    videoIndex: videoIndex,
    audioIndex: audioIndex,
  );
}

/// Inspects the direction attribute (`sendrecv`, `sendonly`, `recvonly`, or
/// `inactive`) of the `m=audio` section in [sdp], returning `null` if no
/// `m=audio` section or explicit direction attribute is present.
String? inspectAudioDirectionInSdp(String sdp) {
  if (sdp.isEmpty) return null;
  final lines = sdp.split(RegExp(r'\r?\n'));
  var inAudio = false;
  final directionRegex = RegExp(r'^a=(sendrecv|sendonly|recvonly|inactive)$');

  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.startsWith('m=audio ')) {
      inAudio = true;
      continue;
    }
    if (inAudio) {
      if (line.startsWith('m=')) {
        break;
      }
      final match = directionRegex.firstMatch(line);
      if (match != null) {
        return match.group(1);
      }
    }
  }
  return null;
}

/// Ensures that the `m=audio` section in [sdp] has `a=$targetDirection`
/// (e.g. `a=sendonly` for screen publisher offers or `a=recvonly` for viewer offers).
///
/// In WebRTC unified-plan, creating an offer for an audio transceiver without an
/// attached audio track (e.g. screen sharing without system audio) causes
/// native `libwebrtc` to emit `a=inactive` (RFC 8829 Section 5.2.1). However,
/// official TeamSpeak 5/6 clients strictly require `slot=1 media=audio dir=kSendOnly`
/// in publisher offers, ignoring or hanging indefinitely on `a=inactive` offers.
///
/// If a direction attribute (`a=sendrecv`, `a=sendonly`, `a=recvonly`, `a=inactive`)
/// is present in `m=audio`, replaces it with `a=$targetDirection`.
/// If no direction attribute is present, inserts `a=$targetDirection`.
String ensureAudioDirectionInSdp(String sdp, String targetDirection) {
  if (sdp.isEmpty) return sdp;
  final lineSeparator = sdp.contains('\r\n') ? '\r\n' : '\n';
  final lines = sdp.split(RegExp(r'\r?\n'));

  var audioStart = -1;
  var audioEnd = lines.length;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (audioStart == -1) {
      if (line.startsWith('m=audio ')) {
        audioStart = i;
      }
    } else if (line.startsWith('m=')) {
      audioEnd = i;
      break;
    }
  }

  if (audioStart == -1) return sdp;

  final directionRegex = RegExp(r'^a=(sendrecv|sendonly|recvonly|inactive)$');
  var foundDirection = false;
  final updatedLines = <String>[];

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (i > audioStart && i < audioEnd) {
      if (directionRegex.hasMatch(line.trim())) {
        updatedLines.add('a=$targetDirection');
        foundDirection = true;
        continue;
      }
    }
    updatedLines.add(line);
  }

  if (!foundDirection) {
    // Insert a=$targetDirection after a=mid: or right after m=audio
    var insertIdx = audioStart + 1;
    for (var i = audioStart + 1; i < audioEnd && i < updatedLines.length; i++) {
      if (updatedLines[i].trim().startsWith('a=mid:')) {
        insertIdx = i + 1;
        break;
      }
    }
    updatedLines.insert(insertIdx, 'a=$targetDirection');
  }

  return updatedLines.join(lineSeparator);
}

/// Prunes unused codecs from [sdp] to keep the SDP offer compact and prevent
/// TeamSpeak command buffer overflow (>9,150 bytes escaped on wire).
///
/// In native `libwebrtc`, an offer often lists 10+ video codecs and 14+ audio codecs,
/// producing a raw SDP of 5-6 KB that swells to over 10 KB when escaped with TeamSpeak
/// protocol syntax (`\s`, `\/`, `\r\n`), causing TeamSpeak server to silently drop
/// `respondjoinstreamrequest`.
///
/// This function:
/// - In `m=video`: retains only payload types matching [targetVideoCodec] (e.g. `VP8`)
///   and [fallbackVideoCodec] (e.g. `H264`), along with their associated RTX payload types.
///   Removes all other video payload types and their `a=rtpmap`, `a=rtcp-fb`, and `a=fmtp` lines.
/// - In `m=audio`: retains only the `opus` payload type (and its RTX if any), removing
///   extraneous audio codecs (G722, PCMU, PCMA, ISAC, telephone-event, red, etc.).
String pruneSdpCodecsForTs6(
  String sdp, {
  String targetVideoCodec = 'VP8',
  String? fallbackVideoCodec = 'H264',
}) {
  if (sdp.isEmpty) return sdp;
  final lineSeparator = sdp.contains('\r\n') ? '\r\n' : '\n';
  final lines = sdp.split(RegExp(r'\r?\n'));

  var videoStart = -1;
  var audioStart = -1;
  var videoEnd = lines.length;
  var audioEnd = lines.length;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.startsWith('m=video ')) {
      videoStart = i;
    } else if (line.startsWith('m=audio ')) {
      audioStart = i;
    }
  }

  if (videoStart != -1 && audioStart != -1) {
    if (videoStart < audioStart) {
      videoEnd = audioStart;
      audioEnd = lines.length;
    } else {
      audioEnd = videoStart;
      videoEnd = lines.length;
    }
  } else if (videoStart != -1) {
    videoEnd = lines.length;
  } else if (audioStart != -1) {
    audioEnd = lines.length;
  }

  final targetUpper = targetVideoCodec.trim().toUpperCase();
  final fallbackUpper = fallbackVideoCodec?.trim().toUpperCase();

  final rtpmapRegex = RegExp(
    r'^a=rtpmap:(\d+)\s+([^/\s]+)/',
    caseSensitive: false,
  );
  final fmtpAptRegex = RegExp(
    r'^a=fmtp:(\d+)\s+.*\bapt=(\d+)\b',
    caseSensitive: false,
  );
  final codecAttrRegex = RegExp(
    r'^a=(rtpmap|rtcp-fb|fmtp):(\d+)\b',
    caseSensitive: false,
  );

  // 1. Process video section
  Set<String>? keptVideoPts;
  List<String>? orderedVideoPts;
  if (videoStart != -1) {
    final videoHeaderParts = lines[videoStart].trim().split(RegExp(r'\s+'));
    if (videoHeaderParts.length > 3) {
      final originalPts = videoHeaderParts.sublist(3);
      final targetPts = <String>{};
      final fallbackPts = <String>{};
      final rtxAptMap = <String, String>{};

      for (var i = videoStart + 1; i < videoEnd; i++) {
        final line = lines[i].trim();
        final rtpmapMatch = rtpmapRegex.firstMatch(line);
        if (rtpmapMatch != null) {
          final pt = rtpmapMatch.group(1)!;
          final codec = rtpmapMatch.group(2)!.toUpperCase();
          if (codec == targetUpper) {
            targetPts.add(pt);
          } else if (fallbackUpper != null && codec == fallbackUpper) {
            fallbackPts.add(pt);
          }
          continue;
        }
        final fmtpMatch = fmtpAptRegex.firstMatch(line);
        if (fmtpMatch != null) {
          rtxAptMap[fmtpMatch.group(1)!] = fmtpMatch.group(2)!;
        }
      }

      final prioritizedTargetPts = <String>[
        for (final pt in originalPts)
          if (targetPts.contains(pt)) pt,
        for (final entry in rtxAptMap.entries)
          if (targetPts.contains(entry.value) &&
              originalPts.contains(entry.key))
            entry.key,
      ];

      final prioritizedFallbackPts = <String>[
        for (final pt in originalPts)
          if (fallbackPts.contains(pt) && !prioritizedTargetPts.contains(pt))
            pt,
        for (final entry in rtxAptMap.entries)
          if (fallbackPts.contains(entry.value) &&
              originalPts.contains(entry.key) &&
              !prioritizedTargetPts.contains(entry.key))
            entry.key,
      ];

      if (prioritizedTargetPts.isNotEmpty ||
          prioritizedFallbackPts.isNotEmpty) {
        orderedVideoPts = [...prioritizedTargetPts, ...prioritizedFallbackPts];
        keptVideoPts = orderedVideoPts.toSet();
      }
    }
  }

  // 2. Process audio section
  Set<String>? keptAudioPts;
  List<String>? orderedAudioPts;
  if (audioStart != -1) {
    final audioHeaderParts = lines[audioStart].trim().split(RegExp(r'\s+'));
    if (audioHeaderParts.length > 3) {
      final originalAudioPts = audioHeaderParts.sublist(3);
      final opusPts = <String>{};
      final audioRtxMap = <String, String>{};

      for (var i = audioStart + 1; i < audioEnd; i++) {
        final line = lines[i].trim();
        final rtpmapMatch = rtpmapRegex.firstMatch(line);
        if (rtpmapMatch != null) {
          final pt = rtpmapMatch.group(1)!;
          final codec = rtpmapMatch.group(2)!.toUpperCase();
          if (codec == 'OPUS') {
            opusPts.add(pt);
          }
          continue;
        }
        final fmtpMatch = fmtpAptRegex.firstMatch(line);
        if (fmtpMatch != null) {
          audioRtxMap[fmtpMatch.group(1)!] = fmtpMatch.group(2)!;
        }
      }

      if (opusPts.isNotEmpty) {
        orderedAudioPts = [
          for (final pt in originalAudioPts)
            if (opusPts.contains(pt)) pt,
          for (final entry in audioRtxMap.entries)
            if (opusPts.contains(entry.value) &&
                originalAudioPts.contains(entry.key))
              entry.key,
        ];
        keptAudioPts = orderedAudioPts.toSet();
      }
    }
  }

  // 3. Assemble filtered lines
  final updatedLines = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (i == videoStart && orderedVideoPts != null) {
      final headerPrefix = line.trim().split(RegExp(r'\s+')).sublist(0, 3);
      updatedLines.add(
        '${headerPrefix.join(' ')} ${orderedVideoPts.join(' ')}',
      );
      continue;
    }
    if (i == audioStart && orderedAudioPts != null) {
      final headerPrefix = line.trim().split(RegExp(r'\s+')).sublist(0, 3);
      updatedLines.add(
        '${headerPrefix.join(' ')} ${orderedAudioPts.join(' ')}',
      );
      continue;
    }

    if (videoStart != -1 &&
        i > videoStart &&
        i < videoEnd &&
        keptVideoPts != null) {
      final match = codecAttrRegex.firstMatch(line.trim());
      if (match != null) {
        final pt = match.group(2)!;
        if (!keptVideoPts.contains(pt)) {
          continue; // Strip discarded video codec attributes
        }
      }
    } else if (audioStart != -1 &&
        i > audioStart &&
        i < audioEnd &&
        keptAudioPts != null) {
      final match = codecAttrRegex.firstMatch(line.trim());
      if (match != null) {
        final pt = match.group(2)!;
        if (!keptAudioPts.contains(pt)) {
          continue; // Strip discarded audio codec attributes
        }
      }
    }

    updatedLines.add(line);
  }

  return updatedLines.join(lineSeparator);
}

/// Normalizes an Offer or Answer SDP for TS6 native compatibility:
/// - Prunes unused codecs to stay safely under TeamSpeak's 9,150 byte line limit.
/// - Prioritizes [preferredVideoCodec] (`VP8` by default, or `H264`) in `m=video`.
/// - Guarantees `m=audio` has `a=$fallbackAudioDirection` (`sendonly` for publisher,
///   `recvonly` for viewer) even when native `libwebrtc` generated `a=inactive` due
///   to lack of an audio track.
/// - Appends a minimal `m=audio` section with `a=mid:1` and `a=$fallbackAudioDirection`
///   only if the input SDP omitted `m=audio` completely.
String normalizeSdpForTs6(
  String sdp, {
  String preferredVideoCodec = 'VP8',
  String fallbackAudioDirection = 'recvonly',
  bool pruneUnusedCodecs = true,
}) {
  if (sdp.isEmpty) return sdp;
  final codecNormalized = pruneUnusedCodecs
      ? pruneSdpCodecsForTs6(
          sdp,
          targetVideoCodec: preferredVideoCodec,
          fallbackVideoCodec: preferredVideoCodec.toUpperCase() == 'VP8'
              ? 'H264'
              : 'VP8',
        )
      : preferCodecInSdp(sdp, preferredVideoCodec);
  final layout = inspectSdpMediaLayout(codecNormalized);
  if (!layout.hasVideo) {
    return codecNormalized;
  }
  if (layout.hasAudio) {
    return ensureAudioDirectionInSdp(codecNormalized, fallbackAudioDirection);
  }
  final lineSeparator = codecNormalized.contains('\r\n') ? '\r\n' : '\n';
  final trimmed = codecNormalized.endsWith(lineSeparator)
      ? codecNormalized
      : '$codecNormalized$lineSeparator';
  final fallbackAudioSection = [
    'm=audio 9 UDP/TLS/RTP/SAVPF 111',
    'c=IN IP4 0.0.0.0',
    'a=rtcp:9 IN IP4 0.0.0.0',
    'a=mid:1',
    'a=$fallbackAudioDirection',
    'a=rtcp-mux',
    'a=rtpmap:111 opus/48000/2',
  ].join(lineSeparator);
  return '$trimmed$fallbackAudioSection$lineSeparator';
}

/// Adds RFC 7587 stereo Opus parameters to Opus `a=fmtp` lines inside the
/// `m=audio` section of [sdp].
///
/// Publisher Offers pass `includeSpropStereo: true` (the default) to declare
/// `stereo=1;sprop-stereo=1`, while `recvonly` viewer Answers pass
/// `includeSpropStereo: false` to advertise receiver stereo support (`stereo=1`)
/// so the remote sender enables two-channel Opus encoding.
String enableStereoOpusInSdp(
  String sdp, {
  bool includeSpropStereo = true,
  int? maxAverageBitrate,
}) {
  if (sdp.isEmpty) return sdp;
  final lineSeparator = sdp.contains('\r\n') ? '\r\n' : '\n';
  final lines = sdp.split(RegExp(r'\r?\n'));

  var audioStart = -1;
  var audioEnd = lines.length;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (audioStart == -1) {
      if (line.startsWith('m=audio ')) {
        audioStart = i;
      }
    } else if (line.startsWith('m=')) {
      audioEnd = i;
      break;
    }
  }
  if (audioStart == -1) return sdp;

  final audioHeaderParts = lines[audioStart].trim().split(RegExp(r'\s+'));
  final listedAudioPts = audioHeaderParts.length > 3
      ? audioHeaderParts.sublist(3).toSet()
      : null;

  final opusRtpmapRegex = RegExp(
    r'^a=rtpmap:(\d+)\s+opus/',
    caseSensitive: false,
  );
  final opusPts = <String>{};
  for (var i = audioStart + 1; i < audioEnd; i++) {
    final match = opusRtpmapRegex.firstMatch(lines[i].trim());
    if (match != null) {
      final pt = match.group(1)!;
      if (listedAudioPts == null || listedAudioPts.contains(pt)) {
        opusPts.add(pt);
      }
    }
  }
  if (opusPts.isEmpty) return sdp;

  final fmtpRegex = RegExp(r'^a=fmtp:(\d+)(?:\s+(.*))?$', caseSensitive: false);
  final fmtpUpdated = <String>{};
  final updatedLines = <String>[];

  String mergeOpusParams(String existing) {
    final parts = existing
        .split(';')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();

    void upsertParam(String key, String value) {
      final prefix = '${key.toLowerCase()}=';
      var replaced = false;
      for (var i = 0; i < parts.length;) {
        if (parts[i].toLowerCase().startsWith(prefix)) {
          if (!replaced) {
            parts[i] = '$key=$value';
            replaced = true;
            i++;
          } else {
            parts.removeAt(i);
          }
        } else {
          i++;
        }
      }
      if (!replaced) {
        parts.add('$key=$value');
      }
    }

    upsertParam('stereo', '1');
    if (includeSpropStereo) {
      upsertParam('sprop-stereo', '1');
    }
    if (maxAverageBitrate != null && maxAverageBitrate > 0) {
      upsertParam('maxaveragebitrate', '$maxAverageBitrate');
    }
    return parts.join(';');
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (i > audioStart && i < audioEnd) {
      final match = fmtpRegex.firstMatch(line.trim());
      if (match != null && opusPts.contains(match.group(1))) {
        final pt = match.group(1)!;
        fmtpUpdated.add(pt);
        updatedLines.add('a=fmtp:$pt ${mergeOpusParams(match.group(2) ?? '')}');
        continue;
      }
    }
    updatedLines.add(line);
  }

  final missingFmtpPts = opusPts.difference(fmtpUpdated);
  if (missingFmtpPts.isNotEmpty) {
    final finalLines = <String>[];
    var inAudio = false;
    for (final line in updatedLines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('m=audio ')) {
        inAudio = true;
      } else if (inAudio && trimmed.startsWith('m=')) {
        inAudio = false;
      }
      finalLines.add(line);
      if (inAudio) {
        final match = opusRtpmapRegex.firstMatch(trimmed);
        if (match != null && missingFmtpPts.contains(match.group(1))) {
          final pt = match.group(1)!;
          finalLines.add('a=fmtp:$pt ${mergeOpusParams('')}');
        }
      }
    }
    return finalLines.join(lineSeparator);
  }

  return updatedLines.join(lineSeparator);
}

/// Applies codec preference ordering on a video [transceiver] so primary video
/// codecs matching [preferredMimeType] (e.g. `video/vp8` or `video/h264`)
/// appear before the secondary fallback (`video/h264` or `video/vp8`).
///
/// Only primary codecs are passed to `setCodecPreferences`: Darwin's
/// `flutter_webrtc` matches `video/rtx` capabilities without `apt=` parameters,
/// which collapses multiple RTX entries into duplicates that `libwebrtc` rejects,
/// and `libwebrtc` automatically attaches paired RTX payload types when generating
/// offers and answers.
Future<void> preferVideoCodecOnTransceiver({
  required RTCRtpCapabilities? capabilities,
  required RTCRtpTransceiver transceiver,
  String preferredMimeType = 'video/vp8',
  void Function(Object error)? onError,
}) async {
  final codecs = capabilities?.codecs;
  if (codecs == null || codecs.isEmpty) return;

  final targetMime = preferredMimeType.trim().toLowerCase();
  final secondaryMime = targetMime == 'video/vp8' ? 'video/h264' : 'video/vp8';

  final orderedCodecs = <RTCRtpCodecCapability>[
    for (final codec in codecs)
      if (codec.mimeType.toLowerCase() == targetMime) codec,
    for (final codec in codecs)
      if (codec.mimeType.toLowerCase() == secondaryMime) codec,
  ];

  if (orderedCodecs.isEmpty) return;

  try {
    await transceiver.setCodecPreferences(orderedCodecs);
  } catch (e) {
    // Older native builds or constrained transceivers may reject preference
    // changes; SDP normalization still prunes and reorders codecs if needed.
    onError?.call(e);
  }
}

Future<void>? _webRtcInitializeFuture;

/// Ensures `flutter_webrtc` is initialized once with screen-share-safe audio
/// options (bypass voice processing, 48 kHz input/output sample rates, Android
/// media audio attributes) before any native plugin call creates a
/// `PeerConnectionFactory`.
Future<void> ensureWebRtcInitialized() {
  if (kIsWeb) return Future<void>.value();
  return _webRtcInitializeFuture ??= _runWebRtcInitialize();
}

@visibleForTesting
void resetWebRtcInitializeForTest() {
  _webRtcInitializeFuture = null;
}

Future<void> _runWebRtcInitialize() async {
  try {
    await WebRTC.initialize(
      options: <String, dynamic>{
        'bypassVoiceProcessing': true,
        'audioSampleRate': 48000,
        'audioOutputSampleRate': 48000,
        'androidAudioConfiguration': <String, dynamic>{
          'androidAudioAttributesUsageType': 'media',
          'androidAudioAttributesContentType': 'music',
        },
      },
    );
  } catch (e, st) {
    logError(
      'WebRTC initialization failed',
      target: 'stream',
      error: e,
      stackTrace: st,
    );
    _webRtcInitializeFuture = null;
    rethrow;
  }
}

/// Records a benign, intentionally ignored viewer failure at debug level.
void _logIgnoredViewerError(String operation, Object error) {
  logDebug(
    'Ignored stream viewer error',
    target: 'stream',
    fields: <String, dynamic>{'operation': operation},
    error: error,
  );
}

/// Abstraction over `flutter_webrtc` factory functions for testability.
abstract class WebRtcBindings {
  Future<void> ensureInitialized() async {}

  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints,
  ]);

  RTCVideoRenderer createVideoRenderer();

  Future<MediaStream> createMediaStream(String label);

  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities();

  Future<RTCRtpCapabilities?> getVideoSenderCapabilities() async => null;

  Future<void> setTrackVolume(double volume, MediaStreamTrack track);

  Future<ScreenAudioCapabilities> getScreenAudioCapabilities() async =>
      ScreenAudioCapabilities.unsupported;

  Future<MediaStreamTrack?> startHostScreenAudioCapture({
    required String sourceId,
    required SourceType sourceType,
    required String streamId,
  }) async => null;

  Future<void> stopHostScreenAudioCapture({String? trackId}) async {}

  void setHostScreenAudioEndedHandler(void Function(String trackId)? handler) {}

  Future<List<DesktopCapturerSource>> getDesktopSources({
    List<SourceType> types = const [SourceType.Screen, SourceType.Window],
    ThumbnailSize? thumbnailSize,
  }) async => const [];

  Future<MediaStream> getDisplayMedia(Map<String, dynamic> mediaConstraints) {
    throw UnimplementedError('getDisplayMedia is not implemented');
  }

  Future<bool> requestCapturePermission() {
    throw UnimplementedError('requestCapturePermission is not implemented');
  }
}

/// Default production bindings backed by `flutter_webrtc`.
class FlutterWebRtcBindings implements WebRtcBindings {
  const FlutterWebRtcBindings({
    this.screenAudioChannel = const ScreenAudioChannel(),
  });

  final ScreenAudioChannel screenAudioChannel;

  @override
  Future<void> ensureInitialized() => ensureWebRtcInitialized();

  @override
  Future<RTCPeerConnection> createPeer(
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) async {
    await ensureWebRtcInitialized();
    return createPeerConnection(configuration, constraints);
  }

  @override
  RTCVideoRenderer createVideoRenderer() {
    return RTCVideoRenderer();
  }

  @override
  Future<MediaStream> createMediaStream(String label) async {
    await ensureWebRtcInitialized();
    return createLocalMediaStream(label);
  }

  @override
  Future<RTCRtpCapabilities?> getVideoReceiverCapabilities() async {
    await ensureWebRtcInitialized();
    try {
      return await getRtpReceiverCapabilities('video');
    } catch (e) {
      logWarn(
        'Failed to read video receiver capabilities',
        target: 'stream',
        error: e,
      );
      return null;
    }
  }

  @override
  Future<RTCRtpCapabilities?> getVideoSenderCapabilities() async {
    await ensureWebRtcInitialized();
    try {
      return await getRtpSenderCapabilities('video');
    } catch (e) {
      logWarn(
        'Failed to read video sender capabilities',
        target: 'stream',
        error: e,
      );
      return null;
    }
  }

  @override
  Future<void> setTrackVolume(double volume, MediaStreamTrack track) async {
    try {
      await Helper.setVolume(volume, track);
    } catch (e) {
      // Ignore platform errors if audio track was already stopped.
      _logIgnoredViewerError('set_track_volume', e);
    }
  }

  @override
  Future<ScreenAudioCapabilities> getScreenAudioCapabilities() {
    return screenAudioChannel.getCapabilities();
  }

  @override
  Future<MediaStreamTrack?> startHostScreenAudioCapture({
    required String sourceId,
    required SourceType sourceType,
    required String streamId,
  }) async {
    await ensureWebRtcInitialized();
    return screenAudioChannel.startMacOsScreenAudioCapture(
      sourceId: sourceId,
      sourceType: sourceType,
      streamId: streamId,
    );
  }

  @override
  Future<void> stopHostScreenAudioCapture({String? trackId}) {
    return screenAudioChannel.stopMacOsScreenAudioCapture(trackId: trackId);
  }

  @override
  void setHostScreenAudioEndedHandler(void Function(String trackId)? handler) {
    screenAudioChannel.setAudioTrackEndedHandler(handler);
  }

  @override
  Future<List<DesktopCapturerSource>> getDesktopSources({
    List<SourceType> types = const [SourceType.Screen, SourceType.Window],
    ThumbnailSize? thumbnailSize,
  }) async {
    await ensureWebRtcInitialized();
    return desktopCapturer.getSources(
      types: types,
      thumbnailSize: thumbnailSize,
    );
  }

  @override
  Future<MediaStream> getDisplayMedia(
    Map<String, dynamic> mediaConstraints,
  ) async {
    await ensureWebRtcInitialized();
    return navigator.mediaDevices.getDisplayMedia(mediaConstraints);
  }

  @override
  Future<bool> requestCapturePermission() async {
    await ensureWebRtcInitialized();
    return Helper.requestCapturePermission();
  }
}

final webRtcBindingsProvider = Provider<WebRtcBindings>((ref) {
  return const FlutterWebRtcBindings();
});

/// Reason why a screen share viewing session ended or failed.
enum StreamEndNotice { stopped, rejected, removed, negotiationFailed }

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

/// Immutable state for the screen-share viewer.
@immutable
class StreamViewerState {
  const StreamViewerState({
    this.streamId,
    this.sourceClientId,
    this.renderer,
    this.isConnecting = false,
    this.hasVideo = false,
    this.volume = 1.0,
    this.isFullScreen = false,
    this.showQualityOverlay = false,
    this.endNotice,
  });

  final String? streamId;
  final int? sourceClientId;
  final RTCVideoRenderer? renderer;
  final bool isConnecting;
  final bool hasVideo;
  final double volume;
  final bool isFullScreen;
  final bool showQualityOverlay;
  final StreamEndNotice? endNotice;

  bool get isActive => streamId != null;

  bool get isMuted => volume <= 0.0;

  StreamViewerState copyWith({
    String? streamId,
    bool clearStreamId = false,
    int? sourceClientId,
    bool clearSourceClientId = false,
    RTCVideoRenderer? renderer,
    bool clearRenderer = false,
    bool? isConnecting,
    bool? hasVideo,
    double? volume,
    bool? isFullScreen,
    bool? showQualityOverlay,
    StreamEndNotice? endNotice,
    bool clearEndNotice = false,
  }) {
    return StreamViewerState(
      streamId: clearStreamId ? null : (streamId ?? this.streamId),
      sourceClientId: clearSourceClientId
          ? null
          : (sourceClientId ?? this.sourceClientId),
      renderer: clearRenderer ? null : (renderer ?? this.renderer),
      isConnecting: isConnecting ?? this.isConnecting,
      hasVideo: hasVideo ?? this.hasVideo,
      volume: volume ?? this.volume,
      isFullScreen: isFullScreen ?? this.isFullScreen,
      showQualityOverlay: showQualityOverlay ?? this.showQualityOverlay,
      endNotice: clearEndNotice ? null : (endNotice ?? this.endNotice),
    );
  }
}

final streamViewerProvider =
    NotifierProvider<StreamViewerController, StreamViewerState>(
      StreamViewerController.new,
    );

/// Manages the lifecycle of a single TS6 screen-share viewer WebRTC session.
class StreamViewerController extends Notifier<StreamViewerState> {
  RTCPeerConnection? _peer;
  RTCVideoRenderer? _renderer;
  MediaStream? _remoteVideoStream;
  MediaStream? _fallbackStream;
  final List<RTCIceCandidate> _pendingLocalCandidates = [];
  final List<RTCIceCandidate> _pendingRemoteCandidates = [];
  final List<MediaStreamTrack> _remoteAudioTracks = [];
  Timer? _negotiationTimer;
  Timer? _qualityStatsTimer;
  InboundVideoSample? _lastVideoStatsSample;
  bool _qualityStatsSampling = false;
  bool _qualityOverlayTickerEnabled = true;
  bool _rendererInitialized = false;
  bool _backgroundVideoSuspended = false;
  bool _remoteDescriptionSet = false;
  bool _answerSent = false;
  bool _windowWasFullScreenBeforeStream = false;
  bool _changingWindowFullScreen = false;
  double _lastNonZeroVolume = 1.0;
  int _generation = 0;
  bool _syncingVolume = false;
  bool _volumeSyncDirty = false;
  Future<void>? _volumeSyncFuture;

  @visibleForTesting
  bool get isBackgroundVideoSuspended => _backgroundVideoSuspended;

  @visibleForTesting
  bool get isQualityStatsPollingActive => _qualityStatsTimer != null;

  @override
  StreamViewerState build() {
    _backgroundVideoSuspended =
        ref.read(appPowerModeProvider) == AppPowerMode.deepSleep;
    ref.listen<AppPowerMode>(appPowerModeProvider, (previous, next) {
      setBackgroundVideoSuspended(next == AppPowerMode.deepSleep);
    });

    void handleWindowFullScreenChanged() {
      if (_changingWindowFullScreen || !ref.mounted) return;
      if (!WindowChrome.fullScreen.value && state.isFullScreen) {
        _windowWasFullScreenBeforeStream = false;
        state = state.copyWith(isFullScreen: false);
      }
    }

    WindowChrome.fullScreen.addListener(handleWindowFullScreenChanged);
    ref.onDispose(() {
      WindowChrome.fullScreen.removeListener(handleWindowFullScreenChanged);
      unawaited(_disposeResources(updateState: false));
    });
    return const StreamViewerState();
  }

  /// Suspends or resumes native video frame rendering while keeping the WebRTC
  /// connection and remote audio playback alive during background deep sleep.
  void setBackgroundVideoSuspended(bool suspended) {
    if (_backgroundVideoSuspended == suspended) return;
    _backgroundVideoSuspended = suspended;
    _syncQualityStatsPolling();
    final renderer = _renderer;
    if (renderer == null || !_rendererInitialized || kIsWeb) return;
    if (suspended) {
      if (renderer.srcObject != null) {
        try {
          renderer.srcObject = null;
        } catch (e) {
          // Ignore if native renderer was already detached or disposed.
          _logIgnoredViewerError('detach_renderer', e);
        }
      }
      return;
    }
    final stream = _remoteVideoStream;
    if (stream != null && renderer.srcObject?.id != stream.id) {
      try {
        renderer.srcObject = stream;
      } catch (e) {
        // Ignore if native renderer cannot reattach during teardown.
        _logIgnoredViewerError('reattach_renderer', e);
      }
    }
  }

  /// Prepares the viewer state when the user clicks to watch a stream (`JoinStream`).
  Future<void> prepareWatch({
    required String streamId,
    required int sourceClientId,
  }) async {
    logInfo(
      'Preparing to watch stream',
      target: 'stream',
      fields: <String, dynamic>{
        'stream_id': streamId,
        'source_client_id': sourceClientId,
      },
    );
    final currentGeneration = ++_generation;
    await _disposeResources(bumpGeneration: false);
    if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) return;
    state = StreamViewerState(
      streamId: streamId,
      sourceClientId: sourceClientId,
      isConnecting: true,
      volume: state.volume,
      isFullScreen: state.isFullScreen,
    );
  }

  /// Synchronizes viewer state with `CoreEvent_Streams` updates.
  Future<void> syncStreams({
    required List<StreamView> streams,
    required String? watchingStreamId,
  }) async {
    final currentId = state.streamId;
    if (currentId == null) {
      if (watchingStreamId != null) {
        StreamView? target;
        for (final stream in streams) {
          if (stream.id == watchingStreamId) {
            target = stream;
            break;
          }
        }
        if (target != null) {
          state = state.copyWith(
            streamId: target.id,
            sourceClientId: target.clientId,
            isConnecting: _peer == null,
            clearEndNotice: true,
          );
        }
      }
      return;
    }

    final stillExists = streams.any((s) => s.id == currentId);
    if (!stillExists ||
        (watchingStreamId != null && watchingStreamId != currentId)) {
      await closeSession();
    }
  }

  /// Handles an incoming `CoreEvent_StreamOffer` from the publisher:
  /// - Creates `RTCPeerConnection` with STUN servers.
  /// - Adds `RecvOnly` video (MID 0) and `RecvOnly` audio (MID 1) transceivers.
  /// - Prioritizes `VP8` codec and preserves `m=audio`.
  /// - Sets remote description and flushes any cached early ICE candidates.
  /// - Creates SDP Answer, sets local description, and sends via FFI `sendStreamAnswer`.
  Future<void> handleOffer({
    required String streamId,
    required int sourceClientId,
    required String sdp,
  }) async {
    if (sdp.trim().isEmpty) return;

    logInfo(
      'Received stream offer',
      target: 'stream',
      fields: <String, dynamic>{
        'stream_id': streamId,
        'source_client_id': sourceClientId,
        'sdp_length': sdp.length,
      },
    );
    final currentGeneration = ++_generation;
    await _disposeResources(bumpGeneration: false);
    if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) return;

    final bindings = ref.read(webRtcBindingsProvider);
    final coreSession = ref.read(coreSessionProvider);

    state = StreamViewerState(
      streamId: streamId,
      sourceClientId: sourceClientId,
      isConnecting: true,
      hasVideo: false,
      volume: state.volume,
      isFullScreen: state.isFullScreen,
    );

    try {
      await bindings.ensureInitialized();
      if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) return;

      final renderer = bindings.createVideoRenderer();
      try {
        await renderer.initialize();
      } catch (_) {
        await _disposeRendererQuietly(renderer);
        rethrow;
      }
      if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) {
        await _disposeRendererQuietly(renderer);
        return;
      }
      _renderer = renderer;
      _rendererInitialized = true;
      state = state.copyWith(renderer: renderer);

      final peer = await bindings.createPeer({
        'iceServers': defaultStreamIceServers,
        'sdpSemantics': 'unified-plan',
      });
      if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) {
        await _disposePeerQuietly(peer);
        return;
      }
      _peer = peer;

      // TS6 native compatibility: MID 0 = video, MID 1 = audio.
      // Never omit or strip the audio transceiver even for video-only shares.
      final videoTransceiver = await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      if (!_isCurrentGeneration(currentGeneration)) return;

      await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      if (!_isCurrentGeneration(currentGeneration)) return;

      final codecPreference = ref.read(preferencesProvider).screenShareCodec;
      final preferredCodec = codecPreference == ScreenShareCodecPreference.h264
          ? 'H264'
          : 'VP8';
      final preferredMime = codecPreference == ScreenShareCodecPreference.h264
          ? 'video/h264'
          : 'video/vp8';

      await _preferCodecOnTransceiver(
        bindings,
        videoTransceiver,
        preferredMimeType: preferredMime,
      );
      if (!_isCurrentGeneration(currentGeneration)) return;

      peer.onIceCandidate = (candidate) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        final candidateSdp = candidate.candidate;
        if (candidateSdp == null || candidateSdp.isEmpty) return;
        if (!_answerSent) {
          _pendingLocalCandidates.add(candidate);
          return;
        }
        unawaited(
          _sendLocalIceCandidate(
            generation: currentGeneration,
            streamId: streamId,
            targetClid: sourceClientId,
            candidate: candidate,
          ),
        );
      };

      peer.onTrack = (event) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        unawaited(_handleRemoteTrack(currentGeneration, event));
      };

      peer.onAddStream = (stream) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        unawaited(_handleRemoteStream(currentGeneration, stream));
      };

      peer.onConnectionState = (connectionState) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        logDebug(
          'Viewer peer connection state: ${connectionState.name}',
          target: 'stream',
        );
        if (connectionState ==
            RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          _clearNegotiationTimer();
        } else if (connectionState ==
            RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          unawaited(
            _failNegotiation(currentGeneration, reason: 'connection_failed'),
          );
        }
      };

      peer.onIceConnectionState = (iceState) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        logDebug('Viewer ICE state: ${iceState.name}', target: 'stream');
        if (iceState == RTCIceConnectionState.RTCIceConnectionStateConnected ||
            iceState == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
          _clearNegotiationTimer();
        } else if (iceState ==
            RTCIceConnectionState.RTCIceConnectionStateFailed) {
          unawaited(_failNegotiation(currentGeneration, reason: 'ice_failed'));
        }
      };

      _armNegotiationTimer(currentGeneration);

      // Pass the publisher's Offer SDP untouched to setRemoteDescription:
      // mutating remote payload types or rewriting a=sendonly to a=recvonly
      // violates RFC 3264 / JSEP and negotiates a=inactive audio.
      await peer.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      if (!_isCurrentGeneration(currentGeneration)) return;

      _remoteDescriptionSet = true;
      await _flushPendingRemoteCandidates(currentGeneration, peer);
      if (!_isCurrentGeneration(currentGeneration)) return;

      final rawAnswer = await peer.createAnswer();
      if (!_isCurrentGeneration(currentGeneration)) return;

      final rawAnswerSdp = rawAnswer.sdp ?? '';
      final offerLayout = inspectSdpMediaLayout(sdp);
      final remoteAudioDirection = inspectAudioDirectionInSdp(sdp);
      final expectedAnswerAudioDirection =
          remoteAudioDirection == 'inactive' ||
              remoteAudioDirection == 'recvonly'
          ? 'inactive'
          : 'recvonly';
      var appliedAnswerSdp = offerLayout.hasAudio
          ? normalizeSdpForTs6(
              rawAnswerSdp,
              preferredVideoCodec: preferredCodec,
              fallbackAudioDirection: expectedAnswerAudioDirection,
            )
          : pruneSdpCodecsForTs6(
              rawAnswerSdp,
              targetVideoCodec: preferredCodec,
              fallbackVideoCodec: preferredCodec.toUpperCase() == 'VP8'
                  ? 'H264'
                  : 'VP8',
            );
      if (offerLayout.hasAudio && expectedAnswerAudioDirection == 'recvonly') {
        appliedAnswerSdp = enableStereoOpusInSdp(
          appliedAnswerSdp,
          includeSpropStereo: false,
        );
      }
      try {
        await peer.setLocalDescription(
          RTCSessionDescription(appliedAnswerSdp, rawAnswer.type ?? 'answer'),
        );
      } catch (e) {
        logWarn(
          'setLocalDescription with the rewritten answer failed, falling back to raw answer',
          target: 'stream',
          fields: <String, dynamic>{
            'rewritten_sdp_length': appliedAnswerSdp.length,
            'raw_sdp_length': rawAnswerSdp.length,
          },
          error: e,
        );
        await peer.setLocalDescription(rawAnswer);
        appliedAnswerSdp = rawAnswerSdp;
      }
      if (!_isCurrentGeneration(currentGeneration)) return;

      await coreSession.sendStreamAnswer(
        streamId: streamId,
        targetClid: sourceClientId,
        sdp: appliedAnswerSdp,
      );
      if (!_isCurrentGeneration(currentGeneration)) return;
      _answerSent = true;
      logInfo(
        'Stream answer sent',
        target: 'stream',
        fields: <String, dynamic>{
          'stream_id': streamId,
          'source_client_id': sourceClientId,
          'sdp_length': appliedAnswerSdp.length,
        },
      );
      await _flushPendingLocalCandidates(
        generation: currentGeneration,
        streamId: streamId,
        targetClid: sourceClientId,
      );
    } catch (e, st) {
      logError(
        'Error negotiating stream offer',
        target: 'stream',
        fields: <String, dynamic>{
          'stream_id': streamId,
          'source_client_id': sourceClientId,
        },
        error: e,
        stackTrace: st,
      );
      if (_isCurrentGeneration(currentGeneration)) {
        await _failNegotiation(currentGeneration, reason: 'exception');
      }
    }
  }

  /// Handles an incoming `CoreEvent_StreamIceCandidate` from the publisher.
  /// Caches candidates that arrive before `setRemoteDescription` completes.
  Future<void> handleRemoteIceCandidate({
    required String streamId,
    required int sourceClientId,
    required String sdp,
    String? mid,
    int? mLine,
  }) async {
    if (sdp.trim().isEmpty) return;
    if (state.streamId != null && state.streamId != streamId) return;
    if (state.sourceClientId != null &&
        state.sourceClientId != sourceClientId) {
      return;
    }

    final candidate = RTCIceCandidate(sdp, mid, mLine);
    final peer = _peer;
    if (peer == null || !_remoteDescriptionSet) {
      _pendingRemoteCandidates.add(candidate);
      return;
    }

    try {
      await peer.addCandidate(candidate);
    } catch (e) {
      // Stale or duplicate ICE candidates are harmless.
      logDebug(
        'Failed to add remote ICE candidate',
        target: 'stream',
        error: e,
      );
    }
  }

  /// Handles `CoreEvent_StreamEnded` by destroying the WebRTC session and
  /// optionally surfacing a status notice.
  Future<void> handleStreamEnded({
    required String streamId,
    required StreamEndReason reason,
  }) async {
    if (state.streamId != null && state.streamId != streamId) {
      return;
    }

    logInfo(
      'Stream ended',
      target: 'stream',
      fields: <String, dynamic>{'stream_id': streamId, 'reason': reason.name},
    );

    final notice = switch (reason) {
      StreamEndReason.sourceStopped => StreamEndNotice.stopped,
      StreamEndReason.rejected => StreamEndNotice.rejected,
      StreamEndReason.removed => StreamEndNotice.removed,
      StreamEndReason.sourceLeft ||
      StreamEndReason.sourceMoved ||
      StreamEndReason.selfMoved ||
      StreamEndReason.disconnected ||
      StreamEndReason.left => null,
    };

    await closeSession(endNotice: notice);
  }

  /// Toggles remote stream audio mute, restoring the previous non-zero volume.
  Future<void> toggleMute() async {
    await setMuted(!state.isMuted);
  }

  /// Alias for [toggleMute] preserved for existing UI callers.
  Future<void> toggleMuted() => toggleMute();

  /// Sets remote stream audio mute state, preserving the last non-zero volume.
  Future<void> setMuted(bool muted) async {
    if (muted) {
      await setVolume(0.0);
    } else {
      await setVolume(_lastNonZeroVolume > 0.0 ? _lastNonZeroVolume : 1.0);
    }
  }

  /// Sets remote stream playback volume in `[0.0, 1.0]`.
  Future<void> setVolume(double volume) async {
    final normalized = volume.isNaN ? 0.0 : volume.clamp(0.0, 1.0).toDouble();
    if (normalized > 0.0) {
      _lastNonZeroVolume = normalized;
    }
    if (state.volume == normalized && !_syncingVolume && !_volumeSyncDirty) {
      return;
    }
    state = state.copyWith(volume: normalized);
    await _syncRemoteAudioVolume();
  }

  Future<void> _syncRemoteAudioVolume() {
    _volumeSyncDirty = true;
    final inFlight = _volumeSyncFuture;
    if (_syncingVolume && inFlight != null) {
      return inFlight;
    }
    final future = _drainRemoteAudioVolume();
    _volumeSyncFuture = future;
    return future;
  }

  Future<void> _drainRemoteAudioVolume() async {
    _syncingVolume = true;
    try {
      while (_volumeSyncDirty && ref.mounted) {
        _volumeSyncDirty = false;
        final targetVolume = state.volume;
        final generation = _generation;
        final tracks = List<MediaStreamTrack>.of(_remoteAudioTracks);
        if (tracks.isEmpty) {
          continue;
        }
        final bindings = ref.read(webRtcBindingsProvider);
        for (final track in tracks) {
          if (!ref.mounted || _generation != generation || _volumeSyncDirty) {
            break;
          }
          try {
            track.enabled = targetVolume > 0.0;
          } catch (e) {
            _logIgnoredViewerError('toggle_remote_audio_track', e);
          }
          try {
            await bindings.setTrackVolume(targetVolume, track);
          } catch (e) {
            _logIgnoredViewerError('set_remote_audio_volume', e);
          }
        }
      }
    } finally {
      _syncingVolume = false;
      _volumeSyncFuture = null;
    }
  }

  /// Toggles whether the viewer stage occupies OS screen fullscreen.
  Future<void> toggleFullScreen() async {
    await setFullScreen(!state.isFullScreen);
  }

  /// Enters or exits OS screen fullscreen for the active stream viewer.
  Future<void> setFullScreen(bool fullScreen) async {
    if (state.isFullScreen == fullScreen) return;
    if (fullScreen && !state.isActive) return;

    if (fullScreen) {
      _windowWasFullScreenBeforeStream = WindowChrome.fullScreen.value;
      state = state.copyWith(isFullScreen: true);
      if (!_windowWasFullScreenBeforeStream) {
        _changingWindowFullScreen = true;
        try {
          await WindowChrome.setFullScreen(true);
        } finally {
          _changingWindowFullScreen = false;
        }
      }
      return;
    }

    final shouldExitNativeWindow = !_windowWasFullScreenBeforeStream;
    _windowWasFullScreenBeforeStream = false;
    state = state.copyWith(isFullScreen: false);
    if (shouldExitNativeWindow && WindowChrome.fullScreen.value) {
      _changingWindowFullScreen = true;
      try {
        await WindowChrome.setFullScreen(false);
      } finally {
        _changingWindowFullScreen = false;
      }
    }
  }

  /// Toggles visibility of the live stream quality stats HUD across embedded
  /// and fullscreen views.
  void toggleQualityOverlay() {
    setQualityOverlayVisible(!state.showQualityOverlay);
  }

  /// Sets visibility of the live stream quality stats HUD and starts/stops
  /// 1 Hz `getStats()` polling accordingly.
  void setQualityOverlayVisible(bool visible) {
    final effective = visible && state.isActive;
    if (state.showQualityOverlay == effective) {
      _syncQualityStatsPolling();
      return;
    }
    state = state.copyWith(showQualityOverlay: effective);
    _syncQualityStatsPolling();
  }

  /// Pauses quality stats polling when the video surface's `TickerMode` is off.
  void setQualityOverlayTickerEnabled(bool enabled) {
    if (_qualityOverlayTickerEnabled == enabled) return;
    _qualityOverlayTickerEnabled = enabled;
    _syncQualityStatsPolling();
  }

  void _syncQualityStatsPolling() {
    final shouldPoll =
        ref.mounted &&
        state.isActive &&
        state.showQualityOverlay &&
        !_backgroundVideoSuspended &&
        _qualityOverlayTickerEnabled &&
        _peer != null;
    if (!shouldPoll) {
      _qualityStatsTimer?.cancel();
      _qualityStatsTimer = null;
      if (!state.showQualityOverlay || !state.isActive) {
        _lastVideoStatsSample = null;
        if (ref.mounted) {
          ref.read(streamQualityStatsProvider.notifier).clear();
        }
      }
      return;
    }
    if (_qualityStatsTimer != null) return;
    final pollGeneration = _generation;
    unawaited(_pollQualityStats(pollGeneration));
    _qualityStatsTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_pollQualityStats(pollGeneration)),
    );
  }

  Future<void> _pollQualityStats(int generation) async {
    if (_qualityStatsSampling ||
        !_isCurrentGeneration(generation) ||
        !ref.mounted ||
        !state.showQualityOverlay ||
        _backgroundVideoSuspended ||
        !_qualityOverlayTickerEnabled) {
      return;
    }
    final peer = _peer;
    if (peer == null) return;
    _qualityStatsSampling = true;
    try {
      final reports = await peer.getStats();
      if (!_isCurrentGeneration(generation) ||
          !ref.mounted ||
          !state.showQualityOverlay) {
        return;
      }
      final parsed = parseInboundVideoStats(
        reports,
        previous: _lastVideoStatsSample,
        fallbackWidth: _renderer?.videoWidth,
        fallbackHeight: _renderer?.videoHeight,
      );
      _lastVideoStatsSample = parsed.sample;
      ref.read(streamQualityStatsProvider.notifier).update(parsed.stats);
    } catch (e) {
      // Ignore transient getStats errors during renegotiation or teardown.
      _logIgnoredViewerError('get_stats', e);
    } finally {
      _qualityStatsSampling = false;
    }
  }

  /// Clears any transient stream end notice.
  void clearEndNotice() {
    if (state.endNotice == null) return;
    state = state.copyWith(clearEndNotice: true);
  }

  /// Destroys the active `RTCPeerConnection` and `RTCVideoRenderer` immediately.
  Future<void> closeSession({StreamEndNotice? endNotice}) async {
    if (state.streamId != null || _peer != null) {
      logInfo(
        'Closing viewer session',
        target: 'stream',
        fields: <String, dynamic>{
          'stream_id': state.streamId,
          'end_notice': endNotice?.name,
        },
      );
    }
    final closeGeneration = ++_generation;
    final preserveVolume = state.volume;
    final wasFullScreen = state.isFullScreen;
    final shouldExitNativeWindow =
        wasFullScreen && !_windowWasFullScreenBeforeStream;
    _windowWasFullScreenBeforeStream = false;
    await _disposeResources(bumpGeneration: false);
    if (!_isCurrentGeneration(closeGeneration) || !ref.mounted) {
      return;
    }
    state = StreamViewerState(volume: preserveVolume, endNotice: endNotice);
    if (shouldExitNativeWindow && WindowChrome.fullScreen.value) {
      _changingWindowFullScreen = true;
      try {
        await WindowChrome.setFullScreen(false);
      } finally {
        _changingWindowFullScreen = false;
      }
    }
  }

  bool _isCurrentGeneration(int generation) => _generation == generation;

  Future<void> _sendLocalIceCandidate({
    required int generation,
    required String streamId,
    required int targetClid,
    required RTCIceCandidate candidate,
  }) async {
    if (!_isCurrentGeneration(generation)) return;
    final candidateSdp = candidate.candidate;
    if (candidateSdp == null || candidateSdp.isEmpty) return;
    try {
      await ref
          .read(coreSessionProvider)
          .sendStreamIceCandidate(
            streamId: streamId,
            targetClid: targetClid,
            sdp: candidateSdp,
            mid: candidate.sdpMid,
            mLine: candidate.sdpMLineIndex,
          );
    } catch (e) {
      // Ignore late ICE candidate signaling errors if the stream already ended.
      _logIgnoredViewerError('send_local_ice_candidate', e);
    }
  }

  Future<void> _flushPendingLocalCandidates({
    required int generation,
    required String streamId,
    required int targetClid,
  }) async {
    if (_pendingLocalCandidates.isEmpty) return;
    final pending = List<RTCIceCandidate>.of(_pendingLocalCandidates);
    _pendingLocalCandidates.clear();
    for (final candidate in pending) {
      if (!_isCurrentGeneration(generation)) return;
      await _sendLocalIceCandidate(
        generation: generation,
        streamId: streamId,
        targetClid: targetClid,
        candidate: candidate,
      );
    }
  }

  Future<void> _preferCodecOnTransceiver(
    WebRtcBindings bindings,
    RTCRtpTransceiver transceiver, {
    required String preferredMimeType,
  }) async {
    final capabilities = await bindings.getVideoReceiverCapabilities();
    await preferVideoCodecOnTransceiver(
      capabilities: capabilities,
      transceiver: transceiver,
      preferredMimeType: preferredMimeType,
      onError: (e) =>
          logWarn('setCodecPreferences failed', target: 'stream', error: e),
    );
  }

  Future<void> _flushPendingRemoteCandidates(
    int generation,
    RTCPeerConnection peer,
  ) async {
    if (_pendingRemoteCandidates.isEmpty) return;
    final pending = List<RTCIceCandidate>.of(_pendingRemoteCandidates);
    _pendingRemoteCandidates.clear();
    for (final candidate in pending) {
      if (!_isCurrentGeneration(generation)) return;
      try {
        await peer.addCandidate(candidate);
      } catch (e) {
        // Ignore obsolete ICE candidates.
        _logIgnoredViewerError('add_pending_remote_candidate', e);
      }
    }
  }

  Future<void> _registerRemoteAudioTrack(
    int generation,
    MediaStreamTrack track,
  ) async {
    if (!_isCurrentGeneration(generation)) return;
    if (!_remoteAudioTracks.any((existing) => existing.id == track.id)) {
      if (_remoteAudioTracks.isEmpty) {
        logInfo('Remote audio track attached', target: 'stream');
      }
      _remoteAudioTracks.add(track);
    }
    await _syncRemoteAudioVolume();
    if (!_isCurrentGeneration(generation)) return;
  }

  Future<void> _handleRemoteStream(int generation, MediaStream stream) async {
    _clearNegotiationTimer();
    for (final audioTrack in stream.getAudioTracks()) {
      await _registerRemoteAudioTrack(generation, audioTrack);
      if (!_isCurrentGeneration(generation)) return;
    }
    _attachStreamToRenderer(
      generation,
      stream,
      hasVideo: stream.getVideoTracks().isNotEmpty,
    );
  }

  Future<void> _handleRemoteTrack(int generation, RTCTrackEvent event) async {
    _clearNegotiationTimer();
    final track = event.track;
    final isVideoTrack = track.kind == 'video';
    if (track.kind == 'audio') {
      await _registerRemoteAudioTrack(generation, track);
      if (!_isCurrentGeneration(generation)) return;
    }

    if (event.streams.isNotEmpty) {
      final remoteStream = event.streams.first;
      for (final audioTrack in remoteStream.getAudioTracks()) {
        await _registerRemoteAudioTrack(generation, audioTrack);
        if (!_isCurrentGeneration(generation)) return;
      }
      _attachStreamToRenderer(
        generation,
        remoteStream,
        hasVideo: isVideoTrack || remoteStream.getVideoTracks().isNotEmpty,
      );
      return;
    }

    // Fallback when remote peer sends tracks without an MSID stream container.
    var fallback = _fallbackStream;
    if (fallback == null) {
      final created = await ref
          .read(webRtcBindingsProvider)
          .createMediaStream('flspeak-remote-${state.streamId ?? "stream"}');
      if (!_isCurrentGeneration(generation) || !ref.mounted) {
        try {
          await created.dispose();
        } catch (e) {
          _logIgnoredViewerError('dispose_fallback_stream', e);
        }
        return;
      }
      if (_fallbackStream != null) {
        try {
          await created.dispose();
        } catch (e) {
          _logIgnoredViewerError('dispose_fallback_stream', e);
        }
        fallback = _fallbackStream!;
      } else {
        _fallbackStream = created;
        fallback = created;
      }
    }
    await fallback.addTrack(track, addToNative: true);
    if (!_isCurrentGeneration(generation)) return;
    _attachStreamToRenderer(
      generation,
      fallback,
      hasVideo: isVideoTrack || fallback.getVideoTracks().isNotEmpty,
    );
  }

  void _attachStreamToRenderer(
    int generation,
    MediaStream stream, {
    required bool hasVideo,
  }) {
    if (!_isCurrentGeneration(generation)) return;
    final renderer = _renderer;
    if (renderer == null) return;
    _clearNegotiationTimer();
    if (!hasVideo) return;
    if (!state.hasVideo) {
      logInfo(
        'Remote video attached',
        target: 'stream',
        fields: <String, dynamic>{'stream_id': state.streamId},
      );
    }
    _remoteVideoStream = stream;
    if ((!_backgroundVideoSuspended || kIsWeb) &&
        _rendererInitialized &&
        (renderer.srcObject?.id != stream.id || !state.hasVideo)) {
      renderer.srcObject = stream;
    }
    state = state.copyWith(
      isConnecting: false,
      hasVideo: true,
      clearEndNotice: true,
    );
    _syncQualityStatsPolling();
  }

  void _armNegotiationTimer(int generation) {
    _clearNegotiationTimer();
    _negotiationTimer = Timer(defaultStreamNegotiationTimeout, () {
      if (!_isCurrentGeneration(generation)) return;
      unawaited(_failNegotiation(generation, reason: 'timeout'));
    });
  }

  void _clearNegotiationTimer() {
    _negotiationTimer?.cancel();
    _negotiationTimer = null;
  }

  Future<void> _failNegotiation(
    int generation, {
    String reason = 'unknown',
  }) async {
    if (!_isCurrentGeneration(generation)) return;
    final activeStreamId = state.streamId;
    logWarn(
      'Stream negotiation failed',
      target: 'stream',
      fields: <String, dynamic>{
        'stream_id': activeStreamId,
        'reason': reason,
        if (reason == 'timeout')
          'timeout_seconds': defaultStreamNegotiationTimeout.inSeconds,
      },
    );
    await closeSession(endNotice: StreamEndNotice.negotiationFailed);
    if (activeStreamId != null) {
      try {
        await ref
            .read(coreSessionProvider)
            .leaveStream(streamId: activeStreamId);
      } catch (e) {
        // Ignore FFI error if already disconnected.
        logWarn(
          'Failed to leave stream after negotiation failure',
          target: 'stream',
          fields: <String, dynamic>{'stream_id': activeStreamId},
          error: e,
        );
      }
    }
  }

  Future<void> _disposeRendererQuietly(RTCVideoRenderer renderer) async {
    try {
      if (renderer.textureId != null && renderer.srcObject != null) {
        renderer.srcObject = null;
      }
    } catch (e) {
      // Ignore if renderer was not initialized.
      _logIgnoredViewerError('detach_renderer_source', e);
    }
    try {
      await renderer.dispose();
    } catch (e) {
      // Ignore platform disposal errors.
      _logIgnoredViewerError('dispose_renderer', e);
    }
  }

  Future<void> _disposePeerQuietly(RTCPeerConnection peer) async {
    peer.onIceCandidate = null;
    peer.onTrack = null;
    peer.onAddStream = null;
    peer.onConnectionState = null;
    peer.onIceConnectionState = null;
    // Upstream flutter_webrtc C++ erases `peerconnections_` on `close()` and
    // looks it up before erasing `peerconnection_observers_` in `dispose()`.
    // Disposing first then closing clears both maps cleanly across Windows,
    // Linux, macOS, and Android.
    try {
      await peer.dispose();
    } catch (e) {
      // Ignore peer disposal errors.
      _logIgnoredViewerError('dispose_peer', e);
    }
    try {
      await peer.close();
    } catch (e) {
      // Closing an already disposed peer is harmless.
      _logIgnoredViewerError('close_peer', e);
    }
  }

  Future<void> _disposeResources({
    bool updateState = true,
    bool bumpGeneration = true,
  }) async {
    if (bumpGeneration) {
      _generation++;
    }
    _clearNegotiationTimer();
    _qualityStatsTimer?.cancel();
    _qualityStatsTimer = null;
    _lastVideoStatsSample = null;
    _qualityStatsSampling = false;
    if (updateState && ref.mounted) {
      ref.read(streamQualityStatsProvider.notifier).clear();
    }
    _rendererInitialized = false;
    _remoteDescriptionSet = false;
    _answerSent = false;
    final remoteAudioTracks = List<MediaStreamTrack>.of(_remoteAudioTracks);
    _pendingLocalCandidates.clear();
    _pendingRemoteCandidates.clear();
    _remoteAudioTracks.clear();

    final peer = _peer;
    final renderer = _renderer;
    final fallbackStream = _fallbackStream;
    _peer = null;
    _renderer = null;
    _remoteVideoStream = null;
    _fallbackStream = null;

    // Synchronously detach the renderer from state before disposing it so
    // `RTCVideoView` unmounts immediately and never touches a disposed notifier.
    if (updateState &&
        ref.mounted &&
        (state.renderer != null || state.hasVideo || state.isConnecting)) {
      state = state.copyWith(
        clearRenderer: true,
        hasVideo: false,
        isConnecting: false,
      );
    }

    if (remoteAudioTracks.isNotEmpty) {
      final bindings = ref.mounted ? ref.read(webRtcBindingsProvider) : null;
      for (final track in remoteAudioTracks) {
        try {
          track.enabled = false;
        } catch (e) {
          _logIgnoredViewerError('disable_remote_audio_track', e);
        }
        if (bindings != null) {
          try {
            await bindings.setTrackVolume(0.0, track);
          } catch (e) {
            _logIgnoredViewerError('mute_remote_audio_track', e);
          }
        }
        try {
          await track.stop();
        } catch (e) {
          _logIgnoredViewerError('stop_remote_audio_track', e);
        }
      }
    }

    if (peer != null) {
      peer.onIceCandidate = null;
      peer.onTrack = null;
      peer.onAddStream = null;
      peer.onConnectionState = null;
      peer.onIceConnectionState = null;
    }

    if (renderer != null) {
      await _disposeRendererQuietly(renderer);
    }

    if (fallbackStream != null) {
      try {
        for (final track in fallbackStream.getTracks()) {
          await track.stop();
        }
        await fallbackStream.dispose();
      } catch (e) {
        // Ignore fallback stream disposal errors.
        _logIgnoredViewerError('dispose_fallback_stream', e);
      }
    }

    if (peer != null) {
      await _disposePeerQuietly(peer);
    }
  }
}
