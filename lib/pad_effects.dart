// Immutable per-pad audio settings; frequency order is shared with the native DSP.
typedef EqBands = (double, double, double, double, double, double, double);

class PadEffects {
  static const frequencies = [63, 125, 250, 500, 1500, 4000, 10000];
  static const flatEq = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
  const PadEffects({this.pitch = 0, this.speed = 1, this.eq = flatEq});
  final double pitch, speed;
  final EqBands eq;

  // Return a fresh list for Flutter's editor and the method channel.
  List<double> get gains => [eq.$1, eq.$2, eq.$3, eq.$4, eq.$5, eq.$6, eq.$7];
  bool get hasEq => eq != flatEq;
  bool get isDefault => !hasEq && pitch == 0 && speed == 1;
  bool sameAs(PadEffects other) =>
      pitch == other.pitch && speed == other.speed && eq == other.eq;

  static double number(dynamic n, double fallback, double low, double high) =>
      n is num && n.isFinite ? n.toDouble().clamp(low, high).toDouble() : fallback;
  static double _gain(dynamic n) => number(n, 0, -9, 9);

  factory PadEffects.withGains({required double pitch, required double speed,
      required List<double> gains}) {
    if (gains.length != frequencies.length) throw ArgumentError('Expected seven EQ gains');
    return PadEffects(pitch: number(pitch, 0, -12, 12),
      speed: number(speed, 1, .5, 2),
      eq: (_gain(gains[0]), _gain(gains[1]), _gain(gains[2]), _gain(gains[3]),
        _gain(gains[4]), _gain(gains[5]), _gain(gains[6])));
  }

  factory PadEffects.fromJson(dynamic data) {
    if (data is! Map) return const PadEffects();
    final pitch = number(data['pitch'], 0, -12, 12);
    final speed = number(data['speed'], 1, .5, 2);
    final bands = data['eq7'];
    if (bands is List && bands.length == frequencies.length) {
      return PadEffects.withGains(pitch: pitch, speed: speed,
        gains: bands.map(_gain).toList());
    }
    // Version 1 stored a broad bass/mid/treble curve. Approximate its shape
    // with the new, narrower bands without stacking full gain at adjacent
    // centres. Preserve tempo and pitch exactly, including exported backups.
    final bass = _gain(data['bass']);
    final mid = _gain(data['mid']);
    final treble = _gain(data['treble']);
    return PadEffects.withGains(pitch: pitch, speed: speed,
      gains: [bass * .87, bass * .87, mid * .43 + bass * .12,
        mid * .87, mid * .90, treble * .32, treble * .95]);
  }

  Map<String, dynamic> toJson() => {'pitch': pitch, 'speed': speed, 'eq7': gains};
}
