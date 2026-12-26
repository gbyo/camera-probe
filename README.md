# Camera Probe

A small Mac app that shows what your camera reports over USB: shutter count, battery, clock, lens, cards and settings.

It only reads. Every command is checked against a short list of read-only ones before it reaches the camera
([`Transport.swift`](CameraProbeKit/Sources/CameraProbeKit/Transport.swift)), and nothing leaves your Mac.

## Status

Early version. It has been tested with simulated Canon, Fujifilm, Nikon and Sony cameras, but no complete reading from a real camera has been confirmed yet. The table shows what it is built to read.

| Brand | Where the shutter count comes from |
|---|---|
| Canon EOS | The camera. Newer bodies round up to the next 1,000. |
| Fujifilm | The camera, on models that share it. |
| Nikon, Pentax | The latest photo on the card. |
| Sony | A photo, on models that write it there. Settings need USB mode "PC Remote". |
| Others | Usually none, but settings and battery may still show. |

## Build

Needs macOS 26 or later and Xcode 26 or later. Open `CameraProbe.xcodeproj` and press Run.
To read counts from photos, install [ExifTool](https://exiftool.org) (`brew install exiftool`).

## Use

1. Turn the camera's Wi-Fi off and quit other camera apps. EOS Utility opens by itself and locks Canon cameras.
2. Connect it with a USB data cable and switch it on.
3. Wait. macOS lists the whole card before it lets any app talk to the camera, which can take minutes on a full card.
   Taking the card out first avoids that.

You can also drop an original photo onto the window. **Deep Read** asks Canon cameras for every setting they
support, such as error and lens history.

Exported reports contain the camera's serial number and any owner name stored in it. Remove those before sharing one.

## Develop

- `CameraProbeKit` holds the camera protocol, decoding and simulated cameras. Test it with `cd CameraProbeKit && swift test`.
- `CameraProbe` is the SwiftUI app. Launch it with `-demo` to use the simulated cameras.
- The Xcode project is generated from `project.yml` with `xcodegen`.

## Licence

LGPL 2.1 or later, see [LICENSE](LICENSE). Property names come from
[libgphoto2](https://github.com/gphoto/libgphoto2). Not affiliated with any camera maker.
