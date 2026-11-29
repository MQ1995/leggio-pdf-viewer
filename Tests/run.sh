#!/bin/zsh
# Usage: Tests/run.sh file.pdf [screenshot folder]
set -euo pipefail
pdf="${1:A}"
shots="${2:+${2:A}}"
cd "${0:A:h}/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Sources/Reader/PageLayout.swift Tests/layout.swift -o "$work/layout"
"$work/layout" | tail -1
sources=(Sources/Reader/*.swift)
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -module-name LeggioTests \
    -I Vendor/pdfium/include -L Vendor/pdfium/lib -Xlinker -rpath -Xlinker "$PWD/Vendor/pdfium/lib" \
    ${sources:#*/main.swift} Tests/app/main.swift -o "$work/LeggioTests"
"$work/LeggioTests" "$pdf" $shots
