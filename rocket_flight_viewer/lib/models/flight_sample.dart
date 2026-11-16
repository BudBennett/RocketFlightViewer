import 'dart:math';

import 'imu_cal.dart';

class FlightSample {
  final int timeMs;
  final int rawPress;
  final int accelX; // raw LSM6DSO32 counts (±32 g, ~1025 per g — see imu_cal.dart)
  final int accelY;
  final int accelZ;
  final int gyroX; // raw counts (±500 dps, 17.5 mdps/LSB)
  final int gyroY;
  final int gyroZ;
  final double? altitudeM; // AGL metres — populated from CSV column; null for raw device downloads
  final ImuCal imu;        // shared by every sample of a flight (FlightData.calibrated)

  const FlightSample({
    required this.timeMs,
    required this.rawPress,
    required this.accelX,
    required this.accelY,
    required this.accelZ,
    required this.gyroX,
    required this.gyroY,
    required this.gyroZ,
    this.altitudeM,
    this.imu = ImuCal.nominal,
  });

  FlightSample withImu(ImuCal c) => FlightSample(
        timeMs: timeMs,
        rawPress: rawPress,
        accelX: accelX,
        accelY: accelY,
        accelZ: accelZ,
        gyroX: gyroX,
        gyroY: gyroY,
        gyroZ: gyroZ,
        altitudeM: altitudeM,
        imu: c,
      );

  double get timeSec => timeMs / 1000.0;

  double get axG => imu.accel.xG(accelX);
  double get ayG => imu.accel.yG(accelY);
  double get azG => imu.accel.zG(accelZ);

  double get accelMagG {
    final x = axG, y = ayG, z = azG;
    return sqrt(x * x + y * y + z * z);
  }

  double get gxDps => imu.gxDps(gyroX);
  double get gyDps => imu.gyDps(gyroY);
  double get gzDps => imu.gzDps(gyroZ);
}
