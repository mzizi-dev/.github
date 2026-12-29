#!/usr/bin/env bash
# Scan the staged files with Semgrep, using the version and the rules that the
# required "scan" check runs on every pull request (nyuchi/.github,
# reusable-semgrep.yml). Exit 1 on a finding.
#
# Uses semgrep on PATH, then uvx, then Docker. With none of them, or with no
# connection to fetch the rules, it warns and passes: CI still scans.
set -euo pipefail

VERSION=1.179.0
IMAGE=semgrep/semgrep:$VERSION@sha256:93963d9295a366f59e4850127b1550400ee7b388f04fe144e4a1f6325d96e01b
RULES=(p/typescript p/javascript p/react p/python p/rust p/secrets p/owasp-top-ten)

[ "$#" -gt 0 ] || exit 0

args=(scan --metrics=off --disable-version-check --quiet --error)
for rule in "${RULES[@]}"; do args+=(--config "$rule"); done
for own in .semgrep.yml .semgrep.yaml .semgrep; do
  if [ -e "$own" ]; then args+=(--config "$own"); fi
done

if command -v semgrep > /dev/null; then
  run=(semgrep)
elif command -v uvx > /dev/null; then
  run=(uvx --quiet "semgrep@$VERSION")
elif command -v docker > /dev/null && docker info > /dev/null 2>&1; then
  run=(docker run --rm -v "$PWD:/src" -w /src "$IMAGE" semgrep)
else
  echo "semgrep: not installed (install uv to run it at commit time); skipped here, CI still scans." >&2
  exit 0
fi

rc=0
"${run[@]}" "${args[@]}" -- "$@" || rc=$?
case "$rc" in
  0) ;;
  1) exit 1 ;;
  *) echo "semgrep: stopped with code $rc (offline?); skipped here, CI still scans." >&2 ;;
esac
