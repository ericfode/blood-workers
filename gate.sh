#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"

if git grep --untracked -nE '(^|[^:"])//' -- '*.blood'; then
  echo "gate: comments are forbidden" >&2
  exit 1
fi

blood test --timeout 120
blood check
blood lint pkg/*/*.blood

trial="$(mktemp -d)"
trap 'rm -rf "$trial"' EXIT
blood build worker_trial.main -o "$trial/trial"
timeout 60 "$trial/trial"
echo "gate ok ($(blood --version))"
