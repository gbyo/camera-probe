# Camera Probe

Camera Probe is a Mac app that displays information from a camera connected by USB. It can show the shutter count,
battery level, clock, lens, memory cards and camera settings.

The app does not change camera settings or files. Commands are limited to the list in
[`Transport.swift`](CameraProbeKit/Sources/CameraProbeKit/Transport.swift). It does not use the network.

## Status

This is an early version. It has been tested with simulated Canon, Fujifilm, Nikon and Sony cameras. It has not yet
completed a reading from a real camera.

## Shutter count support

| Brand | Source |
|---|---|
| Canon EOS | Camera. Newer models round up to the next 1,000. |
| Fujifilm | Camera, on some models |
| Nikon, Pentax | Latest photo on the card |
| Sony | Photo file, on some models. Settings require the PC Remote USB mode. |
| Other | Usually not available |

## Installing

Requires macOS 26 or later.

1. Download the zip file from the [latest release](https://github.com/gbyo/camera-probe/releases/latest) and open it.
2. Move Camera Probe to the Applications folder.
3. Open it. macOS blocks it the first time because the app is not notarized by Apple.
4. Open System Settings > Privacy & Security, scroll down and click Open Anyway.

## Building

Requires macOS 26 and Xcode 26 or later. Open `CameraProbe.xcodeproj` and run it.
Reading photo files also requires [ExifTool](https://exiftool.org) (`brew install exiftool`).

## Usage

1. Turn off Wi-Fi on the camera.
2. Quit other camera apps, including EOS Utility, which opens automatically when a Canon camera is connected.
3. Connect the camera by USB and turn it on.

macOS lists the contents of the memory card before apps can use the camera. This can take several minutes with a full
card. It is faster with the card removed.

Original photo files can be dragged onto the window. Deep Read requests all supported settings from Canon cameras,
including error and lens history.

Exported reports include the camera's serial number and the owner name, if one is set.

## Development

- `CameraProbeKit`: camera protocol, decoding and simulated cameras. Run `swift test` in this folder.
- `CameraProbe`: SwiftUI app. Use the `-demo` launch argument for simulated cameras.
- `project.yml`: XcodeGen project definition.

## License

LGPL 2.1 or later. See [LICENSE](LICENSE). Property names are from [libgphoto2](https://github.com/gphoto/libgphoto2).
Not affiliated with any camera manufacturer.
