import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:rocket_flight_viewer/models/flight_data.dart';
import 'package:rocket_flight_viewer/models/flight_sample.dart';
import 'package:rocket_flight_viewer/models/imu_cal.dart';

void main() {
  // A "true" sensor: offsets and per-axis counts/g a real board might have.
  const truth = AccelCal(18, -25, 40, 1031, 1019, 1027);

  List<double> pose(double gx, double gy, double gz, Random r, double noise) {
    final m = sqrt(gx * gx + gy * gy + gz * gz);
    return [
      gx / m * truth.cx + truth.ox + (r.nextDouble() - 0.5) * noise,
      gy / m * truth.cy + truth.oy + (r.nextDouble() - 0.5) * noise,
      gz / m * truth.cz + truth.oz + (r.nextDouble() - 0.5) * noise,
    ];
  }

  test('fit recovers offset and scale from six faces + tilted poses', () {
    final r = Random(1);
    final pts = [
      pose(1, 0, 0, r, 4), pose(-1, 0, 0, r, 4), pose(0, 1, 0, r, 4),
      pose(0, -1, 0, r, 4), pose(0, 0, 1, r, 4), pose(0, 0, -1, r, 4),
      pose(1, 1, 0, r, 4), pose(0, -1, 1, r, 4), pose(-1, 0.3, -1, r, 4),
    ];
    final fit = AccelCal.fit(pts)!;
    expect(fit.cal.ox, closeTo(truth.ox, 3));
    expect(fit.cal.oy, closeTo(truth.oy, 3));
    expect(fit.cal.oz, closeTo(truth.oz, 3));
    expect(fit.cal.cx, closeTo(truth.cx, 3));
    expect(fit.cal.cy, closeTo(truth.cy, 3));
    expect(fit.cal.cz, closeTo(truth.cz, 3));
    expect(fit.rmsErrorG, lessThan(0.005));
  });

  test('fit rejects poses that miss an axis', () {
    final r = Random(2);
    final pts = [
      for (var i = 0; i < 8; i++) pose(1, 0.1 * i, 0.05 * i, r, 2),
    ];
    expect(AccelCal.fit(pts), isNull);
  });

  test('16-byte block round-trips and rejects erased/corrupt blocks', () {
    final b = truth.toBlob();
    expect(b.length, AccelCal.blobSize);
    final back = AccelCal.fromBlob(b)!;
    expect(back.ox, closeTo(truth.ox, 1 / 16));
    expect(back.cz, closeTo(truth.cz, 1 / 32));
    expect(back.calibrated, isTrue);
    expect(AccelCal.fromBlob(AccelCal.clearedBlob), isNull);
    final bad = [...b]..[5] ^= 0x01;
    expect(AccelCal.fromBlob(bad), isNull);
  });

  test('pad gyro bias comes from resting pre-launch samples only', () {
    FlightSample s(int t, int az, int gx) => FlightSample(
        timeMs: t, rawPress: 3400000, accelX: 0, accelY: 0, accelZ: az,
        gyroX: gx, gyroY: -3, gyroZ: 7);
    final samples = [
      for (var i = -10; i < 0; i++) s(i * 20, 1025, 12), // resting, bias 12
      s(0, 5000, 400), s(20, 5000, 400),                   // boost
    ];
    final meta = FlightMetadata(
        fastPeriodMs: 20, slowPeriodMs: 1000, fastCount: 2, totalCount: 12,
        preLaunchCount: 10, preLaunchGyro: true);
    final d = FlightData.calibrated(metadata: meta, samples: samples);
    expect(d.imu.gyroBias!.bx, closeTo(12, 1e-9));
    expect(d.samples.first.gxDps, closeTo(0, 1e-9));
    expect(d.samples.last.gxDps, closeTo((400 - 12) * gyroDpsPerLsb, 1e-9));

    // Hand-held before a toss: the gyro swings — no bias, not hand motion.
    final r = Random(3);
    final shaky = [
      for (var i = -10; i < 0; i++) s(i * 20, 1025, 400 + r.nextInt(2000) - 1000),
      s(0, 5000, 400), s(20, 5000, 400),
    ];
    expect(FlightData.calibrated(metadata: meta, samples: shaky).imu.gyroBias, isNull);

    // Older firmware: no flag → no bias, gyro at datasheet scale.
    final old = FlightData.calibrated(
        metadata: FlightMetadata(
            fastPeriodMs: 20, slowPeriodMs: 1000, fastCount: 2, totalCount: 12,
            preLaunchCount: 10),
        samples: samples);
    expect(old.imu.gyroBias, isNull);
    expect(old.samples.last.gxDps, closeTo(400 * gyroDpsPerLsb, 1e-9));
  });
}
