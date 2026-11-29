#!/bin/bash
set -euo pipefail

expected_os="${1:?Expected macOS major version}"
expected_swift="${2:?Expected Swift major.minor version}"
logs=.build/ci-logs
mkdir -p "$logs" .build/ci-artifact

check_environment() {
  {
    sw_vers
    uname -m
    xcodebuild -version
    swift --version
    xcrun --find sourcekit-lsp
  } 2>&1 | tee "$logs/environment.log"
  test "$(sw_vers -productVersion | cut -d. -f1)" = "$expected_os"
  test "$(uname -m)" = arm64
  compiler_version="$(swift --version | sed -n '1s/.*Swift version \([0-9]*\.[0-9]*\).*/\1/p')"
  test "$compiler_version" = "$expected_swift"
}

run_check() {
  local name="$1"
  shift
  "$@" 2>&1 | tee "$logs/$name.log"
}

inspect_release() {
  binary="$(swift build -c release --show-bin-path)/swift-lsp"
  {
    test "$(lipo -archs "$binary")" = arm64
    otool -l "$binary"
    otool -L "$binary"
  } > "$logs/release-metadata.log"
  grep -Eq 'minos 15\.0([[:space:]]|$)' "$logs/release-metadata.log"
  run_check help "$binary" --help
  run_check version "$binary" --version
  cp "$binary" .build/ci-artifact/swift-lsp
  shasum -a 256 .build/ci-artifact/swift-lsp | tee "$logs/release-sha256.log"
}

phases=(environment lint debug tests release inspect)
selected="${3:-all}"
if [[ "$selected" != all ]]; then phases=("$selected"); fi
for phase in "${phases[@]}"; do
  case "$phase" in
    environment) check_environment ;;
    lint) run_check lint swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests ;;
    debug) run_check debug swift build --disable-automatic-resolution ;;
    tests) run_check tests swift test --disable-automatic-resolution ;;
    release) run_check release swift build -c release --disable-automatic-resolution ;;
    inspect) inspect_release ;;
    *) echo "Unknown CI phase: $phase" >&2; exit 2 ;;
  esac
done
