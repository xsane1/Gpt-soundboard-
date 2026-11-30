import 'dart:math' as math;
import 'dart:typed_data';

// Original synthesized one-shot sounds. No external recordings or downloads.
const factorySoundNames = <String>[
  'KICK', 'DEEP KICK', 'BASS', 'CLAP',
  'SNARE', 'RIM', 'CLOSED HAT', 'OPEN HAT',
  'LOW TOM', 'MID TOM', 'HIGH TOM', 'COWBELL',
  'DJ HORN', 'AIR HORN', 'CRASH', 'RISER',
];

const _durations = <double>[
  .42, .65, .82, .42, .37, .18, .12, .52,
  .58, .45, .35, .30, .85, 1.1, 1.4, 1.6,
];

Uint8List factorySoundWav(int slot) {
  const rate = 44100;
  const tau = 2 * math.pi;
  final duration = _durations[slot];
  final count = (duration * rate).round();
  final random = math.Random(817 + slot);
  final samples = Float64List(count);
  double low = 0;
  double phase = 0;
  double peak = 0;
  for (var i = 0; i < count; i++) {
    final t = i / rate;
    final noise = random.nextDouble() * 2 - 1;
    low += .13 * (noise - low);
    final high = noise - low;
    final attack = math.min(1.0, t / .003);
    final release = math.min(1.0, (duration - t) / .025);
    double y;
    switch (slot) {
      case 0:
      case 1:
        final deep = slot == 1;
        final hz = (deep ? 43.0 : 56.0) + 115 * math.exp(-t * 38);
        phase += tau * hz / rate;
        y = (.93 * math.sin(phase) + .12 * high * math.exp(-t * 130)) *
            math.exp(-t * (deep ? 5.4 : 10.0));
        break;
      case 2:
        phase += tau * (46 + 18 * math.exp(-t * 12)) / rate;
        y = (.82 * math.sin(phase) + .20 * math.sin(phase * 2) +
            .10 * math.sin(phase * 3)) * math.exp(-t * 3.7);
        break;
      case 3:
        double burst = 0;
        for (final start in [0.0, .012, .024, .037]) {
          if (t >= start) burst += math.exp(-(t - start) * 100);
        }
        final tail = t > .037 ? .5 * math.exp(-(t - .037) * 13) : 0.0;
        y = (.60 * high + .45 * low) * (burst + tail);
        break;
      case 4:
        y = (.72 * high + .32 * low) * math.exp(-t * 13) +
            .42 * math.sin(tau * 185 * t) * math.exp(-t * 23);
        break;
      case 5:
        y = (.6 * math.sin(tau * 820 * t) + .3 * math.sin(tau * 1260 * t) +
            .4 * high) * math.exp(-t * 42);
        break;
      case 6:
      case 7:
      case 14:
        final decay = slot == 6 ? 45.0 : (slot == 7 ? 8.0 : 3.4);
        final metal = math.sin(tau * 3471 * t) * math.sin(tau * 5143 * t) +
            .5 * math.sin(tau * 7139 * t);
        y = (.80 * high + .18 * metal) * math.exp(-t * decay);
        break;
      case 8:
      case 9:
      case 10:
        final base = [92.0, 132.0, 184.0][slot - 8];
        phase += tau * (base + base * .48 * math.exp(-t * 24)) / rate;
        y = (.86 * math.sin(phase) + .18 * math.sin(phase * 1.6) +
            .12 * high * math.exp(-t * 60)) * math.exp(-t * (6 + slot - 8));
        break;
      case 11:
        y = (.55 * math.sin(tau * 562 * t) + .45 * math.sin(tau * 845 * t) +
            .17 * math.sin(tau * 1689 * t)) * math.exp(-t * 12);
        break;
      case 12:
      case 13:
        final air = slot == 13;
        final hz = (air ? 245.0 : 330.0) * (1 + .025 * math.sin(tau * 5 * t)) *
            (1 - .12 * math.exp(-t * 22));
        phase += tau * hz / rate;
        final brass = math.sin(phase) + .47 * math.sin(2 * phase) +
            .28 * math.sin(3 * phase) + .16 * math.sin(5 * phase);
        final second = math.sin(phase * 1.5) + .25 * math.sin(phase * 3);
        final gate = math.min(1.0, t / .045) *
            math.min(1.0, (duration - t) / .13);
        y = (.58 * brass + (air ? .26 : .12) * second + .04 * noise) * gate;
        break;
      default:
        final progress = t / duration;
        phase += tau * (160 + 1900 * progress * progress) / rate;
        y = (.55 * high + .28 * math.sin(phase) + .15 * math.sin(phase * 1.5)) *
            progress * progress;
        break;
    }
    y *= attack * release;
    samples[i] = y;
    peak = math.max(peak, y.abs());
  }
  final data = ByteData(44 + count * 2);
  void tag(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      data.setUint8(offset + i, value.codeUnitAt(i));
    }
  }
  tag(0, 'RIFF');
  data.setUint32(4, 36 + count * 2, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  data.setUint32(40, count * 2, Endian.little);
  final gain = peak > 0 ? 25000 / peak : 0.0;
  for (var i = 0; i < count; i++) {
    data.setInt16(44 + i * 2, (samples[i] * gain).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}
