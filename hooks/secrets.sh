#!/usr/bin/env bash
# Scan the staged changes for secrets with gitleaks. Exit 1 when one is found.
#
# Uses a gitleaks on PATH, or downloads the pinned release once into the user's
# cache after checking its SHA-256. If neither works, it warns and passes:
# GitHub push protection and CI still stand behind it.
set -euo pipefail

VERSION=8.30.1
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
config="$here/gitleaks.toml"
[ -f .gitleaks.toml ] && config=.gitleaks.toml

skip() {
  echo "secrets: $1; skipped here, GitHub push protection and CI still scan." >&2
  exit 0
}

sha256() {
  if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

find_gitleaks() {
  if command -v gitleaks > /dev/null; then
    command -v gitleaks
    return
  fi
  local platform sum dir tmp
  case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) platform=darwin_arm64 sum=b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5 ;;
    Darwin-x86_64) platform=darwin_x64 sum=dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709 ;;
    Linux-aarch64) platform=linux_arm64 sum=e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080 ;;
    Linux-x86_64) platform=linux_x64 sum=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb ;;
    *) return 1 ;;
  esac
  dir="${XDG_CACHE_HOME:-$HOME/.cache}/mzizi-hooks/gitleaks-$VERSION"
  if [ ! -x "$dir/gitleaks" ]; then
    tmp=$(mktemp -d)
    curl -fsSL --max-time 120 -o "$tmp/gitleaks.tar.gz" \
      "https://github.com/gitleaks/gitleaks/releases/download/v$VERSION/gitleaks_${VERSION}_$platform.tar.gz" || return 1
    [ "$(sha256 "$tmp/gitleaks.tar.gz")" = "$sum" ] || return 1
    tar -xzf "$tmp/gitleaks.tar.gz" -C "$tmp" gitleaks
    mkdir -p "$dir"
    mv "$tmp/gitleaks" "$dir/gitleaks"
  fi
  echo "$dir/gitleaks"
}

bin=$(find_gitleaks) || skip "gitleaks could not be found or downloaded"
rc=0
"$bin" git . --staged --redact --no-banner --verbose --log-level error --config "$config" --exit-code 10 || rc=$?
case "$rc" in
  0) ;;
  10)
    echo "secrets: remove the value above, and replace it at its source if it was ever pushed." >&2
    exit 1
    ;;
  *) skip "gitleaks stopped with code $rc" ;;
esac
