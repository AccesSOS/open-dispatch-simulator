#!/usr/bin/env bash
set -euo pipefail

fail() {
  printf 'Git hook setup: %s\n' "$*" >&2
  exit 1
}

[[ "$(git rev-parse --is-inside-work-tree)" == true ]] ||
  fail 'Run this from the working tree of a Git clone.'

repo_root=$(git rev-parse --show-toplevel)
hook="$repo_root/.githooks/pre-commit"
[[ -f "$hook" && -x "$hook" ]] ||
  fail "Expected an executable shared hook at $hook."

configure_hooks_path=false
if hooks_path=$(git config --get core.hooksPath); then
  [[ "$hooks_path" == .githooks ]] ||
    fail "Git already uses a different hooks folder: $hooks_path"
elif [[ $? -eq 1 ]]; then
  default_hooks=$(git rev-parse --path-format=absolute --git-path hooks) ||
    fail 'Could not locate the default Git hooks directory.'

  for hook_name in \
    applypatch-msg pre-applypatch post-applypatch \
    pre-commit pre-merge-commit prepare-commit-msg commit-msg post-commit \
    pre-rebase post-checkout post-merge pre-push \
    pre-receive update proc-receive post-receive post-update \
    reference-transaction push-to-checkout pre-auto-gc post-rewrite \
    sendemail-validate p4-changelist p4-prepare-changelist \
    p4-post-changelist p4-pre-submit post-index-change
  do
    existing_hook="$default_hooks/$hook_name"
    if [[ -f "$existing_hook" && -x "$existing_hook" ]]; then
      fail "Existing Git hook at $existing_hook. Integrate it with the shared hooks before enabling .githooks."
    fi
  done
  configure_hooks_path=true
else
  fail 'Could not read the Git hooks setting.'
fi

bash "$repo_root/.githooks/setup-betterleaks.sh"

if [[ "$configure_hooks_path" == true ]]; then
  git config --local core.hooksPath .githooks
fi

printf 'The shared pre-commit hook is enabled.\n'
