import 'dart:math';
import 'dart:typed_data';

/// LSM6DSO32 datasheet sensitivities at the payload's full-scale settings.
/// ±32 g: 0.976 mg/LSB → 1024.6 counts per g (NOT 1000 — apps before 2.2.0
/// treated raw counts as mg, 2.5% high).
const double accelNominalCountsPerG = 1000.0 / 0.976;

/// ±500 dps: 17.50 mdps/LSB (apps before 2.2.0 used 500/32768 = 15.26,
/// 13% low). Gyro scale can't be calibrated without a turntable.
const double gyroDpsPerLsb = 0.0175;

/// Accelerometer offset + scale per axis, in raw sensor counts:
/// g = (raw - offset) / countsPerG. Fitted in the app from still poses
/// (ImuCalScreen) and stored on the payload as a 16-byte block ('K'/'W',
/// firmware 2.2.0+). The firmware never interprets it.
class AccelCal {
  final double ox, oy, oz; // offsets, raw counts
  final double cx, cy, cz; // counts per g
  final bool calibrated;   // false = datasheet nominal (no calibration stored)

  const AccelCal(this.ox, this.oy, this.oz, this.cx, this.cy, this.cz,
      {this.calibrated = true});

  static const nominal = AccelCal(0, 0, 0, accelNominalCountsPerG,
      accelNominalCountsPerG, accelNominalCountsPerG,
      calibrated: false);

  double xG(int raw) => (raw - ox) / cx;
  double yG(int raw) => (raw - oy) / cy;
  double zG(int raw) => (raw - oz) / cz;

  // ---- 16-byte payload block ----
  // 0      magic 0xCA
  // 1      format version (1)
  // 2-7    offsets x,y,z: int16 LE, 1/16 count
  // 8-13   counts per g x,y,z: uint16 LE, 1/32 count
  // 14     reserved (0)
  // 15     checksum: bytes 0-15 sum to 0 (mod 256)
  static const blobSize = 16;
  static const _magic = 0xCA;
  static const _version = 1;

  Uint8List toBlob() {
    final b = Uint8List(blobSize);
    final bd = ByteData.sublistView(b);
    b[0] = _magic;
    b[1] = _version;
    bd.setInt16(2, (ox * 16).round().clamp(-32768, 32767), Endian.little);
    bd.setInt16(4, (oy * 16).round().clamp(-32768, 32767), Endian.little);
    bd.setInt16(6, (oz * 16).round().clamp(-32768, 32767), Endian.little);
    bd.setUint16(8, (cx * 32).round().clamp(0, 65535), Endian.little);
    bd.setUint16(10, (cy * 32).round().clamp(0, 65535), Endian.little);
    bd.setUint16(12, (cz * 32).round().clamp(0, 65535), Endian.little);
    var sum = 0;
    for (var i = 0; i < blobSize - 1; i++) {
      sum += b[i];
    }
    b[blobSize - 1] = (-sum) & 0xFF;
    return b;
  }

  /// Blob of 0xFF = what an erased payload returns; [fromBlob] reads it as
  /// "not calibrated".
  static Uint8List get clearedBlob => Uint8List(blobSize)..fillRange(0, blobSize, 0xFF);

  /// Null if the block isn't a valid calibration (never written, cleared,
  /// corrupt, or a future format this app doesn't know).
  static AccelCal? fromBlob(List<int> b) {
    if (b.length != blobSize || b[0] != _magic || b[1] != _version) return null;
    var sum = 0;
    for (final v in b) {
      sum += v;
    }
    if (sum & 0xFF != 0) return null;
    final bd = ByteData.sublistView(Uint8List.fromList(b));
    final c = AccelCal(
      bd.getInt16(2, Endian.little) / 16,
      bd.getInt16(4, Endian.little) / 16,
      bd.getInt16(6, Endian.little) / 16,
      bd.getUint16(8, Endian.little) / 32,
      bd.getUint16(10, Endian.little) / 32,
      bd.getUint16(12, Endian.little) / 32,
    );
    return c.plausible ? c : null;
  }

  /// Guards against a bad fit or garbage: offsets within ±0.25 g, scale
  /// within ±10% of the datasheet value.
  bool get plausible {
    bool okC(double c) => (c / accelNominalCountsPerG - 1).abs() < 0.10;
    bool okO(double o) => o.abs() < 0.25 * accelNominalCountsPerG;
    return okC(cx) && okC(cy) && okC(cz) && okO(ox) && okO(oy) && okO(oz);
  }

  // ---- CSV header ----
  String toCsv() => [ox, oy, oz, cx, cy, cz].map((v) => v.toStringAsFixed(2)).join(',');

