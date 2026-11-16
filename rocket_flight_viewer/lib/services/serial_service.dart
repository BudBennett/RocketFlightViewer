import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_libserialport/flutter_libserialport.dart';
import 'base_serial_service.dart';

class SerialService extends BaseSerialService {
  SerialPort? _port;
  SerialPortReader? _reader;
  StreamSubscription<Uint8List>? _sub;
  final _rxBuffer = <int>[];

  @override
  void Function(bool isTx, List<int> bytes)? onLog;
  @override
  void Function()? onDisconnect;

  @override
  List<String> get availablePorts => SerialPort.availablePorts;

  @override
  bool get isConnected => _port != null && (_port?.isOpen ?? false);

  @override
  Future<bool> connectAsync(String portName) async {
    try {
      _port = SerialPort(portName);
      if (!_port!.openReadWrite()) {
        _port = null;
        return false;
      }
      final config = SerialPortConfig();
      config.bits = 8;
      config.parity = SerialPortParity.none;
      config.stopBits = 1;
      config.rts = SerialPortRts.off;
      config.dtr = SerialPortDtr.off;
      // Set 9600 first so the 57600 below is a real change and Windows must
      // send it to the MCP2221A. Found 2026-11-16 with the DEBUG_TRACE
      // firmware: after a USB replug the PIC entered USB mode cleanly but
      // received the app's 'I' as garbage (0xFE / framing errors) — the
      // MCP2221A was at the wrong baud. Likely Windows skipping a line-coding
      // request it thought was unchanged; a reopen fixed it.
      config.baudRate = 9600;
      _port!.config = config;
      await Future.delayed(const Duration(milliseconds: 50));
      // Firmware UART runs at 57600 (see uart.c) — kept permanently as of
      // 2026-06-26, not a temporary bring-up rate.
      config.baudRate = 57600;
      _port!.config = config;

      _reader = SerialPortReader(_port!);
      _sub = _reader!.stream.listen(
        (data) {
          _rxBuffer.addAll(data);
          onLog?.call(false, data);
        },
        onError: (_) => onDisconnect?.call(),
        onDone: () => onDisconnect?.call(),
      );

      // Brief settle delay — writing immediately after openReadWrite() can
      // fail silently on Windows before the COM port driver is fully ready.
      await Future.delayed(const Duration(milliseconds: 100));

      return true;
    } catch (_) {
      _port = null;
      return false;
    }
  }

  @override
  void disconnect() {
    _sub?.cancel();
    _sub = null;
    _reader?.close();
    _reader = null;
    try {
      _port?.close();
    } catch (_) {}
    _port = null;
    _rxBuffer.clear();
  }

  @override
  void flushRx() => _rxBuffer.clear();

  @override
  bool sendBytes(List<int> bytes) {
    if (_port == null) return false;
    try {
      _port!.write(Uint8List.fromList(bytes));
      onLog?.call(true, bytes);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Uint8List?> readBytes(int count, {int timeoutMs = 3000}) async {
    final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
    while (_rxBuffer.length < count) {
      if (DateTime.now().isAfter(deadline)) return null;
      await Future.delayed(const Duration(milliseconds: 5));
    }
    final result = Uint8List.fromList(_rxBuffer.sublist(0, count));
    _rxBuffer.removeRange(0, count);
    return result;
  }
}
