# CV211 KVM for macOS

English | [日本語](README.ja.md)

A native macOS client for the ATEN CV211 / CV211CP USB laptop KVM console adapter.
The vendor client needs Java, and before firmware V1.0.081 its USB library was x86_64-only, so it did not run on Apple Silicon Macs.
This app re-implements the protocol in Swift and IOUSBHost, without Java, administrator rights or a root helper.

## Features

- Remote screen (ASPEED JPEG/VQ video decoding, automatic resolution tracking, scales with the window)
- Keyboard input (PS/2 Set 2; JIS keyboards supported; the Command key is sent as the Windows key)
- Mouse input (absolute position, left/right/middle buttons, wheel) and Mouse Sync for a pointer that drifts
- Send Ctrl+Alt+Del
- Virtual keyboard (PC layout, US / JIS, numeric keypad): sends keys macOS keeps for itself or that a Mac keyboard lacks, such as Win, F1–F12, PrintScreen, Pause and Alt+Tab
- Video Auto Sync: fixes a picture that is shifted or cropped at the edges
- Virtual media: presents an ISO image to the target as a read-only CD
- Shows the CV211 firmware version in the About panel
- English and Japanese UI (follows the macOS language setting) and built-in help

## Requirements

- macOS 13 or later (tested on Apple Silicon)
- CV211 firmware **V1.0.081 or later** (the volume shows up as `IKVMDISK`). Older firmware lacks the USB TCP mode this app uses; update it from ATEN's download page.
- Building needs the Xcode Command Line Tools (`swiftc`, `cc`); full Xcode is not required.

## Build

```sh
make
```

This produces `build/CV211 KVM.app` (ad-hoc signed).

```sh
make install                              # copy to /Applications
make install INSTALL_DIR=~/Applications   # without admin rights
```

## First launch

1. Connect the CV211 over USB and open `build/CV211 KVM.app`.
2. **Allow access to removable volumes**: macOS asks whether the app may access files on removable volumes. The app switches the CV211 into its USB TCP mode by writing a file to the CV211's `IKVMDISK` volume. Click **Allow**.
   - If you do not see the prompt, turn on System Settings → Privacy & Security → Files and Folders → CV211 KVM → Removable Volumes.
   - The app cannot connect until access is allowed. After allowing it, reconnect with ⌘R.
   - Because the app is ad-hoc signed, macOS asks again after every rebuild.

## Usage

| Action | Menu | Shortcut |
|---|---|---|
| Show / hide the virtual keyboard | Keyboard | ⌘K |
| Send Ctrl+Alt+Del | Keyboard | — |
| Mouse Sync | Keyboard | ⌘M |
| Reconnect | Keyboard | ⌘R |
| Auto Sync | Video | ⌘U |
| Mount ISO image / Unmount | Media | — |
| Help | Help | ⌘? |
| Show log file | Help | — |
| Quit | CV211 KVM | ⌘Q |

- While the window is in front, keyboard and mouse input goes to the target.
- When the window loses focus, all keys still held down are released.
- The Auto Sync result is stored in the device, so you do not need to repeat it after reconnecting.
- Media › Mount ISO Image… shows the image to the target as a CD drive (read-only); the window subtitle shows the mounted file. The image is unmounted when you disconnect or quit. The Media menu has no shortcuts so that Cmd+O / Cmd+E still reach the target as Win+O / Win+E.

### Virtual keyboard

- Toggle it with Keyboard → Virtual Keyboard (⌘K); the menu item is checked while it is shown.
- Clicking the panel does not take focus away from the KVM window, so you can use it together with your keyboard.
- Ctrl / Alt / Shift / Win latch and combine with the next key you click; they are released after sending.
- The bottom row sends Ctrl+Alt+Del, Ctrl+Shift+Esc, Alt+Tab, Alt+F4, Win+L and Win+R in one click.
- The top of the panel switches between US / JIS layouts and shows or hides the numeric keypad; both choices are remembered.
- The layout switch only changes the key legends and adds the JIS-only keys (半/全, ¥, ろ, 英数, 無変換, 変換, かな). Set the target OS to the same keyboard layout.

## Architecture

