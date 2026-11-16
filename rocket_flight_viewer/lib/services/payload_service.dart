import 'dart:typed_data';
import '../models/flight_data.dart';
import '../models/firmware_package.dart';
import '../models/flight_sample.dart';
import '../models/imu_cal.dart';
import '../models/live_sample.dart';
import '../models/payload_storage.dart';
import 'base_serial_service.dart';

/// Payload settings ('C'/'S', fw 2.2.0+).
class PayloadConfig {
  final int thrMg, lpf, fastMaxS, odrSel, launchConfirm, reserveMin;
  const PayloadConfig(this.thrMg, this.lpf, this.fastMaxS, this.odrSel,
      this.launchConfirm, this.reserveMin);

  static const defaults = PayloadConfig(2000, 1, 30, 0x02, 3, 5);

  PayloadConfig copyWith({int? thrMg, int? lpf, int? fastMaxS, int? odrSel,
          int? launchConfirm, int? reserveMin}) =>
      PayloadConfig(
        thrMg ?? this.thrMg,
        lpf ?? this.lpf,
        fastMaxS ?? this.fastMaxS,
        odrSel ?? this.odrSel,
        launchConfirm ?? this.launchConfirm,
        reserveMin ?? this.reserveMin,
      );

  int get reserveBytes => armReserveBytes(fastMaxS, odrSel, reserveMin);
}

class PayloadService {
  final BaseSerialService _serial;

  PayloadService(this._serial);

