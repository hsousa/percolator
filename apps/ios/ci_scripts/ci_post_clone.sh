#!/bin/sh
# Xcode Cloud runs this after cloning (it looks for ci_scripts next to the workflow's project). docs/releasing.md iOS.
set -eu
# No one can answer the "Trust & Enable" prompt for the SwiftLint build plugin: the same as xcodebuild's
# -skipPackagePluginValidation in build.sh. Macros likewise.
defaults write com.apple.dt.Xcode IDESkipPackagePluginFingerprintValidatation -bool YES
defaults write com.apple.dt.Xcode IDESkipMacroFingerprintValidation -bool YES
