#!/usr/bin/env bash
# Tests for the shared commit hooks. Run by ci.yml.
# The secret is assembled at run time, so this file never holds one.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

check() { # check <name> <expected exit code> <command...>
  local name=$1 want=$2 got=0
  shift 2
  "$@" > "$work/out" 2>&1 || got=$?
  if [ "$got" = "$want" ]; then
    echo "ok    $name"
  else
    echo "FAIL  $name: exit $got, wanted $want"
    cat "$work/out"
    fails=$((fails + 1))
  fi
}

mkdir "$work/repo"
cd "$work/repo"
git init -q
git config user.name test
git config user.email test@example.invalid

sha=$(printf 'a1b2c3d4e5%.0s' 1 2 3 4)
echo "      - uses: actions/checkout@$sha # v7" > workflow.yml
printf '{ "ref": "%s" }\n' "$sha" > registry-ref.json
git add .
check "a pinned commit is not a secret" 0 "$here/secrets.sh"

random=$(head -c 400 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-36)
echo "token = \"ghp_$random\"" > config.toml
git add config.toml
check "a staged token stops the commit" 1 "$here/secrets.sh"
if grep -q "$random" "$work/out"; then
  echo "FAIL  the token is printed"
  fails=$((fails + 1))
fi
git rm -q --cached config.toml
check "an unstaged token does not" 0 "$here/secrets.sh"

if [ "${SKIP_SEMGREP:-}" != 1 ]; then
  echo 'export const add = (a: number, b: number) => a + b;' > good.ts
  check "Semgrep passes clean code" 0 "$here/semgrep.sh" good.ts
  printf 'import subprocess\n\n\ndef run(name):\n    subprocess.call("ls " + name, shell=True)\n' > bad.py
  check "Semgrep stops a shell injection" 1 "$here/semgrep.sh" bad.py
fi
check "no Semgrep on the machine: warn and pass" 0 env PATH=/nonexistent /bin/bash "$here/semgrep.sh" good.ts

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
