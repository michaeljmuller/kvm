# KVM

A native macOS client for the GL.iNet GL-RM10 (Comet Pro) KVM over IP
device. It replaces the vendor GLKVM app, which wraps the device web page in
an Electron window.

The client connects directly to the device on the local network or a VPN.
It does not use the GL.iNet cloud (AstroWarp). It shows video only in the
Direct H.264 mode of the device and has no audio.

Requirements: macOS 14 or later, Xcode 27 to build, a GL-RM10 that the Mac
can reach over HTTPS.

The project is a beta version for friends and family (December 2026). The
documentation is in docs/. The list of documents is in docs/README.md.
