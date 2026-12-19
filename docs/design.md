# Design

This document describes how the client is built and why. The wishes behind
it are in requirements.md. Build steps are in development.md.

## Overview

The client is a Swift app. Its only third-party code is the SSH client
library Citadel and the libraries it builds on (see SSH tunnel below).
KVMCore is a Swift package. It holds the device protocol, the H.264 handling and the HID
encoder. HID (human interface device) here means keyboard and mouse input.
The app uses AppKit for the video window and input. Apple VideoToolbox
decodes the video in hardware.

The vendor app is not a reference. It is an Electron window that loads the
device web page (https://<device>) in an iframe. All protocol knowledge
comes from that web page and from the PiKVM API documentation. The device
firmware is a GL.iNet fork of PiKVM kvmd. The probe reported kvmd version
4.82.

## Device protocol

All paths are on https://<device>. The device uses a self-signed TLS
certificate.

The client takes only the IP address or name from a pasted web address. It
rejects ports other than 443. Settings does not save an address that is not
valid. A saved address that is not valid gives a message and no retry.

App Transport Security (ATS), the macOS rules for secure connections,
refuses a self-signed certificate for a full DNS name. It refuses it even
after the app accepts it. A test on December 1, 2026, with an app bundle
and a local HTTPS server showed this. An IP address and `localhost` worked.
The Info.plist therefore sets `NSAllowsArbitraryLoads`, and the same test
then worked with the DNS name. The client still uses only HTTPS and WSS,
and it sends the password only after it checks the pinned certificate.

Authentication:

- `POST /api/auth/login` with form fields `user` and `passwd`. The web page
  always sends `user=admin`. The response sets the cookie `auth_token`.
- `GET /api/auth/check` returns 200 for a valid session and 401 without one.
- Most other paths return 401 without a session.

Video in Direct H.264 mode:

1. `POST /api/streamer/set_params?video_format=0` selects H.264. The value 1
   selects H.265.
2. The client opens `wss://<device>/api/media/ws?auth_token=<token>`.
3. The device sends text: `{"event_type":"media","event":{"video":{"h264":
   {"profile_level_id":"42E01F"}}}}`.
4. The client sends text:
   `{"event_type":"start","event":{"type":"video","format":"h264"}}`.
5. The device sends binary frames: byte 0 is 0x01, byte 1 is 1 for a
   keyframe and 0 otherwise, and the rest is H.264 in Annex B format.
6. The client sends the single byte 0x00 once a second as a ping. The device
   answers with the single byte 0xFF. After five missed answers the web page
   closes the connection. A ping also makes the device send a keyframe.

The device runs the video encoder only while a client holds `/api/ws` open.
The client must open that socket before video starts.

Keyboard and mouse go over `wss://<device>/api/ws` as binary messages. The
byte layout matches the web page encoder:

- Key: 0x01, state (1 down, 0 up), then the key name in ASCII, for example
  `KeyA`, `ControlLeft`, `MetaLeft`.
- Mouse button: 0x02, state, then `left`, `right`, `middle`, `up` or `down`.
- Absolute move: 0x03, then x and y as big-endian 16-bit signed values. The
  range -32768 to 32767 covers the remote screen.
- Relative move: 0x04, squash flag, then pairs of signed 8-bit dx and dy.
- Wheel: 0x05, squash flag, then signed 8-bit dx and dy.

The same socket carries JSON state events from the device. The web page
sends `{"event_type":"ping","event":{}}` as a keep-alive.

Other paths in use:

- `POST /api/hid/print`: types the request body as text on the remote
  machine.
- `GET /api/streamer`: encoder state, limits and current parameters.

## Video findings from the proof of concept

Measured on October 15, 2026, with kvmprobe against the GL-RM10:

- Encoder: RV1126-H264, High profile, 4:2:0 color, 1920x1080 at 60 fps.
- Bitrate limit: 20000 kbit/s, which is also the current setting. A
  screen with little motion uses about 1000 kbit/s.
- Keyframe interval: 60 frames, so one keyframe each second.
- Frame gaps: median 16.5 ms, 95th percentile 18.1 ms.
- The web page quality presets only set `h264_bitrate` and `h264_gop`. The
  preset named Lossless is 20000 kbit/s with GOP 60. It is not lossless.
- The device also offers `zero_delay` and `venc_mode`. Their effect on delay
  is not measured yet.

Because the color is 4:2:0, color detail has half the resolution of the
image. Colored text can show a small color fringe. The client cannot change
this.

## Audio

Sound and the microphone use a second connection, a WebRTC session without
video. The video stays in Direct H.264 mode. The web page of the device
offers no audio in that mode, but the device allows both at the same time.
Both are off by default.

The signaling goes over `wss://<device>/pion/ws` as JSON text:

1. The client sends `{"type":"config","video":false,"speaker":true,
   "mic":false,"hid":false,"offerer":true}`, with the choices of the user.
2. The client sends `{"type":"offer","sdp":"..."}`. The value is the base64
   form of the JSON session description. Sound is a receive-only audio
   section, and the microphone is a separate send-only section.
3. The device sends an `answer` in the same form. Both sides send
   `candidate` messages with their network addresses.

The audio is stereo Opus at 48 kHz. The client uses no STUN or TURN servers
(helpers for connections across networks). The device offered its local
addresses, and also its public address. The client also sends a WebSocket
ping every 5 seconds, because the signaling is silent after the start. If
the audio fails, the client tries again after 5 seconds. The video continues.

WebRTC comes from WebKit, in a transparent web view of one point in the KVM
window. The web view takes no keyboard or mouse input. The page is part of
the app and loads nothing from the network. Swift code does the signaling,
so the pinned certificate applies to it. Findings from tests on
December 1, 2026:

- WebKit plays sound only if the web view is in a window. The window can
  stay closed. Without a window, data arrives but `play()` never finishes.
- WebKit starts the microphone only if that window is visible. Otherwise
  `getUserMedia` never finishes. After the start, the window can be hidden.
  Tests with the simulated microphone of WebKit showed both. The first
  build used a window that never opened. With the microphone on, it made no
  connection, so the sound stopped too. If the microphone does not start in
  8 seconds, the client now turns it off and connects the sound again.
- WebKit has no `getUserMedia` (the microphone function) if the Info.plist
  has no `NSMicrophoneUsageDescription`. The page also needs an https
  address, so it has the address https://kvm.invalid/, which does not exist.

A release uses the hardened runtime, which also needs the entitlement
`com.apple.security.device.audio-input` (scripts/KVM.entitlements).

The microphone needs the USB microphone of the device. `GET
/api/system/otg_functions` returns the USB devices that the remote machine
sees, and `POST` with `enable_mic=true` or `false` changes them. The client
asks before each change. The device has a limited number of USB endpoints
(data channels). The client uses the endpoint numbers from the web page, and
refuses to add the microphone above 9. The web page allows 9 or 10,
depending on the processor.

The microphone choice is not saved. It belongs to one connection, so the
microphone does not come back on after a reconnect, for example when the Mac
wakes. Switching it off ends the capture and starts a new session for the
sound. The microphone uses echo cancellation, unlike the web page, to keep
sound from the Mac speakers out of it.

Audio > Microphone selects the Mac microphone. The choice applies to all
KVMs, because it belongs to the Mac. The client saves the name of the
microphone, because WebKit has its own ids that change. If two microphones
have the same name, the list shows one of them, and the client uses the
first one that WebKit finds. A new choice starts the audio again if the
microphone is on.

WebKit lists the microphones only while one is open. To find a chosen
microphone, the client first opens the default one for a short time. It
sends nothing from it. It then closes the default microphone, opens the
chosen one and compares its name. If the chosen microphone is missing, the
client turns the microphone off and shows a message. It does not use the
default, because that can send sound that the user did not choose to send.

Audio > Speakers selects the Mac sound output, also for all KVMs. The client
saves the UID of the output, a Core Audio id that stays the same when the
output is connected again. With System Default, WebKit plays the sound. With
a chosen output, the app plays it:

1. An AudioWorklet (audio code in the page) sends blocks of 20 ms to the
   app as 16-bit stereo samples at 48 kHz.
2. PCMBuffer waits for 60 ms of sound before it plays, at the start and
   after each gap. Above 200 ms it drops the oldest sound and keeps 60 ms.
   The clocks of the KVM, WebKit and the output are not exactly equal, so a
   short gap or skip can occur at times.
3. A Core Audio output unit plays the sound on the chosen output. The unit
   does not follow the system default, unlike AVAudioEngine.

A change of the output does not start the WebRTC session again, so it does
not interrupt the microphone. If the chosen output is missing, there is no
sound and the window title says so. The client does not use another output,
because that can play a private call on speakers. When Core Audio reports a
change of the devices, the client looks for the output again.

WebKit can also select an output (`setSinkId`), but the client does not use
it. WebKit lists the outputs only after the page opened a microphone. Sound
alone would then need the microphone permission, and each connection would
open the microphone for a short time.

Audio works only on a direct connection. WebRTC uses UDP, and the SSH tunnel
carries only TCP. With the SSH switch on, the client never tries the device
address, so it starts no audio.

Rejected options:

- A WebRTC library for macOS. It adds a large third-party binary to the app.
- The Janus gateway of the device (`/janus/ws`). Its protocol has more steps
  than Pion.

Tested on December 1, 2026, with firmware 1.10.1 and the audio code of the
app in a test program: a 47-second session played without a break, and a
second session started after the first. Another test negotiated the
microphone with a silent test track, but sent no audio.

On the same day, after the fix for the hidden window, the audio code passed
two more tests in a test program. The program used the simulated microphone
of WebKit and sent only silence. Sound and the microphone connected together
in a visible window, and both continued to carry data after the window was
hidden. In a hidden window, the microphone stopped after 8 seconds, and the
sound then connected. In a separate test, WebKit continued to play a local
track after its window was hidden, with and without the simulated
microphone. It pauses only a muted player, and the app never mutes its
player.

The choice of the microphone was tested with the page script of the app and
the simulated microphones of WebKit, without a device. The script used the
default and a chosen microphone correctly. It used no microphone when the
chosen one was missing, when the audio stopped during the start, and in a
hidden window.

The choice of the output was tested with the page script and the playback
code of the app, a local tone and no device. The test measured the sound at
the output unit and replaced it with silence. The sound reached the built-in
speakers and a USB output at the correct level. A missing output got no
sound. Changes between a chosen output and the default worked, also in a
hidden window. The sound had one gap near the start, probably because the
simulated microphone closed at that time.

The owner heard sound on that day, but probably from a test program. The
app added the USB microphone to the remote machine, and macOS asked for the
microphone permission. With the fix, the app opened the built-in microphone
and the audio connected, as the log of WebKit and the app shows. Not
verified yet: audible sound from the app with the fix, echo cancellation,
microphone sound on the remote machine, the Microphone menu with real
microphones, the Speakers menu, audible sound on a chosen output, its delay
and its echo cancellation, an output that is disconnected during use, removing the USB microphone, and other firmware versions.

## Display scale

The window shows the remote screen at a whole-number scale with
nearest-neighbor filtering, so the picture is not resampled. There are two
exceptions: full screen, and a Mac screen that is too small. If the window
does not fit at the chosen scale, the client uses the largest scale that
fits, with smoothing. Before December 1, 2026, it changed to Pixel for
Pixel. That was too small to read on a MacBook, and did not help on a
display that is not Retina. The client calculates the size again when the
displays change. If the size of the window changes, the client also moves
the window onto the screen.

- Actual Size: one remote pixel fills one point, which is 2x2 physical
  pixels on a Retina display. A 1920x1080 remote screen makes a window of
  1920x1080 points.
- Pixel for Pixel: one remote pixel fills one physical pixel. On a Retina
  display the window is half the size of Actual Size.

In the proof of concept the owner found Actual Size (then named Point Size)
as legible as the vendor app. Pixel for Pixel was too small to read on a
display scaled to look like 3840x1620.

The device presents an EDID (the monitor description that the remote
machine reads over HDMI), and the remote machine picks its output from it.
On October 15, 2026, `GET /api/upgrade/get_edid` returned an ASUS ROG
PG248Q with a preferred mode of 1920x1080 at 60 Hz, a range of 24 to 60 Hz,
and audio. The owner chose this EDID earlier in the vendor app.

## Remote display

The Remote display choice in Settings lists the 15 EDID presets of the
vendor web page for the GL-RM10, for each KVM. The default keeps the EDID
of the KVM. It is a setting and not a menu, because a monitor seldom
changes, and because the remote machine treats each change as a new
monitor (December 18, 2026). The web page has a 16th preset, a 4K EDID for the GL-RM4PE only, which the
list leaves out. KVMCore/Sources/KVMCore/EDIDPresets.swift holds the
presets. They come from the web page script of the firmware of December
2026. Each menu item shows the preferred mode of its EDID, decoded from the
first detailed timing. The AOC preset that the web page calls 120 Hz
prefers 90 Hz; the web page says to set 120 Hz on the remote machine by
hand.

When a KVM has a choice, the client reads its EDID at each connection
with `GET /api/upgrade/get_edid`. The answer is hex text, 16 bytes on each
line. If the EDID is not the chosen one, the client sends it without a
question with `POST /api/upgrade/edid`, as the multipart form field
`edid`, in the same text layout as the web page. So the client also
changes back an EDID that someone set on the web page. The window follows
the new resolution in the stream, as for any change of resolution. If the
KVM does not accept the EDID, the client tells once for each choice, and
not again at each reconnection. The client does not offer custom EDIDs.

The web page also has "device identity" sets that change the EDID and the
USB identity (vendor and product ids) together, and restart the device.
The client does not change the USB identity.

## No HDMI signal

The client expects a frame at least every 5 seconds, and otherwise it
connects again. This limit does not apply while the device reports no HDMI
signal. The connection stays open, so that a key press can wake the remote
machine. The heartbeat of the media socket still finds a lost connection.
When the signal returns, the client asks for a keyframe and the limit
applies again. Not verified yet: this behavior with a remote machine that
sleeps.

## Delay

The client shows each frame as soon as it is decoded. There is no jitter
buffer. Frames carry the attachment `DisplayImmediately`. In the proof of
concept the owner saw remote mouse motion appear quickly. The delay is not
measured with a clock yet.

## KVM list

The user interface calls each device a KVM. Settings holds a list of KVMs.
Each KVM has a name, an address, a user, a password, an SSH host, the SSH
switch and the pinned certificate fingerprint. The client pins the
certificate for each KVM, not for each address, because two KVMs on
different networks can have the same private address. A changed address
clears the pin.

Each KVM opens in its own window with its own connection, so several KVMs
can stream at the same time. The menus act on the window in front. The View
options (scale, Mac pointer) apply to all windows. The Connection menu lists
the KVMs, with a check mark for each connected one, and ends with Edit
KVMs. At launch the client reopens the windows that were open at the last
quit, or the KVM used last when none were open. Connection > Connect with no KVM window in front opens the KVM used
last.

On October 15, 2026, the device streamed to two clients at the same time:
the app and kvmprobe each received the full stream at 60 fps. Not verified
yet: two KVM windows in the app at the same time.

## Connection route

The owner chooses the route for each KVM. Connection > Use SSH Tunnel
(Command-Control-T) and the "Use SSH tunnel" switch in Settings set the same
preference. Changing it in the menu reconnects at once. With the switch off, or with no SSH host,
the client connects directly to the device address. With the switch on, it
connects only through the tunnel and never tries the device address.

Automatic choice of the route was built on October 15, 2026, and removed
the same day. The client recognized the home network by the MAC address of
the default gateway and learned it after a direct connection. The owner
preferred a switch, which is easier to predict. Other rejected options:

- Try the device address first, then SSH. On another network this delays
  every connection, and the same private address can belong to another
  device.
- The Wi-Fi network name. macOS gives it only with the location permission,
  and it does not cover Ethernet.

Closing the window disconnects but leaves the app running, as for other
macOS apps with one main window. Connection > Connect or a click on the
Dock icon opens the window and connects again.

## SSH tunnel

The client makes the SSH connection itself with Citadel 0.12.1, a Swift SSH
library on SwiftNIO. It listens on a free port on 127.0.0.1. For each
connection to that port, it opens an SSH channel (direct-tcpip, the channel
type of `ssh -L`) to port 443 of the device address. The listener, its
connections and the SSH connection share one SwiftNIO event loop, because
the code that copies bytes between a connection and its channel touches
both. The pinned certificate still identifies the device. When the SSH
connection drops, the client opens a new one. When macOS reports a network
change while the client waits to retry, it retries at once.

Each KVM has these SSH settings: server, port, user (default: the Mac user
name), login with a key file or a password, and whether the Keychain keeps
the password or key passphrase. Key files must be OpenSSH ed25519 or RSA
keys, with or without a passphrase. Without a saved secret, the client asks
in a sheet on the window when it needs one, and keeps the answer in memory
until the window closes. The sheet has a "Save in Keychain" box. After a
rejected password or passphrase, the client asks again. A key without a
passphrase that the server rejects stops the attempt without a retry.

The client pins the SSH host key for each KVM on first use, like the device
certificate. It shows the fingerprint in the format of `ssh-keygen -l`
(SHA256:...) and warns when the key changes. A changed server or port
clears the pin. Citadel allows 10 seconds for the handshake and the login.
That is too short to compare a fingerprint. If the key is new or changed,
the client therefore ends the connection before it asks. After Trust, it
stores the key and connects again. The new connection must show the
accepted key. While a question is open, the client starts no retry.
Settings shows the pinned fingerprint and can forget it.

Citadel depends on a fork of apple/swift-nio-ssh at
github.com/Wellz26/swift-nio-ssh, version 0.3.7. The Citadel project keeps
this fork, and it adds fixes and features (for example certificate login)
to the Apple code. Package.resolved pins the exact revision.

The system ssh (/usr/bin/ssh run as a separate process) was used before
October 16, 2026. The owner asked for Citadel, to choose the login method
and to type passwords in the app. Lost with the change: ~/.ssh/config,
ssh-agent, known_hosts, ProxyJump and `Match exec` rules. The owner's
config uses a `Match exec` rule that sends the alias of the server to
another host name when Tailscale runs. The app does not follow such rules.
At the first start after the change, the client converted the old SSH host
field, looking up plain HostName, User, Port and IdentityFile entries in
~/.ssh/config.

Tested on October 16, 2026, from the home network through the external
hostname of the owner's server with the owner's personal key: kvmprobe got
the stream at 60 fps, and the app streamed through the tunnel with no ssh
process. The host key matched the output of `ssh-keyscan`. Not verified
yet: password login, the passphrase and host key dialogs, recovery after a
lost SSH connection, and a connection from outside the home network.

## Local network permission

When macOS blocks the app from the local network, the error can be the same
as for a Mac without a network. The message therefore names both causes.
Not verified yet: the message after a click on Don't Allow.

## Keyboard

The client maps each key by its macOS key code to a kvmd key name, so the
keyboard layout of the remote machine decides the character. The keys F13,
F14 and F15 send Print Screen, Scroll Lock and Pause.

These shortcuts stay with the Mac: Command-Q, Command-W, Command-H,
Command-M, Command-comma and every Command-Control chord. The app menus use
Command-Control chords. All other keys go to the remote machine, Control-R
included.

A Command press on its own is held back. The client sends it only when
another key or a mouse button follows. If the window loses focus, the client
drops the held-back press and releases every key that the remote machine
sees as pressed. A lone Command press and release becomes a Windows-key tap,
with two exceptions:

- macOS took a key while Command was down, for example the Tab of
  Command-Tab. CGEventSource reports the time of the last key press in the
  session, and the client compares it with the time of the Command press.
- The app lost focus within 150 ms after the release.

AppKit sends no keyUp for a key released while Command is down. The app
subclass of NSApplication passes those events to the video view, and a
Command release also releases all other keys.

Input > Send Control-Alt-Delete first releases all keys on the remote
machine. It then presses Control, Alt and Delete, and releases them in
reverse order. The menu item helps people who do not know that Fn-Delete
sends Delete on a compact Mac keyboard. It has no shortcut, because the
keyboard can send the same keys. It also works without a video signal. Not
verified yet: the menu item and the typed keys on a Windows machine.

The Edit menu has the standard shortcuts (Command-X, -C, -V, -A, -Z) for the
text fields in Settings and in dialogs. While the video has the keyboard,
these keys go to the remote machine, because the video view gets them
before the menu. Not verified yet: these shortcuts in a running app.

## Mouse

The client sends absolute positions. It sends at most one move per screen
refresh and sends the current position before each button event. Scroll
deltas from a trackpad add up until they reach 12 points, then the client
sends one wheel step.

## Decisions

- Direct H.264 instead of WebRTC. It needs no WebRTC library, and on a local
  network TCP loss is rare. WebRTC (the default mode of the device web page)
  handles lossy links better. It is deferred for video, see to-do.md. Audio
  uses WebRTC, see Audio.
- No cloud. The owner does not want connections through the GL.iNet cloud.
- A Swift package for the core, so that the protocol code has unit tests
  that run with `swift test`.
- Citadel for SSH instead of the system ssh, see SSH tunnel.
- A Swift package executable and a script for the app bundle, instead of an
  Xcode project. A project file is hard to keep correct by hand, and the
  app needs no Xcode-only build features yet. Xcode can open
  KVMCore/Package.swift directly.