```
CV211 KVM.app (user privileges)
 ├─ CV211KVM     Swift/AppKit: login, session, video decoding, input
 │     │ TCP 127.0.0.1:<random port>
 └─ kvmbridge    USB <-> TCP tunnel (IOUSBHost, user privileges)
       │ USB (vendor SCSI commands, PID 0x226D, configuration 2)
       ▼
     CV211 (embedded KVM server)
```

- **kvmbridge** (`bridge/kvmbridge.m`): replaces the vendor `libUsbProxy*`. On connect it writes `USBTCPON.txt` to `/Volumes/IKVMDISK`; the CV211 then re-enumerates (PID 0x2285 → 0x226D) with a vendor-class interface that no macOS driver claims, so no root rights are needed. It exchanges multiplexed frames with the device's Bulk-Only Transport endpoints using vendor SCSI commands, and exits when the app exits.
- **app/**
  - `Session.swift`: the KN protocol (HTTP login over TLS, session socket, input)
  - `Crypto.swift`: login obfuscation (OBF), RSA, the vendor DES variant, AES, RC4 channel crypto
  - `Aspeed.swift`: ASPEED AST2xxx video decoder
  - `Keymap.swift`: macOS key codes → PS/2 Set 2
  - `KeyboardPanel.swift`: virtual keyboard (US / JIS, numeric keypad)
  - `DeviceInfo.swift`: device capability list (pointer homing, firmware version and build date)
  - `VirtualMedia.swift`: virtual media messages (raw sub 7); protocol notes in [docs/virtual-media.md](docs/virtual-media.md)
  - `main.swift`: window, input capture, bridge launch, `--snapshot` self-check
  - `en.lproj` / `ja.lproj`: UI string translations (English strings are the keys) and help pages (`Help.html`)

### Implementation notes

- The USB TCP mode is the one the vendor Mac client (firmware V1.0.081) uses. The written file does not stay on the volume.
- The device's KVM server only answers in USB configuration 2 (as in the vendor Mac client). On close the bridge sets configuration 1, and the device goes back to mass-storage mode (PID 0x2285) with the `IKVMDISK` volume.
- The device does not reset its IN data toggle on USB reset, so the first response packet of a new session can be lost. `kvmbridge` detects this and retries the command.
- USB credentials are the same fixed values as in the vendor client (`administrator` / `password`).
- The device's TLS uses a self-signed certificate and old cipher suites. The path is `127.0.0.1` → USB cable only, so the certificate is not verified.

## Self-check

```sh
"build/CV211 KVM.app/Contents/MacOS/CV211KVM" --snapshot /tmp/screen.png
"build/CV211 KVM.app/Contents/MacOS/CV211KVM" --snapshot /tmp/screen.png --autosync
"build/CV211 KVM.app/Contents/MacOS/CV211KVM" --snapshot /tmp/screen.png --mount image.iso
```

Connects without a GUI and saves the received picture as PNG. With `--autosync` it runs Auto Sync first. With `--mount` it mounts the ISO for 20 seconds and prints how many read requests the target sent. The firmware version is printed to stderr (e.g. `firmware: V1.0.077 build 20191230`).

```sh
make test   # unit checks for the device capability parser and virtual media messages
```

## Troubleshooting

- **Logs**: `~/Library/Logs/CV211 KVM.log` (bridge)
- **Cannot connect / the title asks for access**: check the removable-volumes permission above, and that the `IKVMDISK` volume is mounted (firmware V1.0.081 or later).
- **No picture or no response**: unplug and replug the CV211, then reconnect with ⌘R.
- **Picture shifted or cropped**: press ⌘U (Auto Sync).

## Uninstall

Delete the app. Nothing else is installed.

Earlier versions installed a root USB helper. If you used one, remove it:

```sh
sudo launchctl bootout system/io.github.tak-55.cv211.usbhelper
sudo rm -f /Library/PrivilegedHelperTools/io.github.tak-55.cv211.usbhelper /Library/LaunchDaemons/io.github.tak-55.cv211.usbhelper.plist
```

## Not supported

- Virtual media other than read-only ISO images (writable IMG files, folders, USB device redirection), recording and other features of the vendor client
- Manual video position: tried the vendor approach (changing the origin in the video request), but the picture did not move on this device, so it is not included.

## Disclaimer

This is an unofficial client. It is not affiliated with or endorsed by ATEN International Co., Ltd. ATEN and CV211 are trademarks of their respective owners.

## License

Released under the [MIT License](LICENSE).

---

© tak-55
