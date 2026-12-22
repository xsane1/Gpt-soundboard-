import '../lib/pad_effects.dart';

void check(bool condition, String description) {
  if (!condition) throw StateError(description);
}

void main() {
  const defaults = PadEffects();
  check(defaults.isDefault && defaults.gains.length == 7, 'Flat seven-band defaults');
  final old = PadEffects.fromJson({
    'pitch': -3.5, 'speed': 1.3, 'bass': 6.0, 'mid': -4.0, 'treble': 2.0,
  });
  check(old.pitch == -3.5 && old.speed == 1.3, 'Legacy pitch/speed changed');
  check(old.gains[0] > 0 && old.gains[1] > 0 &&
      old.gains[3] < 0 && old.gains[4] < 0 && old.gains[6] > 0,
      'Legacy EQ migration lost its direction');
  check(PadEffects.fromJson(old.toJson()).sameAs(old), 'Migrated settings changed after reload');
  final custom = PadEffects.withGains(pitch: 2, speed: .8,
    gains: [9, -9, 6, -6, 3, -3, 1]);
  check(PadEffects.fromJson(custom.toJson()).sameAs(custom), 'Seven-band save/restore failed');
  final all = custom.gains;
  all[6] = 0;
  check(custom.gains[6] == 1, 'Editor draft changed saved settings');
  final last = PadEffects.withGains(pitch: custom.pitch, speed: custom.speed, gains: all);
  check(!last.sameAs(custom), 'Last band was ignored by change detection');
  final malformed = PadEffects.fromJson({'eq7': [double.nan, 50, -50, null, 'bad', 1, -2]});
  check(malformed.eq == (0.0, 9.0, -9.0, 0.0, 0.0, 1.0, -2.0),
    'Invalid EQ gains were not clamped');
  check(PadEffects.fromJson({'bass': 0, 'mid': 0, 'treble': 0}).isDefault,
    'Legacy flat EQ changed volume');
  print('Seven-band pad settings: migration, bounds, immutable snapshots and save/restore passed.');
}
