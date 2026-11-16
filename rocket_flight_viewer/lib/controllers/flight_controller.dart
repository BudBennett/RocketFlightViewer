import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/firmware_package.dart';
import '../models/lps22hb.dart' as lps22hb;
import '../models/flight_sample.dart';
import '../models/comm_entry.dart';
import '../models/flight_data.dart';
import '../models/flight_stats.dart';
import '../models/imu_cal.dart';
import '../models/live_sample.dart';
import '../models/payload_storage.dart';
import '../services/base_serial_service.dart';
import '../services/serial_service.dart';
import '../services/android_serial_service.dart';
import '../services/bootloader_service.dart';
import '../services/payload_service.dart';

enum AppStatus { disconnected, connected, busy, error }

class FlightController extends ChangeNotifier {
  late final BaseSerialService _serial;
  late final _payload = PayloadService(_serial);

  final List<CommEntry> commLog = [];

  FlightController() {
    _serial = Platform.isAndroid ? AndroidSerialService() : SerialService();
    _serial.onLog = (isTx, bytes) {
      if (commLog.length >= 1000) commLog.removeAt(0);
      commLog.add(CommEntry(isTx: isTx, bytes: bytes));
      notifyListeners();
    };
    _loadPrefs();
    _loadBundledFirmware();
  }

