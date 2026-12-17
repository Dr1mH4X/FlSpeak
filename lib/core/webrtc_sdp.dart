import 'package:flutter_webrtc/flutter_webrtc.dart';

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
