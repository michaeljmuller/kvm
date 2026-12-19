#!/bin/sh
# Build KVM for other people: universal, signed with a Developer ID, notarized, zipped.
# Everything goes to build/release/. docs/release.md describes the setup.
# usage: release.sh [--skip-notarization]
#   --skip-notarization  stop after signing, without contacting the notary service and
#                        without making a zip file
set -eu
fail() { echo "release.sh: $*" >&2; exit 1; }

notarize=yes
case ${1:-} in
    '') ;;
    --skip-notarization) notarize=no ;;
    *) fail "unknown argument: $1" ;;
esac

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
version=$(cat VERSION)
# The history was squashed into one commit on December 19, 2026, after build 43.
# The offset keeps the build numbers increasing.
build=$(( $(git rev-list --count HEAD) + 41 ))
profile=${KVM_NOTARY_PROFILE:-kvm-notary}
out="$root/build/release"
name="KVM $version"
app="$out/$name/KVM.app"
zip="$out/KVM-$version-$build.zip"

if [ "$notarize" = yes ]; then
    [ -z "$(git status --porcelain)" ] || fail "commit all changes first; the build number is the commit count"
fi

identity=${KVM_RELEASE_IDENTITY:-$(security find-identity -v -p codesigning |
    sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1)}
case $identity in
    "Developer ID Application:"*) ;;
    *) fail "no Developer ID Application identity in the Keychain" ;;
esac
if [ "$notarize" = yes ]; then
    xcrun notarytool history --keychain-profile "$profile" >/dev/null ||
        fail "cannot use the notarytool profile $profile; see docs/release.md"
fi

# Remove old results first, so that a failed run leaves nothing to send by mistake.
rm -rf "$out"
mkdir -p "$out/$name"

cd "$root/KVMCore"
swift package resolve --force-resolved-versions
swift build -c release --arch arm64 --arch x86_64 --product KVM
bin=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/KVM
cd "$root"
for arch in arm64 x86_64; do
    lipo "$bin" -verify_arch "$arch" || fail "the binary has no $arch code"
done

scripts/bundle.sh "$bin" "$app" "$version" "$build"
codesign --force --options runtime --timestamp --entitlements scripts/KVM.entitlements --sign "$identity" "$app"
codesign --verify --strict --verbose=2 "$app"
echo "signed with: $identity"

if [ "$notarize" = no ]; then
    echo "not notarized, do not send: $app"
    exit 0
fi

# notarytool takes a zip file. The ticket can only be attached to the app itself, so this
# zip file is for the upload only.
upload="$out/upload.zip"
result="$out/notary.plist"
ditto -c -k --keepParent "$app" "$upload"
xcrun notarytool submit "$upload" --keychain-profile "$profile" --wait --output-format plist > "$result" ||
    { cat "$result"; fail "the submission failed"; }
status=$(plutil -extract status raw -o - "$result") || { cat "$result"; fail "no status from the notary service"; }
if [ "$status" != Accepted ]; then
    id=$(plutil -extract id raw -o - "$result")
    xcrun notarytool log "$id" --keychain-profile "$profile" || true
    fail "notarization status: $status"
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

cp docs/install.md "$out/$name/Read Me.txt"
cp "$app/Contents/Resources/Third-Party Licenses.txt" "$out/$name/"
ditto -c -k --keepParent "$out/$name" "$zip"
rm -f "$upload" "$result"
echo "ready to send: $zip"
