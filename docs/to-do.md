# To-do

This document lists work that is planned or deferred. The owner puts the
basic functions in order. Requirements are in requirements.md.

## Minimum viable product (October 2026)

Built. The owner tested these on October 15, 2026:

- Picture, window fixed to the remote screen size, Actual Size.
- Control-R reaches bash on the remote machine.
- Command-Tab away from the app sends no Windows key.
- Scrolling with the trackpad.
- Paste as keystrokes.

Not verified yet:

- Reconnect after a lost network connection.
- A lone Command press opens the Windows Start menu.
- The Mac pointer stays hidden after a fast entry into the window.
- Full screen.
- Closing the window disconnects and leaves the app open. Connection >
  Connect or a click on the Dock icon opens the window again.

## SSH tunnel (October 2026)

Built with Citadel on October 16, 2026. Each KVM has an SSH server, port,
user, login with a key or a password, and the choice to save the secret in
the Keychain or to be asked. The Connection menu switches the tunnel on and
off. Not verified yet: password login, the passphrase and host key dialogs,
recovery after a lost SSH connection, and use from outside the home
network.

## KVM list (October 2026)

Built. Settings has a list of KVMs, and each KVM opens in its own window. The owner has one KVM. Not verified yet: two windows at the same
time. A second list entry for the same KVM (for example one through SSH)
tests this.

## Release for friends and family (December 2026)

Built on December 1, 2026: scripts/release.sh, and the changes that make
the first start easier. Apple notarized versions 0.2 (build 31),
0.3 (build 34) and 0.4 (build 40) on that day.
Not verified yet: the tests in release.md. The two-factor login and keyboard layouts below are known
limits in install.md.

## Audio (December 2026)

Built on December 1, 2026: sound and the microphone, both optional. The
tests that remain are in design.md. Before anyone adds the USB microphone to
the current work laptop, the owner decides whether its rules allow it.

## Remote display (December 2026)

Built on December 18, 2026: Remote display in Settings chooses one of the
EDID presets of the device for each KVM, for a new work laptop with a
1920x1200 screen. A View menu came first on the same day; the owner moved
it to Settings. Not verified yet: a change on the device, the new resolution on the remote
machine, and the window size that follows it.

## Basic functions, not in order

- Copy text from the screen with local text recognition (Apple Vision). The
  device cannot read the clipboard of the remote machine. It only sees video
  and acts as a USB keyboard and mouse.
- Capture system keys (Command-Tab, Command-Space) and send them to the
  remote machine. This needs the Accessibility permission.
- Special keys menu: Windows-L, Print Screen, custom shortcuts. The Input
  menu has Send Control-Alt-Delete already (December 2026).
- Swap Command and Control for Windows machines.
- Stream quality and bitrate in the View menu.
- Stats: frame rate, bitrate and measured delay.
- More zoom levels with whole-number scaling.
- Relative mouse mode for games and BIOS screens.
- Two-factor login.
- Keyboard layouts other than US.
- Remember the scale for each KVM. The window position is saved for each
  KVM already.
- ATX power control (`/api/atx`).
- Share a Mac folder as a USB flash drive. The app makes a disk image of the
  folder with hdiutil, uploads it with `/api/msd/write` and connects it.
  After the remote machine ejects it, the app can read the image back with
  `/api/msd/read` and copy changed files to the folder. It is a copy, not a
  live folder: only one computer at a time can write to a USB drive. The
  app asks before it connects a drive. Not for the current work laptop,
  which must not have USB storage.
- Wake-on-LAN (`/api/wol`).
- Web terminal (`/webterm/`) in a native window.
- Find devices on the local network.
- Move the remote pointer to a chosen spot when the Mac pointer leaves the
  window, so that nothing stays in a hover state.

## Deferred

- SSH features of the system ssh that Citadel does not have: ssh-agent,
  ~/.ssh/config, ProxyJump, `Match exec` rules and ECDSA keys. Not needed
  for the owner's setup (October 16, 2026).

- WebRTC video modes. The device offers three. The owner wants Direct H.264
  for now.
- Audio through the SSH tunnel. WebRTC uses UDP, and the tunnel carries only
  TCP.
- H.265. The device supports it and VideoToolbox decodes it. Not tested.
- Virtual media on the current work laptop. The owner must not connect USB
  storage to it. On October 15, 2026, the device presented only a keyboard
  and a mouse: `start_flash`, `start_cdrom` and `enable_mtp` were false and
  no drive was connected.
- Clipboard copy from the remote machine. It needs a helper program on the
  remote machine, and the owner cannot install software on it. Copy text
  from the screen is the substitute.
- Custom EDIDs. The vendor app can make the device emulate a monitor of any
  resolution. The owner does not want this, because the remote machine then
  renders the display poorly (October 15, 2026). The app offers only the
  presets of the device; see "Remote display" below.
