import '../models/firmware_package.dart';
import 'base_serial_service.dart';

/// Thrown when a firmware update step fails. [appInvalid] is true once any
/// row has been written — the payload then stays in update mode (bootloader)
/// until a full image is written and verified.
class FirmwareUpdateException implements Exception {
  final String message;
  final bool appInvalid;
  FirmwareUpdateException(this.message, {this.appInvalid = false});
  @override
  String toString() => message;
}

/// Host side of the RocketPayload UART bootloader (Bootloader/bootloader.c).
/// Dart port of Bootloader/bl_host.py — keep the two in step.
///
/// Protocol (57600 8N1, same port as the app):
///   'i'                          -> 11 bytes info + 'K'
///   'r' addrLE(2)                -> rowWords*2 bytes + 'K'   ('A' = bad addr)
///   'w' addrLE(2) data(2*row) cs -> 'K' | 'C' checksum | 'A' bad addr
///   'd'                          -> 'K', mark app valid, reset into app
///   'x'                          -> 'K', reset (app valid flag unchanged)
/// The bootloader's ~33 s idle timeout restarts on ANY received byte, so
/// nothing else (battery polls etc.) may be sent while it is resident.
class BootloaderService {
  final BaseSerialService _serial;
  BootloaderService(this._serial);

  Future<int> _byte(String what, {int timeoutMs = 2000}) async {
    final d = await _serial.readBytes(1, timeoutMs: timeoutMs);
    if (d == null) throw FirmwareUpdateException('No reply to $what');
    return d[0];
  }

  Future<void> _status(String what) async {
    final st = await _byte(what);
    if (st != 0x4B) {
      throw FirmwareUpdateException("$what failed (status '${String.fromCharCode(st)}')");
    }
  }

  /// Re-aligns the command stream after an interrupted transfer: if the
  /// bootloader is part-way through receiving a 'w' frame, the zeros finish
  /// it (checksum fails -> 'C', nothing written); at command level 0x00 is
  /// an ignored byte. Only use when the bootloader may be resident — the
  /// app ignores 0x00 too.
  Future<void> resync() async {
    _serial.sendBytes(List.filled(70, 0));
    await Future.delayed(const Duration(milliseconds: 200));
    _serial.flushRx();
  }

  /// Bootloader 'i'. Returns null if nothing answers (bootloader not resident).
  Future<BootloaderInfo?> info({int timeoutMs = 1000}) async {
    _serial.flushRx();
    if (!_serial.sendBytes([0x69])) return null; // 'i'
    final d = await _serial.readBytes(12, timeoutMs: timeoutMs);
    if (d == null || d[11] != 0x4B) return null;
    int u16(int i) => d[i] | (d[i + 1] << 8);
    return BootloaderInfo(
      blVersion: d[0],
      devid: u16(1),
      revid: u16(3),
      appStart: u16(5),
      flashEnd: u16(7),
      rowWords: d[9],
      appValid: d[10] != 0,
    );
  }

  Future<List<int>> readRow(int addr, int rowWords) async {
    _serial.flushRx();
    _serial.sendBytes([0x72, addr & 0xFF, addr >> 8]); // 'r'
    final d = await _serial.readBytes(2 * rowWords, timeoutMs: 2000);
    if (d == null) throw FirmwareUpdateException('No reply reading row 0x${addr.toRadixString(16)}');
    await _status('read row');
    return [for (var i = 0; i < d.length; i += 2) d[i] | (d[i + 1] << 8)];
  }

  /// Returns the status byte ('K' ok, 'C' checksum error, 'A' bad address).
  Future<int> _writeRowOnce(int addr, List<int> words) async {
    final payload = <int>[addr & 0xFF, addr >> 8];
    for (final w in words) {
      payload..add(w & 0xFF)..add((w >> 8) & 0x3F);
    }
    final cs = (-payload.fold<int>(0, (a, b) => a + b)) & 0xFF;
    _serial.flushRx();
    _serial.sendBytes([0x77, ...payload, cs]); // 'w'
    return _byte('row write');
  }

  Future<void> done() async {
    _serial.flushRx();
    _serial.sendBytes([0x64]); // 'd'
    await _status('finish');
  }

  Future<void> reset() async {
    _serial.flushRx();
    _serial.sendBytes([0x78]); // 'x'
    await _status('reset');
  }

  /// Checks the bootloader against [img], writes every app row, reads every
  /// row back, then marks the app valid and resets into it.
  /// [onProgress] gets 0..1 (write = first half, verify = second half).
  Future<void> flash(FirmwareImage img, {void Function(double, String)? onProgress}) async {
    final inf = await info(timeoutMs: 2000);
    if (inf == null) throw FirmwareUpdateException('Payload did not enter update mode');
    if (inf.blVersion < img.minBootloader) {
      if (inf.appValid) await reset();
      throw FirmwareUpdateException(
          'Payload bootloader v${inf.blVersion} is too old for this firmware (needs v${img.minBootloader})');
    }
    if (!img.devids.contains(inf.devid)) {
      if (inf.appValid) await reset();
      throw FirmwareUpdateException(
          'Chip ID 0x${inf.devid.toRadixString(16)} does not match this firmware image');
    }
    if (inf.appStart != img.appStart || inf.flashEnd != img.flashEnd) {
      if (inf.appValid) await reset();
      throw FirmwareUpdateException('Bootloader memory layout does not match this firmware image');
    }

    final rows = img.rows(inf.rowWords);
    var wrote = false;
    for (var n = 0; n < rows.length; n++) {
      final (addr, words) = rows[n];
      var st = 0;
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          st = await _writeRowOnce(addr, words);
        } on FirmwareUpdateException catch (e) {
          throw FirmwareUpdateException(e.message, appInvalid: wrote || !inf.appValid);
        }
        if (st != 0x43) break; // retry only on checksum error
      }
      if (st != 0x4B) {
        throw FirmwareUpdateException(
            "Write failed at 0x${addr.toRadixString(16)} (status '${String.fromCharCode(st)}')",
            appInvalid: wrote || !inf.appValid);
      }
      wrote = true;
      onProgress?.call(0.5 * (n + 1) / rows.length, 'Writing firmware… ${n + 1}/${rows.length}');
    }

    for (var n = 0; n < rows.length; n++) {
      final (addr, words) = rows[n];
      final List<int> got;
      try {
        got = await readRow(addr, inf.rowWords);
      } on FirmwareUpdateException catch (e) {
        throw FirmwareUpdateException(e.message, appInvalid: true);
      }
      for (var i = 0; i < words.length; i++) {
        if (got[i] != words[i]) {
          throw FirmwareUpdateException(
              'Verify failed at 0x${(addr + i).toRadixString(16)}', appInvalid: true);
        }
      }
      onProgress?.call(0.5 + 0.5 * (n + 1) / rows.length, 'Verifying… ${n + 1}/${rows.length}');
    }

    try {
      await done();
    } on FirmwareUpdateException catch (e) {
      throw FirmwareUpdateException(e.message, appInvalid: true);
    }
  }
}
