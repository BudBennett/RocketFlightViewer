# RocketFlightViewer

Flight data viewer and setup tool for the RocketPayload, a small model rocket flight recorder (barometric altitude + 6-axis IMU).

Version 2.2 works with RocketPayload firmware 2.2. The firmware is built into the app, and the desktop app can install it over the USB cable.

## Features

| Feature | Windows / Linux | Android |
|---|---|---|
| Connect over USB, battery voltage, live sensor values | Yes | Yes |
| Download all stored flights, save as CSV, erase | Yes | Yes |
| Flight stats: altitude, velocity, acceleration, descent rate, launch lean, roll rate, event times | Yes | Yes |
| Payload settings, Sleep (Charging) | Yes | Yes |
| Open saved flights and compare the stats of two flights | Yes | Yes |
| Plots: altitude, acceleration, flight path (lean and roll) | Yes | No |
| 3D Replay: the rocket's lean and roll from ignition to ejection | Yes | No |
| Accelerometer calibration | Yes | No |
| Payload firmware update | Yes | No |
| Serial monitor | Yes | No |

## Flight storage

The payload stores flights one after another until its memory is full. Flights are never overwritten. When there is no room for another flight, the payload sounds an SOS and won't arm until the memory is erased. The number of flights depends on the memory size (64 KB to 512 KB).

## Updating from an earlier version

1. **Download your flights with your old Viewer first.** This Viewer can't read flights recorded by firmware older than 2.2.
2. Connect the payload to this Viewer (Windows or Linux) and accept the firmware update.
3. Press Erase once to set up the memory. The payload won't arm until you do.

Viewers older than 2.2 can't read a payload that runs firmware 2.2. Payloads with firmware older than 2.1 can't be updated over USB and need a one-time factory update. Hardware version v1 is not supported.

## Installation

Download the latest release for your platform from the [Releases](../../releases) page.

- **Windows:** extract the zip and run `rocket_flight_viewer.exe`.
- **Linux x64:** extract the zip and follow `LINUX-README.txt` in the `bundle` folder.
- **Android:** open the APK on your phone and allow the install. If Android won't install over an older version, uninstall the old app first.

There is no Mac or iOS build.

## Connection

Connect the payload directly with a USB Type-C cable. The battery must be plugged in. No adapter or driver is needed. The payload shows up as a serial port (57600 baud).

## Running from source

- [Flutter SDK](https://flutter.dev/docs/get-started/install) 3.x or later
- `cd rocket_flight_viewer`, `flutter pub get`, `flutter run`
