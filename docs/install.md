# Install KVM

This document describes how to install and start KVM, a Mac app for the
GL.iNet GL-RM10 (Comet Pro). It is for the person who uses the app.
scripts/release.sh copies it into the zip file as "Read Me.txt".

KVM is a beta version.

## Requirements

- macOS 14 or later.
- A GL-RM10. Other models are not tested.
- A network connection from the Mac to the GL-RM10, directly or through an
  SSH server. The app does not use the GL.iNet cloud.

## First start

1. Open the zip file and move KVM to the Applications folder.
2. Open KVM. If macOS asks for permission to open an app from the
   internet, click Open.
3. In Settings, click + to add a KVM.
4. Type the IP address and the password of the GL-RM10. The user is
   `admin`, as on its web page.
5. Click Save and Connect.
6. If macOS asks for access to the local network, click Allow.
7. The app shows the fingerprint of the certificate, a code that identifies
   the GL-RM10. Connect for the first time on a trusted network, and click
   Trust.

## Use

Command-Control shortcuts and Command-Q, -W, -H, -M and -comma stay with
the Mac. The app sends other keys to the remote machine, except keys that
macOS takes first, such as Command-Tab and Command-Space. Input > Paste as
Keystrokes (Command-Control-V) types the text from the Mac clipboard on the
remote machine.

Input > Send Control-Alt-Delete sends that key combination to the remote
machine. The keyboard can also send it. On a Mac keyboard, Option is Alt. On
a MacBook, press Control-Option-Fn-Delete. Without Fn, the Delete key sends
Backspace.

If the remote screen does not fit on the Mac screen, the app makes the
picture smaller. A smaller picture is less sharp. View > Enter Full Screen
(Command-Control-F) gives the picture the most space.

Remote display in Settings chooses the monitor that the KVM shows to the
remote machine, and so its screen resolution. Choose the one that matches
the screen of the remote machine, for example 1920 x 1200 for a laptop with
a 16:10 screen. The app changes the KVM when it connects. The change
applies to everyone who uses this KVM. If the resolution does not change,
set it in the display settings of the remote machine, or restart it.

Sound and the microphone are optional, and both are off at first:

- Audio > Play Remote Sound plays the sound of the remote machine on the
  Mac. The app saves this choice for each KVM. The remote machine must send
  its sound to the HDMI display.
- Audio > Speakers selects the Mac sound output for all KVMs. System Default
  uses the output from System Settings > Sound. If the selected output is
  not connected, there is no sound. The title of the window then shows
  "speakers not connected". The sound returns when the output is connected
  again. With the microphone on, headphones prevent an echo. Echo
  cancellation can fail for an output other than the default.
- Audio > Use Mac Microphone sends the Mac microphone to the remote machine.
  The title of the window then shows "microphone on". The microphone is
  always off after a new connection. macOS asks for permission the first
  time. Keep the window visible while the microphone starts.
- Audio > Microphone selects the Mac microphone for all KVMs. System Default
  uses the input from System Settings > Sound. If the selected microphone is
  not connected, the app shows a message and does not use another one.

The microphone needs a USB microphone on the remote machine, which the
GL-RM10 can simulate. If it is missing, the app asks before it adds it. If
an organization manages the remote machine, make sure that its rules allow
this. On the remote machine, select the new microphone as the input. The USB
microphone stays after the app disconnects. Audio > Remove USB Microphone
from Remote Machine removes it.

## Limits

- Sound and the microphone do not work through an SSH tunnel.
- Sound and the microphone were tested only with firmware 1.10.1 of the
  GL-RM10. The tests did not include sending real microphone sound.
- The app does not support two-factor login. A GL-RM10 with two-factor
  login can look like it rejects the password.
- Paste as Keystrokes is made for US keyboard layouts.
- The app sets the video format of the GL-RM10 to H.264. This can also
  change the video format on its web page.

## Problems

If the app cannot reach the GL-RM10, do these checks:

1. Open https:// followed by the IP address in a web browser on the same
   Mac. This shows whether the Mac can reach the GL-RM10.
2. Make sure that System Settings > Privacy & Security > Local Network
   allows KVM. If it does not, turn it on and open KVM again.
3. In Settings in KVM, make sure that the address is correct.

## Update

1. Quit KVM.
2. Replace KVM in the Applications folder with the new version. The KVM
   list and the saved passwords stay on the Mac.
