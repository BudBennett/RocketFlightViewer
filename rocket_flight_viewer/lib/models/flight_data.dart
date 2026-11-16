import 'dart:math';

import 'flight_sample.dart';
import 'imu_cal.dart';

class FlightMetadata {
  final int fastPeriodMs;
  final int slowPeriodMs;
  final int fastCount;
  final int totalCount;
  final int preLaunchCount;       // samples before t=0 (launch detect), always at 20ms period
  final int groundRawPress;       // baro pressure snapshot at arm time; 0 = not available
  final int groundRawTemp;        // baro temperature snapshot at arm time; 0 = not available
  final double actualFastPeriodMs; // 0.0 = not available (no correction data)
  final int? flightNumber;         // 1-based position in payload memory at download; null = from CSV
  final String? fingerprint;       // StoredFlight.fingerprint at download — "already saved" tracking
  final int baroType;               // 1=LPS22HB, 2=BMP581; defaults to LPS22HB for files predating this field
  final bool preLaunchGyro;         // pre-launch records carry real gyro (fw 2.2.0+ header flag)

  const FlightMetadata({
    required this.fastPeriodMs,
    required this.slowPeriodMs,
    required this.fastCount,
    required this.totalCount,
    this.preLaunchCount = 0,
    this.groundRawPress = 0,
    this.groundRawTemp = 0,
    this.actualFastPeriodMs = 0.0,
    this.flightNumber,
    this.fingerprint,
    this.baroType = 1,
    this.preLaunchGyro = false,
  });
}

class FlightData {
  final FlightMetadata metadata;
  final List<FlightSample> samples;

  const FlightData({required this.metadata, required this.samples});

  /// Builds a flight from raw samples: applies [accel] (the payload's stored
  /// calibration, or nominal) and the gyro bias measured on the pad — the
  /// average of the resting pre-launch samples before ignition. Raw counts
  /// in the samples are never changed.
  factory FlightData.calibrated({
    required FlightMetadata metadata,
    required List<FlightSample> samples,
    AccelCal accel = AccelCal.nominal,
  }) {
    final withAccel = FlightData(
        metadata: metadata,
        samples: [for (final s in samples) s.withImu(ImuCal(accel))]);
    final bias = withAccel._padGyroBias();
    if (bias == null) return withAccel;
    final imu = ImuCal(accel, bias);
    return FlightData(
        metadata: metadata, samples: [for (final s in samples) s.withImu(imu)]);
  }

  static const _minBiasSamples = 5;
  // The pre-launch average is only a bias if the payload was really still
  // (on a rail). Hand-held before a toss it swings by tens of dps — then
  // the "bias" is just hand motion, so report none rather than subtract it.
  static const _maxBiasStdDps = 2.0;

  GyroBias? _padGyroBias() {
    if (!metadata.preLaunchGyro) return null;
    final n = min(metadata.preLaunchCount, samples.length);
    final ign = ignitionOffsetMs;
    final used = [
      for (var i = 0; i < n; i++)
        if (samples[i].timeMs < ign && samples[i].accelMagG < restingAccelMagGMax)
          samples[i]
    ];
    if (used.length < _minBiasSamples) return null;
    final maxStd = _maxBiasStdDps / gyroDpsPerLsb;
    double? meanIfStill(int Function(FlightSample) f) {
      final m = used.fold<double>(0, (a, s) => a + f(s)) / used.length;
      final v = used.fold<double>(0, (a, s) => a + (f(s) - m) * (f(s) - m)) / used.length;
      return sqrt(v) <= maxStd ? m : null;
    }
    final x = meanIfStill((s) => s.gyroX);
    final y = meanIfStill((s) => s.gyroY);
    final z = meanIfStill((s) => s.gyroZ);
    if (x == null || y == null || z == null) return null;
    return GyroBias(x, y, z);
  }

  /// The calibration applied to this flight's samples.
  ImuCal get imu => samples.isEmpty ? ImuCal.nominal : samples.first.imu;

  bool get isEmpty => samples.isEmpty;

  // Below this, the IMU is still reading resting gravity, not ignition
  // vibration or real motion. Deliberately well under the lowest possible
  // configured launch threshold (CONFIG_THR_MG_MIN = 500mg net -> 1.5g
  // total), so it never excludes a genuinely-resting sample for any valid
  // device configuration, while still catching real disturbance (ignition
  // vibration measured 1.7-3.3g in the tail of a real pre-launch buffer).
  static const double restingAccelMagGMax = 1.3;

  // Ground reference pressure ("launch altitude"): average of the pre-launch
  // ring-buffer samples (~500ms immediately before launch) to average out
  // single-sample baro noise. Excludes any sample that already shows motion
  // — the firmware's multi-sample launch-confirm latches a few samples after
  // the IMU first sees ignition vibration, so the tail of the buffer can be
  // already-disturbed even though it's still labelled "pre-launch". This is
  // the one canonical reference every altitude calculation (stats, chart,
  // CSV) must use — falls back to the arm-time metadata snapshot, then the
  // first sample, if no clean pre-launch samples are available.
  int get groundRawPress {
    final n = metadata.preLaunchCount < samples.length
        ? metadata.preLaunchCount
        : samples.length;
    final resting =
        samples.take(n).where((s) => s.accelMagG < restingAccelMagGMax);
    if (resting.isNotEmpty) {
      final sum = resting.fold<int>(0, (acc, s) => acc + s.rawPress);
      return (sum / resting.length).round();
    }
    if (metadata.groundRawPress != 0) return metadata.groundRawPress;
    return samples.isNotEmpty ? samples.first.rawPress : 0;
  }

  // True ignition offset, in ms relative to the firmware's launch-confirm
  // instant (t=0) — always <= 0. The firmware declares t=0 once accel has
  // been above threshold for launch_confirm_samples consecutive samples,
  // which lags the real onset of motion; real ignition is found by scanning
  // the pre-launch buffer forward with a two-threshold (hysteresis) rule:
  // a candidate is (re)armed only on crossing restingAccelMagGMax (clearly
  // above resting noise, so a flat/quiet buffer never picks an arbitrary
  // early point), then reset if it later dips back below 1g/unity (real
  // sustained thrust shouldn't crash back to bare gravity). The last
  // candidate standing at t=0 is true ignition. Falls back to 0 (no
  // adjustment) if no candidate survives, e.g. a flat pre-launch buffer with
  // no detectable disturbance.
  int get ignitionOffsetMs {
    final preLaunchCount = metadata.preLaunchCount < samples.length
        ? metadata.preLaunchCount
        : samples.length;
    int? candidateMs;
    for (int i = 0; i < preLaunchCount; i++) {
      final g = samples[i].accelMagG;
      if (g < 1.0) {
        candidateMs = null;
      } else if (candidateMs == null && g >= restingAccelMagGMax) {
        candidateMs = samples[i].timeMs;
      }
    }
    return candidateMs ?? 0;
  }

  // Sample time, in seconds, relative to true ignition rather than the
  // firmware's t=0 — see ignitionOffsetMs.
  double shiftedTimeSec(FlightSample s) => (s.timeMs - ignitionOffsetMs) / 1000.0;
}
