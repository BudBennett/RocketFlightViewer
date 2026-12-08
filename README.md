# RocketFlightViewer

Flight data viewer and setup tool for the RocketPayload, a small model rocket flight recorder (barometric altitude + 6-axis IMU).

The payload firmware is built into the app. The Windows and Linux versions can install it over the USB cable.

## Features

| Feature | Windows / Linux | Android |
|---|---|---|
| Connect over USB, battery voltage, live sensor values | Yes | Yes |
| Download all stored flights, save as CSV, erase | Yes | Yes |
| Flight stats: altitude, velocity, acceleration, descent rate, launch lean, roll rate, event times | Yes | Yes |
| Change payload settings | Yes | Yes |
| Put the payload to sleep while it charges | Yes | Yes |
| Open saved flights and compare the stats of two flights | Yes | Yes |
| Plots: altitude, acceleration, flight path (lean and roll) | Yes | No |
| 3D Replay: the rocket's lean and roll from ignition to ejection | Yes | No |
| Accelerometer calibration | Yes | No |
| Payload firmware updates via Viewer app | Yes | No |
| Serial monitor | Yes | No |

## Flight storage

The payload stores flights one after another until its memory is full. Flights are never overwritten. When there is no room for another flight, the payload sounds an SOS and won't arm until the memory is erased. The number of flights depends on the memory size (64 KB to 512 KB).

## Installation

Download the latest release for your platform from the [Releases](../../releases) page.

- **Windows:** extract the zip and run `rocket_flight_viewer.exe`.
- **Linux x64:** extract the zip and follow `LINUX-README.txt` in the `bundle` folder.
- **Android:** open the APK on your phone and allow the install.

There is no Mac or iOS build.

## Connection

Connect the payload directly with a USB Type-C cable. The battery must be plugged in. No adapter or driver is needed. The payload shows up as a serial port (57600 baud).

## Running from source

- [Flutter SDK](https://flutter.dev/docs/get-started/install) 3.x or later
- `cd rocket_flight_viewer`, `flutter pub get`, `flutter run`

## License

MIT. See [LICENSE](LICENSE).
