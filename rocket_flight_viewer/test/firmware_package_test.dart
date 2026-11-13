import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:rocket_flight_viewer/models/firmware_package.dart';

void main() {
  final pkg = FirmwarePackage.parse(
      File('assets/firmware/firmware.rfw').readAsStringSync(), 'built-in');

  test('bundled package has one unified image per baro', () {
    expect(pkg.images.map((i) => (i.product, i.baro)).toSet(),
        {(productUnified, 1), (productUnified, 2)});
    for (final img in pkg.images) {
      expect(img.version, pkg.version);
      expect(img.devids, containsAll([0x303F, 0x3041]));
    }
  });

  test('image selection by baro / DEVID; unified fits old STD and PRO', () {
    expect(pkg.imageFor(productUnified, 2, 0x3041)!.config, 'BMP581');
    expect(pkg.imageFor(2, 2, 0x3041)!.config, 'BMP581'); // old STANDARD board
    expect(pkg.imageFor(3, 1, 0x303F)!.config, 'LPS22HB'); // old PRO board
    expect(pkg.imageFor(2, 1, 0x30A5), isNull); // -346 not in this package
  });

  test('unified image warns about the storage change only on old boards', () {
    final img = pkg.imageFor(productUnified, 1, 0x3041)!;
    expect(img.changesStorageFrom(2), isTrue);
    expect(img.changesStorageFrom(3), isTrue);
    expect(img.changesStorageFrom(productUnified), isFalse);
  });

  test('versions compare numerically', () {
    expect(FwVersion.parse('2.10.0') > FwVersion.parse('2.9.9'), isTrue);
    expect(FwVersion.parse('2.1.0') == const FwVersion(2, 1, 0), isTrue);
  });

  test('rows cover the app area, blanks are 0x3FFF', () {
    final img = pkg.images.first;
    final rows = img.rows(32);
    expect(rows.length, (img.flashEnd - img.appStart) ~/ 32);
    expect(rows.first.$1, img.appStart);
    // XC8 also packs code at the top of flash, so blanks sit in the middle
    final blanks = rows.expand((r) => r.$2).where((w) => w == 0x3FFF).length;
    expect(blanks, greaterThan(0));
    final dump = Platform.environment['RFW_ROW_DUMP'];
    if (dump != null) {
      final sb = StringBuffer();
      for (final i in pkg.images) {
        for (final (a, w) in i.rows(32)) {
          sb.writeln('${i.config} ${a.toRadixString(16).padLeft(4, '0')} '
              '${w.map((x) => x.toRadixString(16).padLeft(4, '0')).join(' ')}');
        }
      }
      File(dump).writeAsStringSync(sb.toString());
    }
  });

  test('corrupt hex record is rejected', () {
    expect(() => parseIntelHex(':100400000332000000000000E22F07309E31232658\n'),
        throwsFormatException);
  });
}
