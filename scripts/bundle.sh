#!/bin/sh
# Put the KVM binary into an unsigned app bundle. make-app.sh and release.sh call this.
# usage: bundle.sh <binary> <app> <version> <build number>
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
bin=$1 app=$2 version=$3 build=$4
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/KVM"
iconset=$(dirname "$app")/AppIcon.iconset
rm -rf "$iconset"
swift "$root/scripts/make-icon.swift" "$root/assets/AppIcon.svg" "$iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$iconset"
rm -rf "$iconset"
swift "$root/scripts/make-licenses.swift" "$root/KVMCore/.build/checkouts" \
    "$app/Contents/Resources/Third-Party Licenses.txt"
# NSAllowsArbitraryLoads: App Transport Security refuses the self-signed certificate of
# the device when its address is a full DNS name, even after the app accepts it. The app
# connects only over HTTPS and checks the pinned certificate itself.
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>KVM</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>org.themullers.kvm</string>
    <key>CFBundleName</key><string>KVM</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key><true/>
    </dict>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSLocalNetworkUsageDescription</key><string>KVM connects to the KVM device on the local network.</string>
    <key>NSMicrophoneUsageDescription</key><string>KVM sends the microphone to the remote machine when Use Mac Microphone is on.</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
plutil -lint -s "$app/Contents/Info.plist"
