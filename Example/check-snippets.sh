#!/bin/zsh
# Builds the package for the iOS simulator and type checks the README's push
# snippets (Snippets/) against it in the Swift 5 and the Swift 6 language
# mode. Also builds the package for app extensions only.
set -eu
HERE=${0:A:h}
ROOT=${HERE:h}
DERIVED=${DERIVED:-$ROOT/.build/snippets}
cd "$ROOT"
xcodebuild -scheme Deskwoot -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" -quiet build
xcodebuild -scheme Deskwoot -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED-extension" -quiet APPLICATION_EXTENSION_API_ONLY=YES build
PRODUCTS="$DERIVED/Build/Products/Debug-iphonesimulator"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
for version in 5 6; do
  xcrun swiftc -swift-version $version -sdk "$SDK" -target arm64-apple-ios15.0-simulator -I "$PRODUCTS" -F "$PRODUCTS" \
    -typecheck "$HERE"/Snippets/*.swift
  echo "the snippets compile in the Swift $version language mode"
done
echo "the package builds for app extensions"
