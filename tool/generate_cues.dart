import 'dart:io';

/// Generates a cohesive set of rounded, airy UI sound cues (.ogg) via FFmpeg.
///
/// Usage:
///   dart run tool/generate_cues.dart
///   dart run tool/generate_cues.dart --out=assets/sounds --codec=opus
///   dart run tool/generate_cues.dart --out=assets/sounds --codec=vorbis
Future<void> main(List<String> args) async {
  var outputDir = 'assets/sounds';
  var codec = 'opus';

  for (final arg in args) {
    if (arg == '-h' || arg == '--help') {
      _printUsage();
      return;
    } else if (arg.startsWith('--out=')) {
      outputDir = arg.substring('--out='.length);
    } else if (arg.startsWith('--codec=')) {
      codec = arg.substring('--codec='.length).toLowerCase();
    } else {
      stderr.writeln('Unknown argument: $arg');
      _printUsage();
      exitCode = 64;
      return;
    }
  }

  if (codec != 'opus' && codec != 'vorbis') {
    stderr.writeln('Unsupported codec "$codec". Use "opus" or "vorbis".');
    exitCode = 64;
    return;
  }

  if (!await _hasFfmpeg()) {
    stderr.writeln('Error: ffmpeg not found in PATH.');
    exitCode = 1;
    return;
  }

  final dir = Directory(outputDir);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }

  stdout.writeln(
    'Generating ${_cues.length} cues into "$outputDir" ($codec)...',
  );

  for (final cue in _cues) {
    final ok = await _renderCue(cue: cue, outputDir: dir.path, codec: codec);
    if (!ok) {
      exitCode = 1;
      return;
    }
  }

  stdout.writeln('Done.');
}

void _printUsage() {
  stdout.writeln('''
Usage: dart run tool/generate_cues.dart [options]

Options:
  --out=<dir>       Output directory (default: assets/sounds)
  --codec=<name>    Audio codec: opus (default) or vorbis
  -h, --help        Show this help message
''');
}

