<div align="center">
  <img src="design/AndroidSideCar-mac.png" width="140" alt="AndroidSideCar paired display icon" />
  <h1>AndroidSideCar</h1>
  <p>Use an Android tablet as an extended display for your Mac over USB or Wi-Fi.</p>
</div>

AndroidSideCar creates a virtual macOS display and streams it to an Android viewer over USB using ADB or over an encrypted local network connection. It supports optional stereo system audio and paired touch input. The viewer is designed for an immersive landscape display, with floating glass-inspired controls.

**Project status:** Experimental, under active testing on a OnePlus Pad Go 2. macOS virtual displays use undocumented APIs, and behavior may vary across OS versions and devices.

## Features

- Extended macOS desktop over USB with H.264 or HEVC video
- Optional encrypted Wi-Fi streaming with a fresh pairing code for each display session
- 2× HiDPI mode with a 2800 × 1980 backing resolution
- Multiple quality profiles, including a lower-resolution 120 fps target
- Independent stereo audio stream with adaptive playback buffering
- Paired touch input for clicking, dragging and two-finger scrolling
- Android adaptive and themed launcher icons, with a matching macOS icon
- Floating viewer controls with a blurred backdrop on Android 12 and newer

## Requirements

- macOS 14 or newer with Xcode command-line tools
- Android tablet running Android 8.0 or newer, with a compatible video decoder
- USB data cable, Android Developer options and USB debugging
- JDK 17, Android SDK platform 34 and build tools, and Android platform-tools (`adb`)

## Build and run

From the repository root, set `ANDROID_HOME` if your Android SDK is not in the default location, and ensure `adb` is on your PATH.

```sh
./scripts/build-mac.sh
./scripts/build-android.sh
./scripts/start-usb.sh
```

The first Android build may download Gradle and dependencies. Authorize USB debugging on the tablet when prompted. The start script installs the debug APK and opens the apps. The Mac app discovers the USB tablet, configures ADB forwarding and opens the installed viewer automatically. Subsequent connections need no script.

1. On the Mac, choose a **Display quality** profile. Enable **Stream Mac audio to tablet** if desired.
2. Click **Start display**. Grant Screen Recording access in System Settings if requested, then quit and reopen the Mac app when macOS asks.
3. In **System Settings → Displays**, arrange **AndroidSideCar Tablet** and move a window onto it.
4. For touch, stop the display and enable **Enable tablet touch**. Choose **Open control settings**. In Privacy & Security, open **System & App Protection Override** on macOS 27.3 or newer, or **Accessibility** on earlier versions. Use + to add the running copy of AndroidSideCar if needed, then authorize it. If the app still shows permission as missing, quit and reopen it. Start the display, open the viewer's floating controls and choose **Pair touch**. Enter the code shown on the Mac.

To stop, click **Stop** in the Mac app. Quit the Mac app to release forwarding it created. You can also run `./scripts/stop-usb.sh` to stop the viewer. Removing the virtual display may move windows back to the Mac.

## Connect over Wi-Fi

1. Install the matching Android viewer and connect the Mac and tablet to the same trusted local network.
2. In the Mac app, enable **Enable wireless connection**, then start the display. Allow Local Network access if macOS requests it.
3. Open AndroidSideCar on the tablet. Choose **Connect over Wi-Fi** and enter a reachable Mac address and the session code shown on the Mac. If the viewer is already connected, open **Display controls → Connection**.
4. Keep the code private. Stop the display to close the wireless listener and invalidate the code. Start it again to generate a new code.

Wi-Fi can have more delay and jitter than USB. If the connection fails, check the Mac firewall, local network permission and whether the router isolates wireless devices. Disconnect USB while using Wi-Fi to avoid competing viewer connections.

## Display and audio behavior

The default profile uses a 1400 × 990 logical desktop with a 2800 × 1980 HiDPI backing buffer and targets 40 video frames per second. macOS displays the logical size in Settings. The viewer requests a 120 Hz panel mode when supported. The 120 fps profile uses 1400 × 990 H.264. Actual frame rates depend on capture, encoding, decoding and device load.

For the shortest visual delay, select the 120 fps profile in the Mac app. The host limits frames in transit using viewer acknowledgements, and the viewer discards older decoded frames when a newer one is ready. USB forwarding is configured by the Mac app; no manual `adb reverse` command is needed. Capture, encoding and the tablet panel still introduce latency.

Audio is captured separately from video and played through the tablet's selected media output. The Mac may also play audio locally. Use tablet speakers instead of Bluetooth when measuring latency, and mute Mac speakers if you hear an echo. Capture and playback introduce measurable delay. Exact lip synchronization and zero-latency playback are not guaranteed.

## Permissions and privacy

- **Screen Recording** on the Mac is required for video and system audio capture.
- Mac control permission is required only for paired touch input. On macOS 27.3 and newer, it appears under **System & App Protection Override**. This permission can give an app broad control of your Mac. Review the options before granting it.
- The Android viewer needs no microphone permission.
- The app streams screen content, optional audio and paired touch events directly between your devices. It does not save or publish that content or pairing codes. Diagnostic logs contain timing and device capability information. Copying a code places it on the system clipboard.
- Touch pairing uses a session code and locks out after five failed attempts. Stop and start the display to generate a new code.
- Video and audio listeners bind to Mac loopback ports 47821 and 47824. ADB reverse forwards them over USB. These streams are not authenticated against other local processes. The optional wireless listener uses port 47825 and accepts private or link local addresses. It authenticates both ends with a session secret and encrypts records with AES-256-GCM. Keep USB debugging disabled when it is no longer needed.
- The wireless protocol is experimental and has not received an independent security review. Its session secret does not provide forward secrecy if later disclosed along with a recording of the traffic.

The private `CGVirtualDisplay` APIs may change in macOS updates and may prevent App Store distribution. See [Apple's ScreenCaptureKit guide](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos).

## Development

```sh
cd mac
swift test
swift run DisplayProbe 120 2
```

The probe briefly creates and removes a virtual display. Host tests cover video encoding, PCM conversion, packet framing, loopback delivery and touch authorization.

```sh
cd android
./gradlew assembleDebug
```

The Mac bundle is built at `mac/build/v0.10/AndroidSideCar.app` and the APK at `android/app/build/outputs/apk/debug/app-debug.apk`. The Mac bundle is ad-hoc signed for local testing. Rebuilding or changing the app identity may require granting permissions again.

The shared icon is generated with `swift design/generate-icons.swift`. To regenerate the macOS icon afterward, run `iconutil -c icns design/AndroidSideCar.iconset -o design/AndroidSideCar.icns`.

### Troubleshooting

- Check the USB status in the Mac app if the viewer is waiting for the Mac. Confirm USB debugging is authorized and platform-tools are installed.
- If several USB tablets are connected, select one in the Mac app. The start script expects one connected device.
- Use `adb logcat -s AndroidSideCar` for viewer, decoder and audio timing diagnostics.
- If a native-resolution profile is slow, try the lower-resolution profile.

Automatic resolution changes and right-click gestures are not implemented.

See the [feature ideas](docs/ROADMAP.md) for proposed improvements and priorities.
