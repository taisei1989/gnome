#!/bin/sh
# Regenerates the macOS app icon slices in apps/macos/Gnome/Assets.xcassets/AppIcon.appiconset
# (icon_{16,32,128,256,512}x{...}[@2x].png, 10 files) from the CoreGraphics artwork in
# packages/GnomeDesign/Sources/Toast_AppIcon.swift (`AppIconArtwork`, the dark variant is the bundle icon).
#
# The writer is a GnomeDesignTests test that only writes when GNOME_WRITE_APP_ICONS=1; a normal test run checks the
# committed PNGs against a fresh render, so a change to the artwork without a re-run of this script fails the tests.
# Usage: scripts/generate-app-icon.sh [extra swift test args]   (SCRATCH=<dir> overrides the SwiftPM scratch path)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
GNOME_WRITE_APP_ICONS=1 swift test \
  --scratch-path "${SCRATCH:-.build}" \
  --explicit-target-dependency-import-check error \
  --filter 'GnomeDesignTests.*writesTheAppIconSet' "$@"
echo "app icon slices written to apps/macos/Gnome/Assets.xcassets/AppIcon.appiconset"
