import 'imu_cal.dart';

class LiveSample {
  final int rawPress;
  final int accelX; // raw counts (±32 g, ~1025 per g — see imu_cal.dart)
  final int accelY;
  final int accelZ;
  final int gyroX; // raw counts (±500 dps, 17.5 mdps/LSB)
  final int gyroY;
  final int gyroZ;
  final AccelCal cal; // the connected payload's calibration (or nominal)

  const LiveSample({
    required this.rawPress,
    required this.accelX,
    required this.accelY,
    required this.accelZ,
    required this.gyroX,
    required this.gyroY,
    required this.gyroZ,
    this.cal = AccelCal.nominal,
  });

  double get accelXg => cal.xG(accelX);
  double get accelYg => cal.yG(accelY);
  double get accelZg => cal.zG(accelZ);

  // No gyro bias in live view — it's measured per flight, on the pad.
  double get gyroXdps => gyroX * gyroDpsPerLsb;
  double get gyroYdps => gyroY * gyroDpsPerLsb;
  double get gyroZdps => gyroZ * gyroDpsPerLsb;
}

class LivePoint {
  final double timeSec;
  final LiveSample sample;
  const LivePoint({required this.timeSec, required this.sample});
}
