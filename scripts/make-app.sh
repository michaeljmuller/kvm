#!/bin/sh
# Build KVM.app in build/ from the Swift package, signed for local use.
# scripts/release.sh builds the app for other people.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
config=${1:-release}
cd "$root/KVMCore"
swift build -c "$config" --product KVM
bin=$(swift build -c "$config" --show-bin-path)/KVM
app="$root/build/KVM.app"
"$root/scripts/bundle.sh" "$bin" "$app" "$(cat "$root/VERSION")" "$(( $(git rev-list --count HEAD) + 41 ))"
# A stable identity keeps the Keychain from asking again after each rebuild.
identity=${KVM_SIGN_IDENTITY:-$(security find-identity -v -p codesigning |
    sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1)}
codesign --force --sign "${identity:--}" "$app"
echo "signed with: ${identity:-ad hoc}"
echo "$app"