  /// Parses "ox,oy,oz,cx,cy,cz" (the numbers in a '# accel_cal=' line).
  static AccelCal? parseCsv(String s, {required bool calibrated}) {
    final v = s.split(',').map((e) => double.tryParse(e.trim())).toList();
    if (v.length != 6 || v.contains(null)) return null;
    return AccelCal(v[0]!, v[1]!, v[2]!, v[3]!, v[4]!, v[5]!, calibrated: calibrated);
  }

  /// Least-squares fit of an axis-aligned ellipsoid to still-pose averages
  /// (raw counts): a·x² + b·y² + c·z² + d·x + e·y + f·z = 1, i.e.
  /// ((x-ox)/cx)² + ... = 1 with ox = -d/2a, cx = sqrt(G/a),
  /// G = 1 + a·ox² + b·oy² + c·oz². Needs poses covering ±X, ±Y and ±Z.
  /// Null if the fit is degenerate or implausible.
  static AccelFit? fit(List<List<double>> points) {
    if (points.length < 6) return null;
    const s = 1000.0; // work in ~g units for conditioning
    final ata = List.generate(6, (_) => List.filled(6, 0.0));
    final atb = List.filled(6, 0.0);
    for (final p in points) {
      final x = p[0] / s, y = p[1] / s, z = p[2] / s;
      final row = [x * x, y * y, z * z, x, y, z];
      for (var i = 0; i < 6; i++) {
        atb[i] += row[i];
        for (var j = 0; j < 6; j++) {
          ata[i][j] += row[i] * row[j];
        }
      }
    }
    final q = _solve(ata, atb);
    if (q == null || q[0] <= 0 || q[1] <= 0 || q[2] <= 0) return null;
    final ox = -q[3] / (2 * q[0]), oy = -q[4] / (2 * q[1]), oz = -q[5] / (2 * q[2]);
    final g = 1 + q[0] * ox * ox + q[1] * oy * oy + q[2] * oz * oz;
    if (g <= 0) return null;
    final cal = AccelCal(ox * s, oy * s, oz * s,
        sqrt(g / q[0]) * s, sqrt(g / q[1]) * s, sqrt(g / q[2]) * s);
    if (!cal.plausible) return null;
    // Residual: how far each corrected pose is from exactly 1 g.
    var ss = 0.0;
    for (final p in points) {
      final x = (p[0] - cal.ox) / cal.cx, y = (p[1] - cal.oy) / cal.cy,
          z = (p[2] - cal.oz) / cal.cz;
      final e = sqrt(x * x + y * y + z * z) - 1;
      ss += e * e;
    }
    return AccelFit(cal, sqrt(ss / points.length));
  }

  // Gaussian elimination with partial pivoting; null if singular.
  static List<double>? _solve(List<List<double>> a, List<double> b) {
    final n = b.length;
    final m = [for (var i = 0; i < n; i++) [...a[i], b[i]]];
    for (var c = 0; c < n; c++) {
      var p = c;
      for (var r = c + 1; r < n; r++) {
        if (m[r][c].abs() > m[p][c].abs()) p = r;
      }
      if (m[p][c].abs() < 1e-12) return null;
      final t = m[c]; m[c] = m[p]; m[p] = t;
      for (var r = c + 1; r < n; r++) {
        final f = m[r][c] / m[c][c];
        for (var k = c; k <= n; k++) {
          m[r][k] -= f * m[c][k];
        }
      }
    }
    final x = List.filled(n, 0.0);
    for (var r = n - 1; r >= 0; r--) {
      var v = m[r][n];
      for (var k = r + 1; k < n; k++) {
        v -= m[r][k] * x[k];
      }
      x[r] = v / m[r][r];
    }
    return x;
  }
}

class AccelFit {
  final AccelCal cal;
  final double rmsErrorG; // RMS of |corrected pose| - 1 g
  const AccelFit(this.cal, this.rmsErrorG);
}

/// Per-flight gyro zero-rate offset in raw counts, averaged from the resting
/// pre-launch samples (firmware 2.2.0+ records gyro there).
class GyroBias {
  final double bx, by, bz;
  const GyroBias(this.bx, this.by, this.bz);
  String toCsv() => [bx, by, bz].map((v) => v.toStringAsFixed(1)).join(',');
}

/// Everything needed to turn a raw sample into physical units.
class ImuCal {
  final AccelCal accel;
  final GyroBias? gyroBias; // null = unknown (older firmware / file)
  const ImuCal(this.accel, [this.gyroBias]);
  static const nominal = ImuCal(AccelCal.nominal);

  double gxDps(int raw) => (raw - (gyroBias?.bx ?? 0)) * gyroDpsPerLsb;
  double gyDps(int raw) => (raw - (gyroBias?.by ?? 0)) * gyroDpsPerLsb;
  double gzDps(int raw) => (raw - (gyroBias?.bz ?? 0)) * gyroDpsPerLsb;
}