  // 'C' (fw 2.2.0+, 7 bytes): thrMg (BE), lpf, fastMaxS, odrSel,
  // launchConfirm, reserveMin. Null on failure.
  Future<PayloadConfig?> getConfig() async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x43])) return null; // 'C'
    final d = await _serial.readBytes(7, timeoutMs: 2000);
    if (d == null) return null;
    return PayloadConfig((d[0] << 8) | d[1], d[2], d[3], d[4], d[5], d[6]);
  }

  Future<bool> setConfig(PayloadConfig c) async {
    _serial.flushRx();
    if (!_serial.sendBytes([
      0x53, // 'S'
      (c.thrMg >> 8) & 0xFF, c.thrMg & 0xFF, c.lpf & 0xFF, c.fastMaxS & 0xFF,
      c.odrSel & 0xFF, c.launchConfirm & 0xFF, c.reserveMin & 0xFF,
    ])) {
      return false;
    }
    final data = await _serial.readBytes(1, timeoutMs: 2000);
    return data != null && data[0] == 0x41; // 'A'
  }

  /// 'E': erase all flights and re-detect the memory chip. true = done,
  /// false = no memory found ('N'), null = no reply.
  Future<bool?> eraseStorage() async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x45])) return null; // 'E'
    final data = await _serial.readBytes(1, timeoutMs: 5000);
    if (data == null) return null;
    return data[0] == 0x41; // 'A'
  }

  /// 'G': storage status.
  Future<StorageStatus?> getStorageStatus() async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x47])) return null; // 'G'
    final d = await _serial.readBytes(8, timeoutMs: 2000);
    return d == null ? null : StorageStatus.fromBytes(d);
  }

  /// 'D' + addr (u24 LE) + len (u24 LE): raw payload memory. Read in chunks
  /// so [onProgress] reflects real transfer progress.
  Future<Uint8List?> readMemory(int addr, int len,
      {void Function(double progress)? onProgress}) async {
    const chunk = 4096;
    final out = BytesBuilder(copy: false);
    var done = 0;
    while (done < len) {
      final n = (len - done) < chunk ? len - done : chunk;
      final a = addr + done;
      _serial.flushRx();
      if (!_serial.sendBytes([
        0x44, // 'D'
        a & 0xFF, (a >> 8) & 0xFF, (a >> 16) & 0xFF,
        n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF,
      ])) {
        return null;
      }
      // 57600 baud ≈ 5.7 bytes/ms: allow ~2x plus slack.
      final d = await _serial.readBytes(n, timeoutMs: 2000 + n ~/ 3);
      if (d == null) return null;
      out.add(d);
      done += n;
      onProgress?.call(done / len);
    }
    return out.takeBytes();
  }

  /// Walks the flight headers from address 0 (one 32-byte read per flight).
  /// Stops at the first invalid header; null if the payload stops answering.
  Future<List<StoredFlight>?> listFlights(int count) async {
    final flights = <StoredFlight>[];
    var addr = 0;
    for (var i = 0; i < count; i++) {
      final h = await readMemory(addr, flightHeaderBytes);
      if (h == null) return null;
      final f = StoredFlight(i + 1, addr, h);
      if (!f.valid) break;
      flights.add(f);
      addr = f.nextHeaderAddr;
    }
    return flights;
  }

  // [baroType] (1=LPS22HB, 2=BMP581) is the sensor fitted to the connected
  // device, fetched via getProductInfo() — stamped onto the returned metadata
  // so altitude scaling stays correct after download.
  Future<FlightData?> downloadFlight(StoredFlight f,
      {int baroType = 1,
      AccelCal accelCal = AccelCal.nominal,
      void Function(double progress)? onProgress}) async {
    final fastPeriodMs = f.fastPeriodMs;
    final slowPeriodMs = f.slowPeriodMs;
    final fastCount = f.fastCount;
    final totalCount = f.totalCount;
    final preLaunchCount = f.preLaunchCount;
    final calibDrdyCount = f.calibDrdyCount;

    // Timer0 tick = 256 × (1 / (8MHz/4/8)) = 1.024 ms.
    // Calibration is measured while the baro runs at 50 Hz during arming, so it
    // correctly corrects the fast-phase ODR only when the configured rate is 50 Hz
    // (fastPeriodMs == 20).  At slower configured rates, use the nominal period.
    const timer0PeriodMs = 1.024;
    final actualFastPeriodMs = (calibDrdyCount > 0 && fastPeriodMs == 20)
        ? (f.calibElapsedTicks * timer0PeriodMs) / calibDrdyCount
        : fastPeriodMs.toDouble();

    final metadata = FlightMetadata(
      fastPeriodMs: fastPeriodMs,
      slowPeriodMs: slowPeriodMs,
      fastCount: fastCount,
      totalCount: totalCount,
      preLaunchCount: preLaunchCount,
      groundRawPress: f.groundRawPress,
      groundRawTemp: f.groundRawTemp,
      actualFastPeriodMs: actualFastPeriodMs,
      flightNumber: f.number,
      fingerprint: f.fingerprint,
      baroType: baroType,
      preLaunchGyro: f.preLaunchGyro,
    );

    if (totalCount == 0) {
      return FlightData(metadata: metadata, samples: []);
    }

    final raw = await readMemory(f.sampleAddr, totalCount * sampleBytes,
        onProgress: onProgress);
    if (raw == null) return null;

    final samples = <FlightSample>[];
    for (var i = 0; i < totalCount; i++) {
      final b = i * sampleBytes;
      final rawPress = raw[b] | (raw[b + 1] << 8) | (raw[b + 2] << 16);
      final ax = _s16(raw[b + 3] | (raw[b + 4] << 8));
      final ay = _s16(raw[b + 5] | (raw[b + 6] << 8));
      final az = _s16(raw[b + 7] | (raw[b + 8] << 8));
      final gx = _s16(raw[b + 9] | (raw[b + 10] << 8));
      final gy = _s16(raw[b + 11] | (raw[b + 12] << 8));
      final gz = _s16(raw[b + 13] | (raw[b + 14] << 8));

      final int timeMs;
      if (i < preLaunchCount) {
        // Pre-launch: always 20ms period, t=0 is launch detect
        timeMs = (i - preLaunchCount) * 20;
      } else {
        final fi = i - preLaunchCount;   // index within fast+slow region
        timeMs = fi < fastCount
            ? (fi * actualFastPeriodMs).round()
            : (fastCount * actualFastPeriodMs).round() + (fi - fastCount) * slowPeriodMs;
      }

      samples.add(FlightSample(
        timeMs: timeMs,
        rawPress: rawPress,
        accelX: ax,
        accelY: ay,
        accelZ: az,
        gyroX: gx,
        gyroY: gy,
        gyroZ: gz,
      ));
    }

    return FlightData.calibrated(
        metadata: metadata, samples: samples, accel: accelCal);
  }

  /// 'K' (fw 2.2.0+): the payload's 16-byte IMU calibration block. Returns
  /// null if the payload doesn't answer (older firmware ignores 'K'), the
  /// raw block otherwise — decode with AccelCal.fromBlob.
  Future<List<int>?> readCalBlock() async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x4B])) return null; // 'K'
    return _serial.readBytes(AccelCal.blobSize, timeoutMs: 700);
  }

  /// 'W' + 16 bytes: store the calibration block, then read it back.
  Future<bool> writeCalBlock(List<int> block) async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x57, ...block])) return false; // 'W'
    // 16 data-EEPROM byte writes at ~4 ms each.
    final ack = await _serial.readBytes(1, timeoutMs: 1500);
    if (ack == null || ack[0] != 0x41) return false;
    final back = await readCalBlock();
    if (back == null) return false;
    for (var i = 0; i < block.length; i++) {
      if (back[i] != block[i]) return false;
    }
    return true;
  }

  // Lower nibble: productType (2=STANDARD, 3=PRO up to fw 2.1.x; 4 = unified
  // storage, fw 2.2.0+ — the only one this app reads flights from).
  // Upper nibble: baroType
  // (1=LPS22HB, 2=BMP581) — 0 on firmware predating BMP581 support, which
  // only ever shipped with LPS22HB, so the caller should treat 0 as LPS22HB.
  Future<(int, int)?> getProductInfo({int timeoutMs = 2000}) async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x49])) return null; // 'I'
    final data = await _serial.readBytes(1, timeoutMs: timeoutMs);
    if (data == null) return null;
    final productType = data[0] & 0x0F;
    final baroType = (data[0] >> 4) == 0 ? 1 : (data[0] >> 4);
    return (productType, baroType);
  }

  // 'V' (firmware 2.1.0+): major, minor, patch, DEVID lo/hi, flags (bit0 =
  // bootloader build / field-updatable). Older firmware ignores 'V' and
  // never replies, so a null here means "pre-2.1.0, not field-updatable".
  Future<PayloadFirmwareInfo?> getFirmwareInfo() async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x56])) return null; // 'V'
    final d = await _serial.readBytes(6, timeoutMs: 700);
    if (d == null) return null;
    return PayloadFirmwareInfo(
        FwVersion(d[0], d[1], d[2]), d[3] | (d[4] << 8), (d[5] & 1) != 0);
  }

  // 'U' (bootloader builds only): firmware acks 'A', sets its EEPROM request
  // flag and resets into the bootloader, which then stays resident.
  Future<bool> enterBootloader() async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x55])) return false; // 'U'
    final data = await _serial.readBytes(1, timeoutMs: 1000);
    return data != null && data[0] == 0x41; // 'A'
  }

  Future<int?> getBatteryVoltage() async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x42])) return null; // 'B'
    final data = await _serial.readBytes(2, timeoutMs: 2000);
    if (data == null) return null;
    return data[0] | (data[1] << 8); // 10-bit ADC counts, little-endian
  }

  // Puts the PIC to sleep (~22µA) while USB stays connected for charging.
  // The firmware acks with 'A' before sleeping, then goes silent — it will
  // not respond to anything else until it wakes on a hall-effect edge (arm
  // gesture) or on the next command sent after a normal reconnect. Callers
  // must not treat that silence as a disconnect/error.
  Future<bool> sleepForCharging() async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x5A])) return false; // 'Z'
    final data = await _serial.readBytes(1, timeoutMs: 2000);
    return data != null && data[0] == 0x41; // 'A'
  }

  Future<LiveSample?> getLiveSample({AccelCal accelCal = AccelCal.nominal}) async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x4C])) return null; // 'L'
    // Firmware sends 15 bytes: pressure(3) + accel(6) + gyro(6), all LE.
    final data = await _serial.readBytes(15, timeoutMs: 300);
    if (data == null) return null;
    return LiveSample(
      rawPress: data[0] | (data[1] << 8) | (data[2] << 16),
      accelX:  _s16(data[3]  | (data[4]  << 8)),
      accelY:  _s16(data[5]  | (data[6]  << 8)),
      accelZ:  _s16(data[7]  | (data[8]  << 8)),
      gyroX:   _s16(data[9]  | (data[10] << 8)),
      gyroY:   _s16(data[11] | (data[12] << 8)),
      gyroZ:   _s16(data[13] | (data[14] << 8)),
      cal: accelCal,
    );
  }

  static int _s16(int v) => v >= 0x8000 ? v - 0x10000 : v;
}
