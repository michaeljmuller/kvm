# Release

This document describes how the developer makes a KVM release for friends
and family. Builds for development are in development.md. The instructions
for the person who gets the app are in install.md.

scripts/release.sh builds the app for Apple silicon and Intel. It signs the
app with a Developer ID, a certificate for apps outside the App Store. It
then sends the app to Apple for notarization, an automatic malware scan. It
attaches the result to the app and makes a zip file. The signature includes
the microphone entitlement from scripts/KVM.entitlements. All results are in
build/release/. The script does not change build/KVM.app.

## Setup, once

The release needs a membership in the Apple Developer Program, and a
"Developer ID Application" certificate with its private key in the login
Keychain.

To store the credentials for notarization, the developer does the
following:

1. Make an app-specific password at https://account.apple.com.
2. Run this command with the Apple account and the team ID:

       xcrun notarytool store-credentials kvm-notary \
           --apple-id <Apple account> --team-id <team ID>

3. Type the app-specific password when the command asks for it. The
   password goes into the Keychain, not into the project.

The environment variable `KVM_NOTARY_PROFILE` names another profile than
`kvm-notary`. `KVM_RELEASE_IDENTITY` names another Developer ID Application
identity. The script stops if the identity is of another type.

## Make a release

1. Set the version in the file VERSION. The build number is the number of
   commits plus 41, so it increases with each commit. The offset is there
   because the history was squashed into one commit on December 19, 2026.
2. Run `swift test` in KVMCore.
3. Commit all changes. The script stops if there are uncommitted changes.
4. Run `scripts/release.sh`.
5. Test the zip file as described below.
6. Send the zip file that the script names at the end.

The zip file holds the app, install.md as "Read Me.txt", and the licenses
of the packages. The app also holds the licenses.
scripts/make-licenses.swift collects them. It also collects the copyright
comments in the C code, because some code has no separate license file.

To test the build and the signature without Apple, run
`scripts/release.sh --skip-notarization`. This makes no zip file. Do not
send the result to other people.

If Apple rejects the app, the script prints the log from Apple and makes
no zip file to send.

## Test the zip file

Use another Mac, or another user account on the same Mac. Download the zip
file with a web browser, so that macOS does its checks on a downloaded
app. Then do these tests:

1. Follow install.md from the first step.
2. Select Don't Allow for the local network. Read the message in the
   window. Allow access in System Settings, and connect again.
3. Quit the app and open it again.
4. Use full screen and the smallest available display.
5. Disconnect the network and connect it again.
6. Put the remote machine to sleep, and wake it with a key.
7. Install a newer build over this one. Make sure that the app can still
   read the saved password.

On the Mac of the developer, macOS can ask one time for access to the
saved passwords after a change between a development build and a release.

On December 1, 2026, Apple accepted version 0.4 (build 40). An unpacked copy
of the zip file passed the signature, notarization and Gatekeeper checks on
the Mac of the developer.

Not verified yet (December 1, 2026): the tests above, and the app on an
Intel Mac or on macOS 14.
