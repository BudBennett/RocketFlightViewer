import 'dart:convert';

/// Payload firmware version (major.minor.patch), as reported by the app's
/// 'V' command and as carried in an update manifest.
class FwVersion implements Comparable<FwVersion> {
  final int major, minor, patch;
  const FwVersion(this.major, this.minor, this.patch);

  static FwVersion parse(String s) {
    final p = s.trim().split('.');
    if (p.length != 3) throw FormatException('bad firmware version "$s"');
    return FwVersion(int.parse(p[0]), int.parse(p[1]), int.parse(p[2]));
  }

  @override
  int compareTo(FwVersion o) => major != o.major
      ? major - o.major
      : minor != o.minor
          ? minor - o.minor
          : patch - o.patch;

  bool operator >(FwVersion o) => compareTo(o) > 0;

  @override
  bool operator ==(Object other) => other is FwVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}

/// Identity the running payload app reports: 'I' (product/baro) + 'V'
/// (version/DEVID/flags, firmware 2.1.0+).
class PayloadFirmwareInfo {
  final FwVersion version;
  final int devid;
  final bool updatable; // flags bit0: BL_APP build (bootloader present)
  const PayloadFirmwareInfo(this.version, this.devid, this.updatable);
}

/// Bootloader 'i' reply.
class BootloaderInfo {
  final int blVersion, devid, revid, appStart, flashEnd, rowWords;
  final bool appValid;
  const BootloaderInfo({
    required this.blVersion,
    required this.devid,
    required this.revid,
    required this.appStart,
    required this.flashEnd,
    required this.rowWords,
    required this.appValid,
  });
}

String productName(int product) =>
    product == 2 ? 'Standard' : product == 3 ? 'PRO' : 'product $product';

/// Product 4 = unified storage firmware (2.2.0+): one image per baro, EEPROM
/// size detected on the payload. 2/3 = the old STANDARD/PRO builds.
const int productUnified = 4;
String baroName(int baro) =>
    baro == 1 ? 'LPS22HB' : baro == 2 ? 'BMP581' : 'baro $baro';

/// One firmware image for one hardware config (from a .rfw package, built by
/// Bootloader/make_rfw.py from build.ps1's manifest.json + app.hex).
class FirmwareImage {
  final String config;
  final int product; // 4=unified (2.2.0+); 2=STANDARD, 3=PRO (older)
  final int baro; // 1=LPS22HB, 2=BMP581
  final FwVersion version;
  final List<int> devids;
  final int minBootloader;
  final int appStart; // word address
  final int flashEnd; // word address, exclusive
  final Map<int, int> words; // word address -> 14-bit word

  FirmwareImage._({
    required this.config,
    required this.product,
    required this.baro,
    required this.version,
    required this.devids,
    required this.minBootloader,
    required this.appStart,
    required this.flashEnd,
    required this.words,
  });

  String get description => product >= productUnified
      ? baroName(baro)
      : '${productName(product)} / ${baroName(baro)}';

  /// A unified image fits any payload with the same baro (STANDARD and PRO
  /// only differed in EEPROM size). Older images need an exact product match.
  bool matches(int product, int baro, int devid) =>
      (this.product >= productUnified || this.product == product) &&
      this.baro == baro &&
      devids.contains(devid);

  /// Installing this on [payloadProduct] changes the storage layout: flights
  /// already on the payload become unreadable and it must be erased.
  bool changesStorageFrom(int payloadProduct) =>
      product >= productUnified && payloadProduct < productUnified;

  factory FirmwareImage.fromJson(Map<String, dynamic> j) {
    int hex(dynamic v) => v is int ? v : int.parse((v as String).replaceFirst(RegExp('^0[xX]'), ''), radix: 16);
    final img = FirmwareImage._(
      config: j['config'] as String,
      product: j['product'] as int,
      baro: j['baro'] as int,
      version: FwVersion.parse(j['fw_version'] as String),
      devids: (j['devids'] as List).map<int>(hex).toList(),
      minBootloader: j['min_bootloader'] as int,
      appStart: hex(j['app_start']),
      flashEnd: hex(j['flash_end']),
      words: parseIntelHex(j['hex'] as String),
    );
    img._validate();
    return img;
  }

  void _validate() {
    if (words.isEmpty) throw FormatException('$config: empty image');
    for (final a in words.keys) {
      if (a < appStart) {
        throw FormatException('$config: data below app start (0x${a.toRadixString(16)}) — not a bootloader build');
      }
      if (a >= flashEnd && a < 0x8000) {
        throw FormatException('$config: image exceeds flash (0x${a.toRadixString(16)})');
      }
    }
  }

  /// Every app row from appStart to flashEnd, blank words as 0x3FFF, so a
  /// full update leaves no stale code from the previous image.
  List<(int, List<int>)> rows(int rowWords) => [
        for (var r = appStart; r < flashEnd; r += rowWords)
          (r, [for (var i = 0; i < rowWords; i++) words[r + i] ?? 0x3FFF]),
      ];
}

/// A .rfw firmware package: one image per hardware config, same version.
class FirmwarePackage {
  final FwVersion version;
  final List<FirmwareImage> images;
  final String source; // "built-in" or a file name

  FirmwarePackage(this.version, this.images, this.source);

  factory FirmwarePackage.parse(String text, String source) {
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      throw const FormatException('not a firmware package (.rfw)');
    }
    if (j['format'] != 1 || j['images'] is! List) {
      throw const FormatException('unsupported firmware package format');
    }
    final images = (j['images'] as List)
        .map((e) => FirmwareImage.fromJson(e as Map<String, dynamic>))
        .toList();
    return FirmwarePackage(FwVersion.parse(j['fw_version'] as String), images, source);
  }

  FirmwareImage? imageFor(int product, int baro, int devid) {
    for (final img in images) {
      if (img.matches(product, baro, devid)) return img;
    }
    return null;
  }

  List<FirmwareImage> imagesForDevid(int devid) =>
      images.where((i) => i.devids.contains(devid)).toList();
}

/// Intel HEX -> {word address: word}. PIC16 hex is byte-addressed with
/// little-endian 14-bit words (same as bl_host.py load_hex).
Map<int, int> parseIntelHex(String text) {
  final bytes = <int, int>{};
  var base = 0;
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (!line.startsWith(':')) continue;
    int b(int i) => int.parse(line.substring(1 + 2 * i, 3 + 2 * i), radix: 16);
    final n = b(0);
    if (line.length < 11 + 2 * n) throw const FormatException('truncated hex record');
    var sum = 0;
    for (var i = 0; i < n + 5; i++) {
      sum += b(i);
    }
    if (sum & 0xFF != 0) throw const FormatException('hex record checksum error');
    final addr = (b(1) << 8) | b(2);
    final type = b(3);
    if (type == 0) {
      for (var i = 0; i < n; i++) {
        bytes[base + addr + i] = b(4 + i);
      }
    } else if (type == 4) {
      base = ((b(4) << 8) | b(5)) << 16;
    } else if (type == 1) {
      break;
    }
  }
  final words = <int, int>{};
  bytes.forEach((ba, v) {
    final wa = ba >> 1;
    final w = words[wa] ?? 0x3FFF;
    words[wa] = ba.isEven ? (w & 0xFF00) | v : (w & 0x00FF) | (v << 8);
  });
  return words;
}
