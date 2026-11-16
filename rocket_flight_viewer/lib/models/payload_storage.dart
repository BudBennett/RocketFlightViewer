import 'dart:typed_data';

/// Payload firmware 2.2.0+ storage layout (see firmware storage.h): flights
/// packed back-to-back from address 0, each a 32-byte header followed by
/// totalCount 15-byte sample records. The payload only reports status ('G')
/// and serves raw reads ('D'); the app walks the headers.
const int flightHeaderBytes = 32;
const int sampleBytes = 15;
const int flightHeaderMagic = 0xF1;
const int preLaunchSamples = 25;

/// 'G' reply.
class StorageStatus {
  final int sizeBytes;    // 0 = unknown — the payload needs an erase before it will arm
  final int flightCount;
  final int usedBytes;
  final int reserveBytes; // arm reserve at the payload's current settings

  const StorageStatus(this.sizeBytes, this.flightCount, this.usedBytes, this.reserveBytes);

  factory StorageStatus.fromBytes(List<int> d) => StorageStatus(
        d[0] == 0 ? 0 : 1 << d[0],
        d[1],
        d[2] | (d[3] << 8) | (d[4] << 16),
        d[5] | (d[6] << 8) | (d[7] << 16),
      );

  bool get known => sizeBytes > 0;
  int get freeBytes => sizeBytes > usedBytes ? sizeBytes - usedBytes : 0;
  bool get canArm => known && flightCount < 255 && freeBytes >= reserveBytes;
}

/// Arm reserve in bytes for the given settings — mirrors firmware
/// arm_reserve_bytes(): header + pre-launch + fast max at the fast rate +
/// reserveMin minutes at 1 Hz.
int armReserveBytes(int fastMaxS, int odrSel, int reserveMin) {
  final hz = fastRateHz(odrSel);
  return flightHeaderBytes +
      (preLaunchSamples + fastMaxS * hz + reserveMin * 60) * sampleBytes;
}

int fastRateHz(int odrSel) => const {0x02: 50, 0x03: 25, 0x04: 10}[odrSel] ?? 50;

/// One flight's 32-byte header as stored in payload memory.
class StoredFlight {
  final int number;      // 1-based position in memory
  final int headerAddr;
  final Uint8List header;

  StoredFlight(this.number, this.headerAddr, this.header);

  int _u16(int o) => header[o] | (header[o + 1] << 8);
  int _u24(int o) => header[o] | (header[o + 1] << 8) | (header[o + 2] << 16);

  bool get valid => header[0] == flightHeaderMagic;
  int get fastPeriodMs => _u16(1);
  int get slowPeriodMs => _u16(3);
  int get fastCount => _u16(5);
  int get totalCount => _u16(7);
  int get groundRawPress => _u24(9);
  int get groundRawTemp => _u24(12);
  int get calibDrdyCount => _u16(15);
  int get calibElapsedTicks => _u16(17) | (_u16(19) << 16);
  int get preLaunchCount => _u16(21);
  /// Header byte 23 bit0 (fw 2.2.0+): pre-launch records carry real gyro.
  bool get preLaunchGyro => (header[23] & 0x01) != 0;

  int get sampleAddr => headerAddr + flightHeaderBytes;
  int get nextHeaderAddr => sampleAddr + totalCount * sampleBytes;

  /// Approximate recorded duration (pre-launch excluded).
  Duration get duration {
    final slow = totalCount - preLaunchCount - fastCount;
    return Duration(
        milliseconds: fastCount * fastPeriodMs + (slow > 0 ? slow : 0) * slowPeriodMs);
  }

  /// Identifies a flight across connections (and across erases): header
  /// bytes 1-22 — ground pressure/temperature, counts, calibration — are
  /// effectively unique per flight.
  String get fingerprint =>
      header.sublist(1, 23).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
