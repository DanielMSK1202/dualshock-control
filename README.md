# DualShock Control

Open-source macOS utility for DualShock 4 V2 controllers. The D-pad can move the system cursor over USB or Bluetooth. The menu bar also provides access to the controller studio and Bluetooth diagnostics.

## Install

Download the DMG from [Releases](https://github.com/DanielMSK1202/dualshock-control/releases/latest). Open it and drag **DualShock Control** into **Applications**. The supplied build targets Apple Silicon and requires macOS 15 or later. It is ad-hoc signed. If macOS blocks the download, you can build the published source locally.

## D-pad cursor

1. Connect your DualShock 4 V2.
2. Click **Enable D-pad Cursor** in the main window or in the controller menu bar menu.
3. Allow the app under **System Settings → Privacy & Security → Device Control and Data Access** (called **Accessibility** on older macOS versions), then enable D-pad Cursor again.
4. Hold a direction to move the cursor. Click **D-pad Cursor On** in the window or choose **Disable D-pad Cursor** in the menu bar when done.

If macOS prompts for controller input access, allow the app in Input Monitoring. Cursor mode leaves ordinary controller input available to the active app. Disable it when you want to use the D-pad exclusively in a game. Cursor mode starts off each time the app launches.

The published build omits the optional local 3D model. The menu bar cursor feature and Bluetooth diagnostics are available without it.

## Build

With Xcode Command Line Tools installed, run:

```sh
./build.sh
```

This creates `DualShock Control.app` using the build Mac's architecture.

## License

MIT. DualShock and PlayStation are trademarks of Sony. This project is independent of Sony.
