# Requirements

This document lists what the person who asked for the client wants, in
their own terms. How the client meets each point is in design.md.

The client replaces the vendor GLKVM app (version 1.6.0) for a GL.iNet
GL-RM10. The owner finds the vendor app clumsy.

- Picture: a clear signal, as close as possible to sitting at the remote
  machine.
- Responsiveness: low delay for video, keyboard and mouse.
- Connection: direct to the device only. No connection through the GL.iNet
  cloud.
- Away from home: reach the device through an SSH tunnel to
  the external hostname of the owner's server. The owner chooses the route with a simple switch
  when connecting (October 15, 2026). Automatic recognition of the home
  network was built first and judged more complex than needed.
- SSH with the Citadel library. In the SSH settings the owner chooses a key
  or a password, and whether to save the password or be asked for it
  (October 16, 2026).
- Several KVMs in a list, with connections to two at the same time. The
  owner has one KVM now (October 15, 2026).
- Video mode: Direct H.264 only, for now.
- Window: fixed to the size of the screen that the device emulates.
- Controls: all options in normal macOS menus and windows, not inside the
  video.
- Clipboard: paste works in the vendor app. Copy from the remote machine
  does not. The vendor interface for the clipboard is hard to use.
- Command-Tab: when the owner switches to another Mac app with Command-Tab,
  the remote Windows machine receives a Windows key press. This must not
  happen.
- Control-R: the vendor app does not send Control-R. Bash reverse search
  needs it. Control-E works.
- Speakers and microphone: both optional (December 1, 2026). The owner
  chooses the Mac microphone and the Mac sound output in the app
  (December 1, 2026).
- Other people: friends and family get a packaged app that they can install
  without developer tools (December 1, 2026).

Development goes in three stages: a proof of concept, a minimum viable
product, then a list of basic functions that the owner puts in order.
