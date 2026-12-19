# Development

This document describes how to build, test and run the project. The design
is in design.md.

## Tools

- Xcode 27, which includes Swift 6.4.
- No other tools. Swift Package Manager downloads the dependencies (Citadel
  and the SwiftNIO libraries) at the first build. Package.resolved pins
  their versions.

## Password

The tools read the device password from the environment variable
`KVM_PASSWORD`. The user name comes from `KVM_USER` and defaults to
`admin`. Keep the password in the gitignored file `.env` at the project
root:

    KVM_PASSWORD=...

## The app

scripts/make-app.sh builds build/KVM.app from the Swift package. The
argument `debug` makes a debug build. The default is `release`. The file
VERSION holds the version. scripts/bundle.sh makes the app bundle and its
Info.plist, for this script and for scripts/release.sh. Releases for other
people are in release.md.

    scripts/make-app.sh
    open build/KVM.app

The script signs the app with the first "Apple Development" identity in the
login Keychain. The environment variable `KVM_SIGN_IDENTITY` names another
identity. Without an identity, the script signs ad hoc. An ad hoc signature
changes with each build, so macOS asks again for access to the stored
password after each rebuild. A stable identity prevents this after the
first "Always Allow".

Do not rebuild while the app runs. A running app whose file changed on disk
cannot read its Keychain item.

On first start the app opens Settings. The app stores the KVM list as
JSON under the key `devices` in its preferences (domain
`org.themullers.kvm`). It stores each password in the login Keychain on the
Mac, with the service "KVM device password" and the id of the KVM as the
account. macOS asks for permission to use the local network at the first
connection.

Version 0.1 kept one device in the keys `host`, `user`, `sshDestination`,
`useSSH` and `fingerprint.<host>`, with the Keychain account `user@host`.
The app moves these into the KVM list at the first start and then
deletes them.

## Log

The app writes connection failures to the system log with the subsystem
`org.themullers.kvm`. The window shows a short message; the log has the
full error.

    log show --last 1h --predicate 'subsystem == "org.themullers.kvm"'

## Build and test

    cd KVMCore
    swift build
    swift test

The unit tests use throwaway SSH keys in KVMCore/Tests/KVMCoreTests/Fixtures.
They grant access to nothing. SessionTests starts an SSH server on a free
port on 127.0.0.1. One of its tests takes 12 seconds, because it waits
longer than the SSH login limit.

## kvmprobe

kvmprobe logs in, records the Direct H.264 stream to a file and prints
stream statistics. The optional arguments set the bitrate in kbit/s and the
keyframe interval in frames.

    set -a; . ./.env; set +a
    KVMCore/.build/debug/kvmprobe 192.168.4.42 10 captures/test.h264 [bitrate] [gop]

The directory `captures/` is gitignored. With `KVM_SSH=user@host[:port]`
set, kvmprobe goes through an SSH tunnel. It logs in with the key file in
`KVM_SSH_KEY` (passphrase in `KVM_SSH_PASSPHRASE`), or else with the
password in `KVM_SSH_PASSWORD`. It prints the fingerprint of the SSH host
key and accepts any host key.

    KVM_SSH=<your user>@<your server's external hostname> \
    KVM_SSH_KEY=<your personal key> \
        KVMCore/.build/debug/kvmprobe 192.168.4.42 8

## App icon

The icon is assets/AppIcon.svg (design A, Remote Screen, chosen on October
16, 2026). scripts/bundle.sh renders it into the sizes of an iconset with
scripts/make-icon.swift and packs them with `iconutil` into
Contents/Resources/AppIcon.icns. To change the icon, edit the SVG and run
the script again. If the Dock keeps the old icon, run `touch build/KVM.app`.

## Layout check

The app draws its Settings window into a PNG file and quits when started
with `--snapshot-settings`:

    KVMCore/.build/debug/KVM --snapshot-settings /tmp/settings.png

The development binary reads the preferences domain `KVM`, not the domain
of the app bundle. Write a sample KVM list to that domain first, with an id
that has no Keychain entry, and delete the domain afterwards.


## Proof-of-concept window

    set -a; . ./.env; set +a
    KVMCore/.build/debug/KVMPoC 192.168.4.42 [bitrate] [gop]

Menu commands:

- View > Actual Pixels (Command-1) and View > Point Size (Command-2).
- Test > Send Key A (Command-Control-A).
- Test > Request Keyframe (Command-Control-K).