  Future<void> _loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    final tm = p.getString('themeMode') ?? 'dark';
    themeMode = tm == 'light' ? ThemeMode.light : tm == 'system' ? ThemeMode.system : ThemeMode.dark;
    useImperial = p.getBool('useImperial') ?? true;
    _savedFlights = (p.getStringList(_savedFlightsKey) ?? const []).toSet();
    notifyListeners();
  }

  // Flights saved to a file on this computer, by StoredFlight.fingerprint.
  // Per computer by design: another PC shows them as unsaved again.
  static const _savedFlightsKey = 'savedFlightFingerprints';
  Set<String> _savedFlights = {};

  bool isFlightSaved(StoredFlight f) => _savedFlights.contains(f.fingerprint);
  bool isDataSaved(FlightData d) =>
      d.metadata.fingerprint != null && _savedFlights.contains(d.metadata.fingerprint);

  Future<void> _markSaved(String? fingerprint) async {
    if (fingerprint == null || !_savedFlights.add(fingerprint)) return;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_savedFlightsKey, _savedFlights.toList());
  }

  /// Default CSV name for a flight, e.g. flight_20261113_flight#3.csv. The
  /// payload has no clock, so the date is the download date (normally the
  /// flying day); no time of day — it would only be the download time.
  String defaultFileNameFor(int flightNumber) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return 'flight_${now.year}${two(now.month)}${two(now.day)}'
        '_flight#$flightNumber.csv';
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString('themeMode', mode == ThemeMode.light ? 'light' : mode == ThemeMode.system ? 'system' : 'dark');
  }

  Future<void> setUnits(bool imperial) async {
    useImperial = imperial;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setBool('useImperial', imperial);
  }

  AppStatus status = AppStatus.disconnected;
  String statusMessage = 'Not connected';
  String? selectedPort;
  FlightData? flightData;
  FlightStats? flightStats;
  int? configThrMg;
  int? configLpfSetting;
  int? configFastMaxS;
  int? configOdrSel;
  int? configLaunchConfirmSamples;
  int? configReserveMin;
  double downloadProgress = 0.0;

  // 4 = unified storage firmware (2.2.0+). 2=STANDARD / 3=PRO = older
  // firmware: identified and offered the update only — this Viewer can't
  // read their flights or settings. null = unknown.
  int? productType;
  int baroType = 1;         // 1=LPS22HB, 2=BMP581; defaults to LPS22HB until connected

  // The connected payload's accelerometer calibration ('K', fw 2.2.0+);
  // nominal = none stored. Applied to live view and to downloaded flights.
  AccelCal accelCal = AccelCal.nominal;
  bool calSupported = false; // payload answered 'K'
  // Calibration screen open: it polls 'L' itself; the battery poll stays off
  // the line meanwhile so replies can't interleave.
  bool calibrating = false;

  // True after a successful sleepForCharging() 'Z' command: the PIC is asleep
  // (~22µA) with USB still connected for charging. It only wakes on a real
  // unplug/replug (or the physical arm-magnet gesture) — there is no app
  // command that can wake it, so the existing port-unplugged/reconnect flow
  // is what recovers from this state, not a dedicated "Reconnect" button.
  bool payloadSleeping = false;
  bool get hasStorage => productType == productUnified;
  bool get isLegacy => productType == 2 || productType == 3;

  // Payload memory ('G') and the flights found by walking the headers;
  // refreshed on connect, after erase and after a firmware update.
  StorageStatus? storage;
  List<StoredFlight> flights = [];

  // "Download Flights" reads every flight into memory; the tabs above the
  // chart switch between them (flightData/flightStats = the one on view).
  List<FlightData> downloaded = [];
  List<FlightStats> _downloadedStats = [];
  int viewIndex = 0;

  void _clearDownloaded() {
    downloaded = [];
    _downloadedStats = [];
    viewIndex = 0;
  }

  // ---- Field firmware update (UART bootloader, payload fw 2.1.0+) ----
  PayloadFirmwareInfo? payloadFw; // null = not asked yet, or pre-2.1.0 (no 'V' reply)
  bool fwQueried = false;         // 'V' has been tried on this connection
  FirmwarePackage? _bundledFw;    // assets/firmware/firmware.rfw
  FirmwarePackage? loadedFw;      // "Load firmware from file" (this session only)
  FirmwarePackage? get firmwarePackage => loadedFw ?? _bundledFw;
  bool updateBannerDismissed = false;
  bool updating = false;
  // Set when the payload answered as the bootloader with no valid app (an
  // update was interrupted). The payload then only accepts a full reinstall.
  BootloaderInfo? bootloaderResident;
  // (product, baro) of the last payload identified this session — the
  // bootloader can't report them, so recovery uses this as the default pick.
  (int, int)? lastIdentity;

  /// Image in [firmwarePackage] for the connected payload's hardware.
  FirmwareImage? get matchingImage {
    final fw = payloadFw, pt = productType, pkg = firmwarePackage;
    if (fw == null || pt == null || pkg == null) return null;
    return pkg.imageFor(pt, baroType, fw.devid);
  }

  bool get canUpdateFirmware =>
      payloadFw?.updatable == true && matchingImage != null && !payloadSleeping;

  bool get updateAvailable =>
      canUpdateFirmware && matchingImage!.version > payloadFw!.version;

  /// Payload answered 'I' but not 'V' (or 'V' says no bootloader).
  bool get needsFactoryUpdate =>
      fwQueried && productType != null && payloadFw?.updatable != true;

  int? batteryAdcCounts;
  // Vbat = counts × (3.3 / 1023) × 2 — VDD ref (XC6206 3.3V), 1MΩ/1MΩ divider → ~6.45mV/count
  double? get batteryVoltage => batteryAdcCounts != null
      ? batteryAdcCounts! * (3.3 / 1023.0) * 2.0
      : null;
  Timer? _batteryTimer;

  FlightData? historyData;
  FlightStats? historyStats;
  String? historyFileName;

  FlightData? historyData2;
  FlightStats? historyStats2;
  String? historyFileName2;

  // App settings — persisted via shared_preferences
  ThemeMode themeMode = ThemeMode.dark;
  bool useImperial = true;

  LiveSample? liveSample;
  final List<LivePoint> liveHistory = [];
  DateTime? _liveStartTime;
  bool liveActive = false;
  Timer? _liveTimer;
  bool _livePolling = false;

  bool get isConnected => status != AppStatus.disconnected;
  bool get isBusy => status == AppStatus.busy;
  bool get isError => status == AppStatus.error;
  List<String> get availablePorts => _serial.availablePorts;

  Future<void> refreshPorts() async {
    await _serial.refreshPorts();
    notifyListeners();
  }

  void selectPort(String? port) {
    selectedPort = port;
    notifyListeners();
  }

  void _onPortUnplugged() {
    _batteryTimer?.cancel();
    _batteryTimer = null;
    stopLive();
    _serial.onDisconnect = null;
    _serial.disconnect();
    status = AppStatus.disconnected;
    statusMessage = updating
        ? 'Payload unplugged during firmware update — reconnect and reinstall'
        : 'Payload unplugged';
    _resetFirmwareState();
    productType = null;
    baroType = 1;
    accelCal = AccelCal.nominal;
    calSupported = false;
    batteryAdcCounts = null;
    configThrMg = null;
    configLpfSetting = null;
    configFastMaxS = null;
    configOdrSel = null;
    configLaunchConfirmSamples = null;
    configReserveMin = null;
    storage = null;
    flights = [];
    _clearDownloaded();
    flightData = null;
    flightStats = null;
    downloadProgress = 0.0;
    payloadSleeping = false;
    notifyListeners();
  }

  Future<void> connect() async {
    if (selectedPort == null) return;
    if (await _serial.connectAsync(selectedPort!)) {
      _serial.onDisconnect = _onPortUnplugged;
      // Clear all device-specific data so stale values never show on reconnect.
      configThrMg = null;
      configLpfSetting = null;
      configFastMaxS = null;
      configOdrSel = null;
      configLaunchConfirmSamples = null;
      configReserveMin = null;
      productType = null;
      baroType = 1;
      accelCal = AccelCal.nominal;
      calSupported = false;
      batteryAdcCounts = null;
      flightData = null;
      flightStats = null;
      storage = null;
      flights = [];
      _clearDownloaded();
      payloadSleeping = false;
      _resetFirmwareState();
      status = AppStatus.connected;
      statusMessage = 'Connected to $selectedPort';
      _fetchOnConnect();
    } else {
      statusMessage = 'Failed to open $selectedPort';
    }
    notifyListeners();
  }

  Future<void> _fetchOnConnect() async {
    // Resend 'I' every 300 ms for ~1.5 s. If still silent, close and reopen
    // the port (up to 3 times) and try again: after a USB replug the
    // MCP2221A sometimes runs at the wrong baud, so the payload receives
    // garbage and stays silent — a fresh open re-sends the serial settings
    // (CLAUDE.md v2.2.0 item 2, 2026-11-16).
    for (var open = 0; open < 4 && productType == null; open++) {
      if (open > 0 && !await _reopenPort(open)) return;
      for (var i = 0; i < 5 && productType == null; i++) {
        if (status != AppStatus.connected) return;
        await _fetchProductType(timeoutMs: 300);
      }
    }
    // No answer to 'I': the payload may be sitting in the bootloader (an
    // interrupted update, or a stray 'U'). Check before reporting an error.
    if (productType == null && await _probeBootloader()) return;
    // Still nothing: the payload is silent. Don't carry on as if connected
    // (that used to end in "arming re-enabled" with no payload identified).
    if (productType == null) {
      if (status == AppStatus.connected) {
        _error('Payload on $selectedPort is not responding — unplug and '
            'replug the USB cable, then Connect');
      }
      return;
    }
    await _fetchFirmwareInfo();
    if (hasStorage) {
      await _fetchConfigOnConnect();
      await _fetchAccelCal();
      await refreshStorage();
    }
    await _fetchBatteryVoltage();
    if (status != AppStatus.error) {
      statusMessage = isLegacy
          ? 'Connected to $selectedPort — payload firmware is too old for this Viewer; update it'
          : 'Connected to $selectedPort — payload arming re-enabled';
      notifyListeners();
    }
    _scheduleBatteryPoll();
  }

  /// Closes and reopens the serial port during connect (payload silent).
  /// False if the port could not be reopened (status → error).
  Future<bool> _reopenPort(int attempt) async {
    final port = selectedPort;
    if (port == null) return false;
    statusMessage = 'Connected to $port — payload not answering, '
        'reopening port ($attempt/3)…';
    notifyListeners();
    _serial.onDisconnect = null;
    _serial.disconnect();
    await Future.delayed(const Duration(milliseconds: 500));
    if (status != AppStatus.connected) return false;  // user hit Disconnect
    if (!await _serial.connectAsync(port)) {
      _error('Failed to reopen $port — unplug and replug the USB cable, then Connect');
      return false;
    }
    _serial.onDisconnect = _onPortUnplugged;
    return true;
  }

  void _scheduleBatteryPoll() {
    _batteryTimer?.cancel();
    _batteryTimer = Timer(const Duration(seconds: 30), () => _pollBattery());
  }

  Future<void> _fetchProductType({int timeoutMs = 2000}) async {
    final info = await _payload.getProductInfo(timeoutMs: timeoutMs);
    if (info != null && (info.$1 >= 2 && info.$1 <= productUnified)) {
      productType = info.$1;
      baroType = info.$2;
      lastIdentity = (info.$1, info.$2);
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Field firmware update
  // ---------------------------------------------------------------------------

  Future<void> _loadBundledFirmware() async {
    try {
      final text = await rootBundle.loadString('assets/firmware/firmware.rfw');
      _bundledFw = FirmwarePackage.parse(text, 'built-in');
    } catch (e) {
      debugPrint('No usable bundled firmware: $e');
      _bundledFw = null;
    }
    notifyListeners();
  }

  void _resetFirmwareState() {
    payloadFw = null;
    fwQueried = false;
    bootloaderResident = null;
    updateBannerDismissed = false;
    updating = false;
    downloadProgress = 0.0;
  }

  Future<void> _fetchFirmwareInfo() async {
    payloadFw = await _payload.getFirmwareInfo();
    fwQueried = true;
    notifyListeners();
  }

  /// Returns true if the payload is in the bootloader with no valid app — the
  /// connection then stays in "update mode" (no polling, recovery UI only).
  /// A bootloader with a valid app (e.g. stray 'U') is told to restart into
  /// the app, and the normal connect sequence continues.
  Future<bool> _probeBootloader() async {
    final bl = BootloaderService(_serial);
    await bl.resync();
    final inf = await bl.info();
    if (inf == null) return false;
    if (inf.appValid) {
      statusMessage = 'Payload was in update mode — restarting it…';
      notifyListeners();
      try {
        await bl.reset();
      } on FirmwareUpdateException catch (_) {}
      await _waitForApp();
      return false;
    }
    bootloaderResident = inf;
    status = AppStatus.error;
    statusMessage = 'Payload is in update mode — firmware must be reinstalled';
    notifyListeners();
    return true;
  }

  /// After a reset, polls 'I' until the app answers (up to ~5 s).
  Future<bool> _waitForApp() async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    await Future.delayed(const Duration(milliseconds: 500));
    while (DateTime.now().isBefore(deadline)) {
      if (status == AppStatus.disconnected) return false;
      await _fetchProductType();
      if (productType != null) return true;
    }
    return false;
  }

  /// Writes [img] to the payload: 'U' into the bootloader (skipped if it is
  /// already resident), write + read-back verify every app row, 'd', then
  /// re-identifies the restarted app. Flights in SPI EEPROM and settings in
  /// PIC data EEPROM are not touched.
  Future<void> updateFirmware(FirmwareImage img) async {
    if (liveActive) stopLive();
    _batteryTimer?.cancel();
    _batteryTimer = null;
    updating = true;
    updateBannerDismissed = true;
    downloadProgress = 0.0;
    _busy('Starting firmware update…');
    final bl = BootloaderService(_serial);
    try {
      if (bootloaderResident == null) {
        if (!await _payload.enterBootloader()) {
          throw FirmwareUpdateException('Payload did not accept the update command');
        }
        // App resets into the bootloader; drop any reset-transient bytes.
        await Future.delayed(const Duration(milliseconds: 500));
        _serial.flushRx();
      } else {
        await bl.resync();
      }
      await bl.flash(img, onProgress: (p, msg) {
        downloadProgress = p;
        statusMessage = msg;
        notifyListeners();
      });
    } on FirmwareUpdateException catch (e) {
      if (status == AppStatus.disconnected) return; // unplugged — message already set
      updating = false;
      downloadProgress = 0.0;
      if (e.appInvalid) {
        await bl.resync();
        bootloaderResident = await bl.info();
        _error('Update failed: $e. Payload is in update mode — retry the install.');
      } else {
        _error('Update failed: $e');
        _scheduleBatteryPoll();
      }
      return;
    }

    // Image verified and marked valid; the payload is restarting into it.
    bootloaderResident = null;
    downloadProgress = 0.0;
    statusMessage = 'Restarting payload…';
    notifyListeners();
    productType = null;
    payloadFw = null;
    fwQueried = false;
    final up = await _waitForApp();
    updating = false;
    if (status == AppStatus.disconnected) return;
    if (!up) {
      _error('Firmware written and verified, but the payload did not restart — unplug/replug it');
      return;
    }
    status = AppStatus.connected;
    await _fetchFirmwareInfo();
    if (hasStorage) {
      await _fetchConfigOnConnect();
      await _fetchAccelCal();
      await refreshStorage();
    }
    await _fetchBatteryVoltage();
    _scheduleBatteryPoll();
    if (status == AppStatus.error) return;
    if (payloadFw?.version == img.version) {
      _done('Firmware updated to ${img.version}');
    } else {
      _error('Update finished, but payload reports ${payloadFw?.version ?? 'no version'}');
    }
  }

  /// Loads a .rfw firmware package from a file; it replaces the built-in
  /// package for the rest of this session. Returns an error message, or null.
  Future<String?> loadFirmwareFile() async {
    try {
      final String text;
      final String name;
      if (Platform.isAndroid) {
        final r = await FilePicker.pickFiles(
            dialogTitle: 'Open firmware package', type: FileType.any, withData: true);
        if (r == null || r.files.isEmpty) return null;
        final f = r.files.first;
        if (f.bytes == null) return 'Cannot read file';
        text = utf8.decode(f.bytes!);
        name = f.name;
      } else {
        final r = await FilePicker.pickFiles(
            dialogTitle: 'Open firmware package',
            type: FileType.custom,
            allowedExtensions: ['rfw']);
        final path = r?.files.firstOrNull?.path;
        if (path == null) return null;
        text = await File(path).readAsString();
        name = path.split(RegExp(r'[/\\]')).last;
      }
      loadedFw = FirmwarePackage.parse(text, name);
      updateBannerDismissed = false;
      notifyListeners();
      return null;
    } on FormatException catch (e) {
      return 'Not a valid firmware package: ${e.message}';
    } catch (e) {
      return 'Could not load firmware: $e';
    }
  }

  void useBuiltInFirmware() {
    loadedFw = null;
    notifyListeners();
  }

  void dismissUpdateBanner() {
    updateBannerDismissed = true;
    notifyListeners();
  }

  void _applyConfig(PayloadConfig c) {
    configThrMg = c.thrMg;
    configLpfSetting = c.lpf;
    configFastMaxS = c.fastMaxS;
    configOdrSel = c.odrSel;
    configLaunchConfirmSamples = c.launchConfirm;
    configReserveMin = c.reserveMin;
  }

  /// Current settings, or null if not read yet.
  PayloadConfig? get config {
    final t = configThrMg, l = configLpfSetting, f = configFastMaxS,
        o = configOdrSel, c = configLaunchConfirmSamples, r = configReserveMin;
    if (t == null || l == null || f == null || o == null || c == null || r == null) {
      return null;
    }
    return PayloadConfig(t, l, f, o, c, r);
  }

  Future<void> _fetchConfigOnConnect() async {
    final val = await _payload.getConfig();
    if (val != null) {
      _applyConfig(val);
      notifyListeners();
    } else {
      _error('Read failed — device not responding');
    }
  }

  /// Re-reads the payload's memory status and walks its flight headers.
  Future<void> refreshStorage() async {
    final st = await _payload.getStorageStatus();
    if (st == null) {
      _error('Memory status read failed');
      return;
    }
    storage = st;
    final list = await _payload.listFlights(st.flightCount);
    if (list == null) {
      flights = [];
      _error('Flight list read failed');
      return;
    }
    flights = list;
    if (list.length < st.flightCount) {
      _error('Payload memory reports ${st.flightCount} flights but only '
          '${list.length} could be read');
    }
    notifyListeners();
  }

  Future<void> _fetchAccelCal() async {
    final block = await _payload.readCalBlock();
    calSupported = block != null;
    accelCal = block == null ? AccelCal.nominal : (AccelCal.fromBlob(block) ?? AccelCal.nominal);
    notifyListeners();
  }

  /// One live sample for the calibration screen (raw counts; no live-view
  /// history). Null if the payload doesn't answer.
  Future<LiveSample?> calibrationSample() async {
    if (!isConnected || isBusy) return null;
    return _payload.getLiveSample(accelCal: accelCal);
  }

  /// Stores [cal] on the payload (or clears it when null), verified by
  /// read-back. Flights downloaded afterwards use it.
  Future<bool> saveAccelCal(AccelCal? cal) async {
    if (liveActive) stopLive();
    _busy(cal == null ? 'Clearing calibration…' : 'Saving calibration…');
    final ok = await _payload.writeCalBlock(cal?.toBlob() ?? AccelCal.clearedBlob);
    if (ok) {
      accelCal = cal ?? AccelCal.nominal;
      _done(cal == null ? 'Calibration cleared' : 'Calibration saved to payload');
    } else {
      _error('Calibration save failed — check the connection');
    }
    return ok;
  }

  Future<void> _fetchBatteryVoltage() async {
    final counts = await _payload.getBatteryVoltage();
    if (counts != null) {
      batteryAdcCounts = counts;
      notifyListeners();
    }
  }

  Future<void> _pollBattery() async {
    // Never talk to the bootloader with app commands: any byte restarts its
    // idle timeout (and it can't answer 'B' anyway).
    if (!isConnected || isBusy || updating || bootloaderResident != null) return;
    if (calibrating) {
      _scheduleBatteryPoll();
      return;
    }
    final counts = await _payload.getBatteryVoltage();
    if (counts != null) {
      batteryAdcCounts = counts;
      notifyListeners();
    }
    if (isConnected) _scheduleBatteryPoll();
  }

  void disconnect() {
    _batteryTimer?.cancel();
    _batteryTimer = null;
    stopLive();
    _serial.onDisconnect = null;
    _serial.disconnect();
    status = AppStatus.disconnected;
    statusMessage = 'Disconnected';
    _resetFirmwareState();
    productType = null;
    baroType = 1;
    accelCal = AccelCal.nominal;
    calSupported = false;
    batteryAdcCounts = null;
    configThrMg = null;
    configLpfSetting = null;
    configFastMaxS = null;
    configOdrSel = null;
    configLaunchConfirmSamples = null;
    configReserveMin = null;
    storage = null;
    flights = [];
    _clearDownloaded();
    flightData = null;
    flightStats = null;
    downloadProgress = 0.0;
    payloadSleeping = false;
    notifyListeners();
  }

  void startLive() {
    liveActive = true;
    liveHistory.clear();
    _liveStartTime = DateTime.now();
    _pollLive();
    _liveTimer = Timer.periodic(const Duration(milliseconds: 500), (_) => _pollLive());
    notifyListeners();
  }

  void stopLive() {
    _liveTimer?.cancel();
    _liveTimer = null;
    liveActive = false;
    liveSample = null;
    liveHistory.clear();
    _liveStartTime = null;
    notifyListeners();
  }

  Future<void> _pollLive() async {
    if (!isConnected || isBusy || _livePolling) return;
    _livePolling = true;
    final sample = await _payload.getLiveSample(accelCal: accelCal);
    _livePolling = false;
    if (sample != null && liveActive) {
      liveSample = sample;
      final t = DateTime.now().difference(_liveStartTime!).inMilliseconds / 1000.0;
      liveHistory.add(LivePoint(timeSec: t, sample: sample));
      if (liveHistory.length > 60) liveHistory.removeAt(0);
      notifyListeners();
    }
  }

  /// Reads every flight in payload memory (one progress bar) and shows the
  /// newest. Payload memory is not changed.
  Future<void> downloadAllFlights() async {
    if (liveActive) stopLive();
    final list = flights;
    if (list.isEmpty) return;
    final totalBytes = list.fold<int>(0, (a, f) => a + f.totalCount * sampleBytes);
    var doneBytes = 0;
    final got = <FlightData>[];
    downloadProgress = 0.0;
    for (final f in list) {
      _busy('Downloading flight ${f.number} of ${list.length}…');
      final bytes = f.totalCount * sampleBytes;
      final data = await _payload.downloadFlight(f, baroType: baroType,
          accelCal: accelCal, onProgress: (p) {
        downloadProgress = totalBytes == 0 ? 1 : (doneBytes + p * bytes) / totalBytes;
        notifyListeners();
      });
      if (data == null) {
        downloadProgress = 0.0;
        _error('Download of flight ${f.number} failed — check the connection');
        return;
      }
      got.add(data);
      doneBytes += bytes;
    }
    downloaded = got;
    _downloadedStats = [for (final d in got) FlightStats.fromData(d)];
    downloadProgress = 0.0;
    viewFlight(got.length - 1);
    _done('Downloaded ${got.length} flight${got.length == 1 ? '' : 's'}');
  }

  void viewFlight(int i) {
    if (i < 0 || i >= downloaded.length) return;
    viewIndex = i;
    flightData = downloaded[i];
    flightStats = _downloadedStats[i];
    notifyListeners();
  }

  Future<void> fetchConfig() async {
    _busy('Reading config…');
    final val = await _payload.getConfig();
    if (val != null) {
      _applyConfig(val);
      _done('Config loaded');
    } else {
      _error('Config read failed');
    }
  }

  Future<void> setConfig(int thrMg, int lpfSetting, int fastMaxS, int odrSel,
      int launchConfirmSamples, {int? reserveMin}) async {
    if (liveActive) stopLive();
    await Future.delayed(const Duration(milliseconds: 50));
    _busy('Saving config…');
    final c = PayloadConfig(thrMg, lpfSetting, fastMaxS, odrSel,
        launchConfirmSamples, reserveMin ?? configReserveMin ?? 5);
    final ok = await _payload.setConfig(c);
    if (ok) {
      _applyConfig(c);
      // The arm reserve (and so "can arm") depends on these settings.
      final st = await _payload.getStorageStatus();
      if (st != null) storage = st;
      _done('Config saved');
    } else {
      _error('Config save failed');
    }
  }

  String get defaultExportFileName {
    final n = flightData?.metadata.flightNumber;
    if (n != null) return defaultFileNameFor(n);
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}'
        '_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    return 'flight_$stamp.csv';
  }

  Future<void> exportCsv(String fileName) async {
    final data = flightData;
    if (data == null || data.isEmpty) return;

    // Android export is near-instant (write to temp + share sheet); skip the
    // busy state so the tree doesn't swap to the spinner and back mid-animation.
    if (!Platform.isAndroid) _busy('Preparing CSV…');
    final csv = csvText(data);

    if (Platform.isAndroid) {
      try {
        final path = await _saveAndroid(fileName, csv);
        if (path != null) {
          await _markSaved(data.metadata.fingerprint);
          _done('CSV saved');
        } else {
          _done('Export cancelled');
        }
      } catch (e) {
        _error('Save failed: $e');
      }
    } else {
      final path = await FilePicker.saveFile(
        dialogTitle: 'Save flight data',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: ['csv'],
      );
      if (path != null) {
        await File(path).writeAsString(csv);
        await _markSaved(data.metadata.fingerprint);
        _done('CSV saved');
      } else {
        _done('Export cancelled');
      }
    }
  }

  Future<String?> _saveAndroid(String fileName, String csv) {
    final bytes = Uint8List.fromList(utf8.encode(csv));
    final baseName = fileName.toLowerCase().endsWith('.csv')
        ? fileName.substring(0, fileName.length - 4)
        : fileName;
    return FileSaver.instance.saveAs(
        name: baseName, bytes: bytes, fileExtension: 'csv', mimeType: MimeType.csv);
  }

  /// Desktop: ask for the folder Download All writes into (null = cancelled).
  Future<String?> pickSaveFolder() =>
      FilePicker.getDirectoryPath(dialogTitle: 'Choose a folder for the flight files');

  /// Save Flights…: writes each downloaded (flight, file name) as CSV —
  /// into [folder] on desktop (an existing file is never overwritten: a
  /// " (2)" etc. suffix is added), or via the system save dialog on Android.
  /// Returns the number of flights saved.
  Future<int> saveFlights(List<(FlightData, String)> items, String? folder) async {
    var saved = 0;
    for (final (data, name) in items) {
      if (!Platform.isAndroid) _busy('Saving ${saved + 1} of ${items.length}…');
      final csv = csvText(data);
      try {
        if (Platform.isAndroid) {
          if (await _saveAndroid(name, csv) == null) continue; // user skipped it
        } else {
          await File(_uniquePath(folder!, name)).writeAsString(csv);
        }
      } catch (e) {
        _error('Saving flight ${data.metadata.flightNumber} failed: $e — '
            '$saved of ${items.length} saved');
        return saved;
      }
      await _markSaved(data.metadata.fingerprint);
      saved++;
    }
    _done('Saved $saved flight${saved == 1 ? '' : 's'}'
        '${folder != null ? ' to $folder' : ''}');
    return saved;
  }

  static String _uniquePath(String folder, String name) {
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    var path = '$folder${Platform.pathSeparator}$name';
    for (var i = 2; File(path).existsSync(); i++) {
      path = '$folder${Platform.pathSeparator}$stem ($i)$ext';
    }
    return path;
  }

  /// CSV text for one flight (same format for single save and Download All).
  String csvText(FlightData data) {
    final groundRawPress = data.groundRawPress;

    final sb = StringBuffer();
    sb.writeln('# format_version=2');
    if (data.metadata.flightNumber != null) {
      sb.writeln('# flight_number=${data.metadata.flightNumber}');
    }
    sb.writeln('# fast_period_ms=${data.metadata.fastPeriodMs}  slow_period_ms=${data.metadata.slowPeriodMs}  pre_launch_count=${data.metadata.preLaunchCount}  fast_count=${data.metadata.fastCount}  total_count=${data.metadata.totalCount}');
    sb.writeln('# baro_type=${data.metadata.baroType}');
    if (data.metadata.groundRawPress != 0) {
      sb.writeln('# ground_raw_press=${data.metadata.groundRawPress}  ground_raw_temp=${data.metadata.groundRawTemp}');
    }
    // The actual zero reference altitude_m below is computed against —
    // averaged + motion-filtered pre-launch samples, see
    // FlightData.groundRawPress. Written so a spreadsheet can reproduce the
    // altitude_m column exactly, without redoing that averaging/filtering.
    sb.writeln('# launch_raw_press=$groundRawPress');
    // Marks the app's estimate of true ignition, in ms relative to t=0 above
    // (t=0 is the firmware's launch-confirm instant, which lags real ignition
    // — see FlightData.ignitionOffsetMs). Informational only: time_s in the
    // rows below is NOT shifted by this value, so the app can always
    // recompute the estimate fresh from the raw pre-launch samples rather
    // than trusting a stored one. Stats/chart displays subtract this from
    // time_s to align on true ignition.
    sb.writeln('# ignition_offset_ms=${data.ignitionOffsetMs}');
    // Accel/gyro columns are raw sensor counts (format 2+). To convert:
    final imu = data.imu;
    sb.writeln('# accel_g = (accel_raw - offset) / counts_per_g ; '
        'gyro_dps = (gyro_raw - gyro_bias) * $gyroDpsPerLsb');
    sb.writeln('# accel_cal=${imu.accel.toCsv()}  (offset_x,y,z,counts_per_g_x,y,z'
        '${imu.accel.calibrated ? '' : ' — datasheet nominal, payload not calibrated'})');
    sb.writeln('# pre_launch_gyro=${data.metadata.preLaunchGyro ? 1 : 0}');
    // Informational, like ignition_offset_ms: the app recomputes it from the
    // pre-launch rows on import.
    sb.writeln('# gyro_bias=${imu.gyroBias?.toCsv() ?? '0,0,0  (not measured)'}');
    sb.writeln('time_s,raw_press,altitude_m,accel_x_raw,accel_y_raw,accel_z_raw,accel_mag_g,gyro_x_raw,gyro_y_raw,gyro_z_raw');

    for (final s in data.samples) {
      final altM = lps22hb.altitudeM(s.rawPress, groundRawPress).toStringAsFixed(2);
      sb.writeln('${s.timeSec.toStringAsFixed(3)},${s.rawPress},$altM,'
          '${s.accelX},${s.accelY},${s.accelZ},${s.accelMagG.toStringAsFixed(4)},'
          '${s.gyroX},${s.gyroY},${s.gyroZ}');
    }
    return sb.toString();
  }

  // Format 1 (app <= 2.1.x) wrote gyro as dps at this (wrong) scale.
  static const _v1GyroDpsPerLsb = 500.0 / 32768.0;

  (FlightData, FlightStats, String, bool) _parseCsvContent(String content, String fileName) {
    final lines = const LineSplitter().convert(content);
    int fastPeriodMs = 20, slowPeriodMs = 1000, preLaunchCount = 0, fastCount = 0, totalCount = 0;
    int groundRawPress = 0, groundRawTemp = 0, baroType = 1;
    bool hasVersion = false;
    int formatVersion = 1;
    bool preLaunchGyro = false;
    AccelCal accelCal = AccelCal.nominal;

    for (final line in lines) {
      if (!line.startsWith('#')) break;
      final fv = RegExp(r'format_version=(\d+)').firstMatch(line);
      if (fv != null) {
        hasVersion = true;
        formatVersion = int.parse(fv.group(1)!);
      }
      final ac = RegExp(r'accel_cal=([-\d.,]+)').firstMatch(line);
      if (ac != null) {
        accelCal = AccelCal.parseCsv(ac.group(1)!,
                calibrated: !line.contains('not calibrated')) ??
            AccelCal.nominal;
      }
      if (line.contains('pre_launch_gyro=1')) preLaunchGyro = true;
      final m1 = RegExp(r'fast_period_ms=(\d+)').firstMatch(line);
      final m2 = RegExp(r'slow_period_ms=(\d+)').firstMatch(line);
      final m3 = RegExp(r'pre_launch_count=(\d+)').firstMatch(line);
      final m4 = RegExp(r'fast_count=(\d+)').firstMatch(line);
      final m5 = RegExp(r'total_count=(\d+)').firstMatch(line);
      final m6 = RegExp(r'ground_raw_press=(\d+)').firstMatch(line);
      final m7 = RegExp(r'ground_raw_temp=(\d+)').firstMatch(line);
      final m8 = RegExp(r'baro_type=(\d+)').firstMatch(line);
      if (m1 != null) fastPeriodMs = int.parse(m1.group(1)!);
      if (m2 != null) slowPeriodMs = int.parse(m2.group(1)!);
      if (m3 != null) preLaunchCount = int.parse(m3.group(1)!);
      if (m4 != null) fastCount = int.parse(m4.group(1)!);
      if (m5 != null) totalCount = int.parse(m5.group(1)!);
      if (m6 != null) groundRawPress = int.parse(m6.group(1)!);
      if (m7 != null) groundRawTemp = int.parse(m7.group(1)!);
      if (m8 != null) baroType = int.parse(m8.group(1)!);
    }

    final headerIdx = lines.indexWhere((l) => l.startsWith('time_s'));
    if (headerIdx < 0) throw 'Invalid CSV — missing header row';

    final samples = <FlightSample>[];
    for (int i = headerIdx + 1; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      final p = line.split(',');
      if (p.length < 10) continue;
      // Format 1 gyro columns are dps (at the old scale); format 2+ raw counts.
      int gyro(String v) => formatVersion >= 2
          ? int.parse(v)
          : (double.parse(v) / _v1GyroDpsPerLsb).round();
      final gyroX = gyro(p[7]);
      final gyroY = gyro(p[8]);
      final gyroZ = gyro(p[9]);
      samples.add(FlightSample(
        timeMs: (double.parse(p[0]) * 1000).round(),
        rawPress: int.parse(p[1]),
        altitudeM: p[2].isEmpty ? null : double.tryParse(p[2]),
        accelX: int.parse(p[3]),
        accelY: int.parse(p[4]),
        accelZ: int.parse(p[5]),
        gyroX: gyroX,
        gyroY: gyroY,
        gyroZ: gyroZ,
      ));
    }

    if (samples.isEmpty) throw 'CSV contains no valid samples';

    final data = FlightData.calibrated(
      metadata: FlightMetadata(
        fastPeriodMs: fastPeriodMs,
        slowPeriodMs: slowPeriodMs,
        preLaunchCount: preLaunchCount,
        fastCount: fastCount,
        totalCount: totalCount != 0 ? totalCount : samples.length,
        groundRawPress: groundRawPress,
        groundRawTemp: groundRawTemp,
        baroType: baroType,
        preLaunchGyro: preLaunchGyro,
      ),
      samples: samples,
      accel: accelCal,
    );
    final stats = FlightStats.fromData(data);
    return (data, stats, fileName, !hasVersion);
  }

  /// Opens a platform-appropriate file picker and returns (csvContent, fileName),
  /// or (null, null) if cancelled. On Android uses FileType.any so cloud storage
  /// providers (Google Drive, OneDrive, Dropbox) appear in the system picker.
  Future<(String?, String?)> _pickCsvFile(String dialogTitle) async {
    if (Platform.isAndroid) {
      final result = await FilePicker.pickFiles(
        dialogTitle: dialogTitle,
        type: FileType.any,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return (null, null);
      final f = result.files.first;
      if (!f.name.toLowerCase().endsWith('.csv')) {
        _error('Please select a .csv file');
        return (null, null);
      }
      final bytes = f.bytes;
      if (bytes == null) { _error('Cannot read file'); return (null, null); }
      return (utf8.decode(bytes), f.name);
    } else {
      final result = await FilePicker.pickFiles(
        dialogTitle: dialogTitle,
        type: FileType.custom,
        allowedExtensions: ['csv'],
      );
      if (result == null || result.files.isEmpty) return (null, null);
      final path = result.files.first.path;
      if (path == null) { _error('Cannot read file'); return (null, null); }
      return (await File(path).readAsString(), path.split(RegExp(r'[/\\]')).last);
    }
  }

  Future<void> importCsv([BuildContext? ctx]) async {
    final (content, name) = await _pickCsvFile('Open flight CSV');
    if (content == null) return;
    final savedStatus = status;
    final savedMsg = statusMessage;
    _busy('Loading CSV…');
    try {
      final (data, stats, fileName, isOldFormat) = _parseCsvContent(content, name!);
      historyData = data;
      historyStats = stats;
      historyFileName = fileName;
      historyData2 = null;
      historyStats2 = null;
      historyFileName2 = null;
      status = savedStatus;
      statusMessage = 'Loaded ${data.samples.length} samples from CSV';
      notifyListeners();
      if (isOldFormat && ctx != null && ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
          content: Text('Warning: Attempting to Upload Older File Format!'),
          backgroundColor: Colors.orange,
          duration: Duration(seconds: 5),
        ));
      }
    } catch (e) {
      status = savedStatus;
      statusMessage = savedMsg;
      notifyListeners();
      if (ctx != null && ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
          content: Text('CSV parse error: $e'),
          backgroundColor: Colors.red,
          duration: const Duration(seconds: 5),
        ));
      }
    }
  }

  Future<void> importCsvCompare([BuildContext? ctx]) async {
    final (content, name) = await _pickCsvFile('Open comparison flight CSV');
    if (content == null) return;
    final savedStatus = status;
    final savedMsg = statusMessage;
    _busy('Loading comparison CSV…');
    try {
      final (data, stats, fileName, isOldFormat) = _parseCsvContent(content, name!);
      historyData2 = data;
      historyStats2 = stats;
      historyFileName2 = fileName;
      status = savedStatus;
      statusMessage = 'Loaded ${data.samples.length} comparison samples';
      notifyListeners();
      if (isOldFormat && ctx != null && ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
          content: Text('Warning: Attempting to Upload Older File Format!'),
          backgroundColor: Colors.orange,
          duration: Duration(seconds: 5),
        ));
      }
    } catch (e) {
      status = savedStatus;
      statusMessage = savedMsg;
      notifyListeners();
      if (ctx != null && ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
          content: Text('CSV parse error: $e'),
          backgroundColor: Colors.red,
          duration: const Duration(seconds: 5),
        ));
      }
    }
  }

  void clearHistoryCompare() {
    historyData2 = null;
    historyStats2 = null;
    historyFileName2 = null;
    notifyListeners();
  }

  Future<void> eraseStorage() async {
    _busy('Erasing storage…');
    final ok = await _payload.eraseStorage();
    if (ok == null) {
      _error('Erase failed — payload not responding');
      return;
    }
    flightData = null;
    flightStats = null;
    _clearDownloaded();
    await refreshStorage();
    if (status == AppStatus.error) return;
    if (ok) {
      _done('Payload memory erased (${(storage?.sizeBytes ?? 0) ~/ 1024} KB)');
    } else {
      _error('Erase failed — no memory chip found on the payload');
    }
  }

  /// Puts the PIC to sleep (~22µA) while USB stays connected for charging.
  /// The device will not respond to anything until it wakes on a real
  /// unplug/replug of the USB cable, or a hall-effect arm gesture on the
  /// payload itself — there is no app command that can wake it (see
  /// CLAUDE.md, "Reconnect now broken" / its 2026-08-03 resolution). Stops
  /// the battery poll timer so it doesn't spend 2s per attempt waiting on a
  /// payload that has gone deliberately silent.
  Future<void> sleepForCharging() async {
    if (liveActive) stopLive();
    _busy('Putting payload to sleep…');
    final ok = await _payload.sleepForCharging();
    if (ok) {
      _batteryTimer?.cancel();
      _batteryTimer = null;
      payloadSleeping = true;
      status = AppStatus.connected;
      statusMessage = 'Payload sleeping (charging) — unplug/replug to resume';
      notifyListeners();
    } else {
      _error('Sleep command failed');
    }
  }

  void _busy(String msg) {
    status = AppStatus.busy;
    statusMessage = msg;
    notifyListeners();
  }

  void clearLog() {
    commLog.clear();
    notifyListeners();
  }

  void _done(String msg) {
    status = AppStatus.connected;
    statusMessage = msg;
    notifyListeners();
  }

  void _error(String msg) {
    status = AppStatus.error;
    statusMessage = msg;
    notifyListeners();
  }
}
