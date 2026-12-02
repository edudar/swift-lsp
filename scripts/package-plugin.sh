#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
dest_dir="$repo_root/plugins/swift-lsp/bin"
binary_path=""
skip_build=false
dry_run=false

usage() {
  cat <<'EOF'
Usage: scripts/package-plugin.sh [options]

Build (or reuse) the release arm64 swift-lsp binary, verify its architecture and
minimum macOS 15.0 deployment target, and stage it into plugins/swift-lsp/bin/.

Options:
  --binary <path>   Use an existing swift-lsp binary instead of building.
  --dest <dir>      Destination directory (default: plugins/swift-lsp/bin).
  --skip-build      Reuse the existing release build output without rebuilding.
  --dry-run         Verify inputs and print actions without writing output.
  -h, --help        Show this help message and exit.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --binary)
      binary_path="${2:?Missing path for --binary}"
      shift 2
      ;;
    --dest)
      dest_dir="${2:?Missing directory for --dest}"
      shift 2
      ;;
    --skip-build)
      skip_build=true
      shift
      ;;
    --dry-run)
      dry_run=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$binary_path" ]]; then
  if [[ "$skip_build" == false ]]; then
    swift build --package-path "$repo_root" -c release --disable-automatic-resolution
  fi
  bin_dir="$(swift build --package-path "$repo_root" -c release --disable-automatic-resolution --show-bin-path)"
  binary_path="$bin_dir/swift-lsp"
fi

if [[ ! -x "$binary_path" ]]; then
  echo "Binary not found or not executable: $binary_path" >&2
  exit 1
fi

archs="$(lipo -archs "$binary_path")"
if [[ "$archs" != "arm64" ]]; then
  echo "Expected arm64 binary, got: $archs" >&2
  exit 1
fi

if ! otool -l "$binary_path" | grep -Eq 'minos 15\.0([[:space:]]|$)'; then
  echo "Expected minimum OS 15.0 in Mach-O load commands: $binary_path" >&2
  exit 1
fi

"$binary_path" --version >/dev/null
"$binary_path" --help >/dev/null

staged_path="$dest_dir/swift-lsp"
if [[ "$dry_run" == true ]]; then
  echo "Dry run: verified $binary_path (arm64, minos 15.0); would stage to $staged_path"
  exit 0
fi

mkdir -p "$dest_dir"
tmp_path="$dest_dir/.swift-lsp.tmp.$$"
install -m 0755 "$binary_path" "$tmp_path"
mv -f "$tmp_path" "$staged_path"
shasum -a 256 "$staged_path"
echo "Staged $staged_path"
