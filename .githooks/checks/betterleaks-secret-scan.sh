#!/bin/sh
set -eu

git_dir=$(git rev-parse --path-format=absolute --git-common-dir)
active="$git_dir/betterleaks/active"

if [ ! -r "$active" ]; then
  printf '%s\n' '[Betterleaks] Run the Betterleaks setup script for this clone.' >&2
  exit 1
fi

IFS= read -r executable < "$active"
printf '%s\n' '[Betterleaks] Scanning staged changes for secrets...' >&2
exec "$git_dir/betterleaks/$executable" git --pre-commit --redact --staged --verbose