Future<bool> _hasFfmpeg() async {
  try {
    final result = await Process.run('ffmpeg', const ['-version']);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

Future<bool> _renderCue({
  required _CueSpec cue,
  required String outputDir,
  required String codec,
}) async {
  final expr = cue.notes.map(_noteExpr).join('+');
  final fadeStart = cue.durationSec - cue.fadeOutSec;
  final outPath = '$outputDir${Platform.pathSeparator}${cue.name}.ogg';

  // Dry center stays mono-safe while asymmetric stereo reflections add airy space.
  final filterComplex =
      '[0:a]highpass=f=60,lowpass=f=${_fmt(cue.lowpassHz)},asplit=2[l][r];'
      '[l]aecho=0.82:0.80:${cue.echoLeft}[el];'
      '[r]aecho=0.82:0.80:${cue.echoRight}[er];'
      '[el][er]amerge=inputs=2,'
      'afade=t=out:st=${_fmt(fadeStart)}:d=${_fmt(cue.fadeOutSec)}[out]';

  final codecArgs = codec == 'opus'
      ? const [
          '-c:a',
          'libopus',
          '-b:a',
          '64k',
          '-vbr',
          'on',
          '-application',
          'audio',
        ]
      : const ['-c:a', 'libvorbis', '-q:a', '5'];

  final result = await Process.run('ffmpeg', [
    '-y',
    '-hide_banner',
    '-loglevel',
    'error',
    '-f',
    'lavfi',
    '-i',
    "aevalsrc='$expr':s=48000:d=${_fmt(cue.durationSec)}",
    '-filter_complex',
    filterComplex,
    '-map',
    '[out]',
    '-ac',
    '2',
    '-ar',
    '48000',
    ...codecArgs,
    outPath,
  ]);

  if (result.exitCode != 0) {
    stderr.writeln('Failed to render ${cue.name}.ogg:');
    stderr.writeln(result.stderr);
    return false;
  }

  stdout.writeln('  [ok] $outPath');
  return true;
}

String _noteExpr(_NoteSpec n) {
  final d = _fmt(n.delaySec);
  final f0 = _fmt(n.startHz);
  final f1 = _fmt(n.endHz);
  final tp = _fmt(n.glideSec);
  final td = _fmt(n.decaySec);
  final ta = _fmt(n.attackSec);
  final g = _fmt(n.gain);
  final h2 = _fmt(n.harmonic2);

  final u = 'max(0,t-$d)';
  final ph = (n.startHz - n.endHz).abs() < 1e-6 && n.overtoneDecaySec != null
      ? '2*PI*$f1*$u'
      : '2*PI*($f1*$u+($f0-$f1)*$tp*(1-exp(-$u/$tp)))';
  final otd = n.overtoneDecaySec;
  if (otd == null && n.harmonic3 == 0) {
    return '$g*(1-exp(-$u/$ta))*exp(-$u/$td)*(sin($ph)+$h2*sin(2*($ph)))';
  }
  final oEnv = otd != null ? 'exp(-$u/${_fmt(otd)})*' : '';
  final partials = <String>['sin($ph)'];
  if (n.harmonic2 > 0) partials.add('$h2*${oEnv}sin(2*($ph))');
  if (n.harmonic3 > 0) partials.add('${_fmt(n.harmonic3)}*${oEnv}sin(3*($ph))');
  return '$g*(1-exp(-$u/$ta))*exp(-$u/$td)*(${partials.join('+')})';
}

String _fmt(double value) {
  final text = value.toStringAsFixed(6);
  return text.replaceFirst(RegExp(r'\.?0+$'), '');
}

class _NoteSpec {
  const _NoteSpec({
    required this.delaySec,
    required this.startHz,
    required this.endHz,
    required this.glideSec,
    required this.decaySec,
    required this.gain,
    this.attackSec = 0.007,
    this.harmonic2 = 0.05,
    this.harmonic3 = 0,
    this.overtoneDecaySec,
  });

  final double delaySec;
  final double startHz;
  final double endHz;
  final double glideSec;
  final double decaySec;
  final double gain;
  final double attackSec;
  final double harmonic2;
  final double harmonic3;
  final double? overtoneDecaySec;
}

class _CueSpec {
  const _CueSpec({
    required this.name,
    required this.notes,
    required this.durationSec,
    required this.fadeOutSec,
    required this.lowpassHz,
    required this.echoLeft,
    required this.echoRight,
  });

  final String name;
  final List<_NoteSpec> notes;
  final double durationSec;
  final double fadeOutSec;
  final double lowpassHz;
  final String echoLeft;
  final String echoRight;
}

// Airy stereo space presets (delays in ms : reflection gains)
const _airLushL = '28|67|115:0.26|0.15|0.08';
const _airLushR = '39|88|142:0.24|0.13|0.07';

const _airWideL = '24|56:0.24|0.13';
const _airWideR = '33|73:0.22|0.11';

const _airOpenL = '22|49:0.20|0.10';
const _airOpenR = '29|63:0.18|0.09';

const _airSoftL = '18|41:0.13|0.06';
const _airSoftR = '25|53:0.12|0.05';

const _cues = <_CueSpec>[
  // 1. Connect / Disconnect (\/ vs /\)
  _CueSpec(
    name: 'connect',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 554,
        endHz: 523.25,
        glideSec: 0.032,
        decaySec: 0.085,
        gain: 0.36,
        attackSec: 0.008,
        harmonic2: 0.06,
      ),
      _NoteSpec(
        delaySec: 0.095,
        startHz: 659,
        endHz: 783.99,
        glideSec: 0.038,
        decaySec: 0.135,
        gain: 0.39,
        attackSec: 0.008,
        harmonic2: 0.05,
      ),
    ],
    durationSec: 0.60,
    fadeOutSec: 0.10,
    lowpassHz: 5400,
    echoLeft: _airWideL,
    echoRight: _airWideR,
  ),
  _CueSpec(
    name: 'disconnect',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 720,
        endHz: 783.99,
        glideSec: 0.032,
        decaySec: 0.08,
        gain: 0.36,
        attackSec: 0.008,
        harmonic2: 0.05,
      ),
      _NoteSpec(
        delaySec: 0.10,
        startHz: 659.25,
        endHz: 523.25,
        glideSec: 0.042,
        decaySec: 0.13,
        gain: 0.38,
        attackSec: 0.008,
        harmonic2: 0.04,
      ),
    ],
    durationSec: 0.56,
    fadeOutSec: 0.09,
    lowpassHz: 2900,
    echoLeft: _airSoftL,
    echoRight: _airSoftR,
  ),

  // 2. Channel Join / Leave (\/ vs /\)
  _CueSpec(
    name: 'channel_join',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 690,
        endHz: 659.25,
        glideSec: 0.024,
        decaySec: 0.055,
        gain: 0.35,
        attackSec: 0.007,
        harmonic2: 0.05,
      ),
      _NoteSpec(
        delaySec: 0.068,
        startHz: 784,
        endHz: 880,
        glideSec: 0.028,
        decaySec: 0.085,
        gain: 0.38,
        attackSec: 0.007,
        harmonic2: 0.05,
      ),
    ],
    durationSec: 0.46,
    fadeOutSec: 0.08,
    lowpassHz: 5800,
    echoLeft: _airOpenL,
    echoRight: _airOpenR,
  ),
  _CueSpec(
    name: 'channel_leave',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 830,
        endHz: 880,
        glideSec: 0.024,
        decaySec: 0.055,
        gain: 0.35,
        attackSec: 0.007,
        harmonic2: 0.04,
      ),
      _NoteSpec(
        delaySec: 0.068,
        startHz: 740,
        endHz: 659.25,
        glideSec: 0.028,
        decaySec: 0.08,
        gain: 0.36,
        attackSec: 0.007,
        harmonic2: 0.04,
      ),
    ],
    durationSec: 0.44,
    fadeOutSec: 0.08,
    lowpassHz: 3300,
    echoLeft: _airSoftL,
    echoRight: _airSoftR,
  ),

  // 3. Mic Unmute / Mute (/ vs \)
  _CueSpec(
    name: 'mic_unmute',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 440,
        endHz: 440,
        glideSec: 0.02,
        decaySec: 0.032,
        gain: 0.35,
        attackSec: 0.006,
        harmonic2: 0.08,
      ),
      _NoteSpec(
        delaySec: 0.048,
        startHz: 587,
        endHz: 659.25,
        glideSec: 0.02,
        decaySec: 0.048,
        gain: 0.38,
        attackSec: 0.006,
        harmonic2: 0.08,
      ),
    ],
    durationSec: 0.34,
    fadeOutSec: 0.06,
    lowpassHz: 4600,
    echoLeft: _airOpenL,
    echoRight: _airOpenR,
  ),
  _CueSpec(
    name: 'mic_mute',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 659.25,
        endHz: 659.25,
        glideSec: 0.02,
        decaySec: 0.032,
        gain: 0.35,
        attackSec: 0.006,
        harmonic2: 0.07,
      ),
      _NoteSpec(
        delaySec: 0.048,
        startHz: 500,
        endHz: 440,
        glideSec: 0.02,
        decaySec: 0.045,
        gain: 0.36,
        attackSec: 0.006,
        harmonic2: 0.05,
      ),
    ],
    durationSec: 0.32,
    fadeOutSec: 0.06,
    lowpassHz: 2100,
    echoLeft: _airSoftL,
    echoRight: _airSoftR,
  ),

  // 4. Speaker Unmute / Mute (/ vs \)
  _CueSpec(
    name: 'speaker_unmute',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 329.63,
        endHz: 329.63,
        glideSec: 0.02,
        decaySec: 0.042,
        gain: 0.38,
        attackSec: 0.007,
        harmonic2: 0.07,
      ),
      _NoteSpec(
        delaySec: 0.058,
        startHz: 440,
        endHz: 523.25,
        glideSec: 0.024,
        decaySec: 0.068,
        gain: 0.40,
        attackSec: 0.007,
        harmonic2: 0.07,
      ),
    ],
    durationSec: 0.38,
    fadeOutSec: 0.07,
    lowpassHz: 4300,
    echoLeft: _airOpenL,
    echoRight: _airOpenR,
  ),
  _CueSpec(
    name: 'speaker_mute',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 523.25,
        endHz: 523.25,
        glideSec: 0.02,
        decaySec: 0.042,
        gain: 0.38,
        attackSec: 0.007,
        harmonic2: 0.06,
      ),
      _NoteSpec(
        delaySec: 0.058,
        startHz: 392,
        endHz: 329.63,
        glideSec: 0.024,
        decaySec: 0.065,
        gain: 0.39,
        attackSec: 0.007,
        harmonic2: 0.04,
      ),
    ],
    durationSec: 0.36,
    fadeOutSec: 0.07,
    lowpassHz: 1450,
    echoLeft: _airSoftL,
    echoRight: _airSoftR,
  ),

  // 5. Poke (bouncy twin droplet)
  _CueSpec(
    name: 'poke',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 480,
        endHz: 820,
        glideSec: 0.025,
        decaySec: 0.042,
        gain: 0.38,
        attackSec: 0.006,
        harmonic2: 0.04,
      ),
      _NoteSpec(
        delaySec: 0.098,
        startHz: 560,
        endHz: 980,
        glideSec: 0.025,
        decaySec: 0.058,
        gain: 0.40,
        attackSec: 0.006,
        harmonic2: 0.04,
      ),
    ],
    durationSec: 0.48,
    fadeOutSec: 0.08,
    lowpassHz: 5500,
    echoLeft: _airOpenL,
    echoRight: _airOpenR,
  ),

  // 6. Direct Message Received (silky airy chime)
  _CueSpec(
    name: 'dm_receive',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 587.33,
        endHz: 587.33,
        glideSec: 0.02,
        decaySec: 0.11,
        gain: 0.34,
        attackSec: 0.009,
        harmonic2: 0.06,
      ),
      _NoteSpec(
        delaySec: 0.09,
        startHz: 880,
        endHz: 880,
        glideSec: 0.02,
        decaySec: 0.16,
        gain: 0.36,
        attackSec: 0.009,
        harmonic2: 0.07,
      ),
    ],
    durationSec: 0.66,
    fadeOutSec: 0.12,
    lowpassHz: 6200,
    echoLeft: _airWideL,
    echoRight: _airWideR,
  ),

  // 7. Screen Share Start / Join / Stop (Velvet Arp — Fmaj9 harp sweep & ripple)
  _CueSpec(
    name: 'stream_start',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 349.23,
        endHz: 349.23,
        glideSec: 0.025,
        decaySec: 0.36,
        gain: 0.16,
        attackSec: 0.026,
        harmonic2: 0.06,
        overtoneDecaySec: 0.10,
      ),
      _NoteSpec(
        delaySec: 0.028,
        startHz: 523.25,
        endHz: 523.25,
        glideSec: 0.025,
        decaySec: 0.16,
        gain: 0.20,
        attackSec: 0.007,
        harmonic2: 0.10,
        harmonic3: 0.04,
        overtoneDecaySec: 0.06,
      ),
      _NoteSpec(
        delaySec: 0.082,
        startHz: 659.25,
        endHz: 659.25,
        glideSec: 0.025,
        decaySec: 0.18,
        gain: 0.19,
        attackSec: 0.007,
        harmonic2: 0.10,
        harmonic3: 0.04,
        overtoneDecaySec: 0.06,
      ),
      _NoteSpec(
        delaySec: 0.136,
        startHz: 783.99,
        endHz: 783.99,
        glideSec: 0.025,
        decaySec: 0.22,
        gain: 0.18,
        attackSec: 0.007,
        harmonic2: 0.09,
        overtoneDecaySec: 0.07,
      ),
      _NoteSpec(
        delaySec: 0.192,
        startHz: 880,
        endHz: 880,
        glideSec: 0.025,
        decaySec: 0.32,
        gain: 0.20,
        attackSec: 0.009,
        harmonic2: 0.08,
        harmonic3: 0.03,
        overtoneDecaySec: 0.08,
      ),
    ],
    durationSec: 1.04,
    fadeOutSec: 0.20,
    lowpassHz: 6200,
    echoLeft: _airLushL,
    echoRight: _airLushR,
  ),
  _CueSpec(
    name: 'stream_join',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 523.25,
        endHz: 523.25,
        glideSec: 0.025,
        decaySec: 0.11,
        gain: 0.23,
        attackSec: 0.006,
        harmonic2: 0.10,
        overtoneDecaySec: 0.05,
      ),
      _NoteSpec(
        delaySec: 0.058,
        startHz: 783.99,
        endHz: 783.99,
        glideSec: 0.025,
        decaySec: 0.15,
        gain: 0.22,
        attackSec: 0.006,
        harmonic2: 0.09,
        overtoneDecaySec: 0.06,
      ),
      _NoteSpec(
        delaySec: 0.116,
        startHz: 880,
        endHz: 880,
        glideSec: 0.025,
        decaySec: 0.23,
        gain: 0.21,
        attackSec: 0.008,
        harmonic2: 0.07,
        overtoneDecaySec: 0.07,
      ),
    ],
    durationSec: 0.82,
    fadeOutSec: 0.16,
    lowpassHz: 6000,
    echoLeft: _airWideL,
    echoRight: _airWideR,
  ),
  _CueSpec(
    name: 'stream_stop',
    notes: [
      _NoteSpec(
        delaySec: 0,
        startHz: 880,
        endHz: 880,
        glideSec: 0.025,
        decaySec: 0.12,
        gain: 0.20,
        attackSec: 0.007,
        harmonic2: 0.08,
        overtoneDecaySec: 0.05,
      ),
      _NoteSpec(
        delaySec: 0.062,
        startHz: 783.99,
        endHz: 783.99,
        glideSec: 0.025,
        decaySec: 0.14,
        gain: 0.19,
        attackSec: 0.007,
        harmonic2: 0.07,
        overtoneDecaySec: 0.05,
      ),
      _NoteSpec(
        delaySec: 0.126,
        startHz: 659.25,
        endHz: 659.25,
        glideSec: 0.025,
        decaySec: 0.17,
        gain: 0.19,
        attackSec: 0.007,
        harmonic2: 0.06,
        overtoneDecaySec: 0.06,
      ),
      _NoteSpec(
        delaySec: 0.192,
        startHz: 523.25,
        endHz: 523.25,
        glideSec: 0.025,
        decaySec: 0.26,
        gain: 0.20,
        attackSec: 0.010,
        harmonic2: 0.05,
        overtoneDecaySec: 0.07,
      ),
      _NoteSpec(
        delaySec: 0.200,
        startHz: 349.23,
        endHz: 349.23,
        glideSec: 0.025,
        decaySec: 0.30,
        gain: 0.15,
        attackSec: 0.020,
        harmonic2: 0.04,
        overtoneDecaySec: 0.08,
      ),
    ],
    durationSec: 0.96,
    fadeOutSec: 0.18,
    lowpassHz: 2900,
    echoLeft: _airOpenL,
    echoRight: _airOpenR,
  ),
];
