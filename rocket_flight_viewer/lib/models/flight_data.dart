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

  // A sample-to-sample gyro change above this ends a still stretch. Resting
  // noise changes by ~0.2 dps per sample; the igniter jolt ~160 ms before
  // thrust on the 2026-11-30 A8-3 flight jumped by ~40 dps.
  static const _maxStillStepDps = 3.0;

  /// Sample indices [start, end) of the longest stretch before ignition in
  /// which the payload sat still on the pad: every sample below
  /// [restingAccelMagGMax], no gyro jump above [_maxStillStepDps] between
  /// neighbours, at least [_minBiasSamples] long and per-axis gyro std within
  /// [_maxBiasStdDps]. A tie goes to the later stretch (closer to launch).
  /// Null when there is none (hand toss, or no pre-launch gyro). Using only
  /// this stretch keeps the igniter jolt just before thrust out of the pad
  /// gyro bias and the pad "up" direction.
  (int, int)? get padStillRange {
    if (!metadata.preLaunchGyro) return null;
    final n = min(metadata.preLaunchCount, samples.length);
    final ign = ignitionOffsetMs;
    final maxStep = _maxStillStepDps / gyroDpsPerLsb;
    bool jump(FlightSample a, FlightSample b) =>
        (a.gyroX - b.gyroX).abs() > maxStep ||
        (a.gyroY - b.gyroY).abs() > maxStep ||
        (a.gyroZ - b.gyroZ).abs() > maxStep;
    var bestS = 0, bestE = 0, runS = -1;
    for (var i = 0; i <= n; i++) {
      final resting = i < n &&
          samples[i].timeMs < ign &&
          samples[i].accelMagG < restingAccelMagGMax;
      final breaks = !resting || (runS >= 0 && jump(samples[i], samples[i - 1]));
      if (breaks) {
        if (runS >= 0 && i - runS >= bestE - bestS) {
          bestS = runS;
          bestE = i;
        }
        runS = resting ? i : -1;
      } else if (runS < 0) {
        runS = i;
      }
    }
    final len = bestE - bestS;
    if (len < _minBiasSamples) return null;
    final maxStd = _maxBiasStdDps / gyroDpsPerLsb;
    bool still(int Function(FlightSample) f) {
      var m = 0.0;
      for (var i = bestS; i < bestE; i++) {
        m += f(samples[i]);
      }
      m /= len;
      var v = 0.0;
      for (var i = bestS; i < bestE; i++) {
        v += (f(samples[i]) - m) * (f(samples[i]) - m);
      }
      return sqrt(v / len) <= maxStd;
    }
    if (!still((s) => s.gyroX) || !still((s) => s.gyroY) || !still((s) => s.gyroZ)) {
      return null;
    }
    return (bestS, bestE);
  }

  /// Mean calibrated accel (g, payload frame) over [padStillRange] — gravity
  /// on the pad — or null when there is no still stretch.
  List<double>? get padStillAccelG {
    final r = padStillRange;
    if (r == null) return null;
    final (a, b) = r;
    final v = [0.0, 0.0, 0.0];
    for (var i = a; i < b; i++) {
      v[0] += samples[i].axG;
      v[1] += samples[i].ayG;
      v[2] += samples[i].azG;
    }
    return [v[0] / (b - a), v[1] / (b - a), v[2] / (b - a)];
  }

  GyroBias? _padGyroBias() {
    final r = padStillRange;
    if (r == null) return null;
    final (a, b) = r;
    double mean(int Function(FlightSample) f) {
      var m = 0.0;
      for (var i = a; i < b; i++) {
        m += f(samples[i]);
      }
      return m / (b - a);
    }
    return GyroBias(mean((s) => s.gyroX), mean((s) => s.gyroY), mean((s) => s.gyroZ));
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
