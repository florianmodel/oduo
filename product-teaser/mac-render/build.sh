#!/bin/sh
# Builds the offscreen renderer from a patched COPY of the app sources (the app itself is untouched):
#  - no @main (main.swift drives the views), no server launch or app discovery at init
#  - Speaker/AppState state made settable so the harness can script it
set -e
cd "$(dirname "$0")"
rm -rf build && mkdir -p build/src shots
cp ../../mac/Sources/Oduo/*.swift build/src/
sed -i '' 's/^@main$//' build/src/OduoApp.swift
sed -i '' 's/        refreshSources()$//; s/        Task { await launchServer() }$//; s/private func handle(/func handle(/' build/src/AppState.swift
sed -i '' 's/@Published private(set) var/@Published var/' build/src/Speaker.swift
cp main.swift build/src/main.swift
swiftc -swift-version 5 -O -o build/oduo-render build/src/*.swift -framework ScreenCaptureKit -framework AVFoundation
./build/oduo-render "$PWD/shots" "${1:-../assets/transcript-events.json}"
