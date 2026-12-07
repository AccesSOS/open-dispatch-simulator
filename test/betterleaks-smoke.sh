#!/usr/bin/env bash
set -euo pipefail

fail() {
  printf '  FAIL  %s\n' "$1" >&2
  exit 1
}

step() {
  local border
  printf -v border '%68s' ''
  border=${border// /=}
  printf '\n%s\n= %27s%-37s =\n= %-64s =\n%s\n' \
    "$border" '' "TEST $1 / 4" "$2" "$border"
}

action() {
  printf '\n  %s. %s\n' "$1" "$2"
}

if (( $# > 1 )); then
  printf 'Usage: bash %s [path-to-source-checkout]\n' "$0" >&2
  exit 2
fi

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
unset GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
unset BETTERLEAKS_CONFIG BETTERLEAKS_CONFIG_TOML GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source_repo=$(git -C "${1:-$script_dir}" rev-parse --show-toplevel) ||
  fail 'Run from a checkout of the feature branch or pass its path.'

temp_root=$(cd -- "${TMPDIR:-/tmp}" && pwd -P)
temp_dir=$(mktemp -d "$temp_root/betterleaks-setup-test.XXXXXXXX")
trap 'cd /; rm -rf -- "$temp_dir" && printf "\n[cleanup] Removed the disposable clone and its Betterleaks installation.\n"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf 'Cloning the committed branch into a disposable checkout.\n'
git clone --quiet --no-local --depth=1 --single-branch --no-tags --template= \
  -- "$source_repo" "$temp_dir/checkout"
cd -- "$temp_dir/checkout"
git config --local user.name 'Betterleaks Setup Test'
git config --local user.email 'betterleaks-test@example.invalid'
git config --local commit.gpgSign false
baseline=$(git rev-parse HEAD)
printf 'Branch tip: %s\n' "$(git rev-parse --short HEAD)"

scan_check=.githooks/checks/betterleaks-secret-scan.sh
[[ -f .githooks/setup-hooks.sh && -f .githooks/setup-betterleaks.sh && -f "$scan_check" ]] ||
  fail 'The committed branch must include the Git hook setup, Betterleaks installer, and scan scripts.'

fixture_dir=$(mktemp -d betterleaks-test.XXXXXXXX)
fixture="$fixture_dir/keysConfig.txt"

stage_synthetic_token() {
  # Synthetic token from the Betterleaks Go SDK example.
  printf 'GITHUB_TOKEN=%s%s\n' 'ghp_' 'aB3dE5fG7hI9jK1mN3pQ5rS7tU9vW1xY3zA5' > "$fixture"
  git add -- "$fixture"
  printf '  STAGED  %s (synthetic GITHUB_TOKEN)\n' "$fixture"
}

step 1 'Commit a synthetic token before setup'
action 1 'Check whether Betterleaks is available in the fresh clone'
if scan_output=$(sh "$scan_check" 2>&1); then
  fail 'The shared scan ran successfully before setup.'
fi
printf '%s\n' "$scan_output"
[[ "$scan_output" == *'Run the Betterleaks setup script for this clone.'* ]] ||
  fail 'Expected the shared scan to report that setup was required.'
printf '  EXPECTED  This clone has no Betterleaks installation.\n'

action 2 'Stage and commit the synthetic token'
git switch --quiet --detach "$baseline"
stage_synthetic_token
git commit --quiet -m 'Demonstrate commit behavior before hook setup' ||
  fail 'Expected the fresh clone to accept the synthetic-token commit before setup.'
printf '  ACCEPTED  Commit %s contains the synthetic token in %s.\n' \
  "$(git rev-parse --short HEAD)" "$fixture"

step 2 'Remove the fixture and install Betterleaks'
action 3 'Clear the test token by returning to the starting commit'
git switch --quiet --detach "$baseline"
[[ ! -e "$fixture" ]] || fail 'The synthetic-token fixture is still in the checkout.'
git diff --cached --quiet || fail 'The index still contains changes before setup.'
printf '  CLEARED  The checkout is back at %s and the fixture is gone.\n' \
  "$(git rev-parse --short HEAD)"

action 4 'Run the documented setup command'
printf '  RUN  bash .githooks/setup-hooks.sh\n'
bash .githooks/setup-hooks.sh
[[ $(git config --local --get core.hooksPath) == .githooks ]] ||
  fail 'Setup did not enable the shared hooks directory.'

step 3 'Verify the hook accepts clean changes and blocks secrets'
action 5 'Stage a clean file and confirm Git runs the hook'
mkdir -p -- "$fixture_dir"
printf 'mode=clean\n' > "$fixture"
git add -- "$fixture"
if ! clean_output=$(git commit --quiet -m 'Commit the clean staged change' 2>&1); then
  printf '%s\n' "$clean_output"
  fail 'The installed hook rejected a clean staged change.'
fi
printf '%s\n' "$clean_output"
[[ "$clean_output" == *'[Betterleaks] Scanning staged changes for secrets...'* ]] ||
  fail 'Expected the installed hook to scan the clean staged change.'
printf '  PASS  The installed hook ran and Git accepted the clean commit.\n'

action 6 'Stage the same synthetic token and attempt to commit it'
stage_synthetic_token
head_before=$(git rev-parse HEAD)
if commit_output=$(git commit --quiet -m 'Attempt the synthetic-token commit again' 2>&1); then
  fail 'The enabled hook accepted the synthetic-token commit.'
fi
printf '%s\n' "$commit_output"
[[ "$commit_output" == *github-pat* ]] ||
  fail 'Git rejected the commit without a GitHub token finding.'
[[ $(git rev-parse HEAD) == "$head_before" ]] ||
  fail 'HEAD advanced despite the rejected commit.'
printf '  FLAGGED    Betterleaks reported the synthetic GitHub token.\n'
printf '  PREVENTED  Git blocked the commit and HEAD stayed unchanged.\n'

step 4 'Remove the staged secret and retry the commit'
action 7 'Replace the token with clean content and stage it'
printf 'mode=recovered\n' > "$fixture"
git add -- "$fixture"
printf '  STAGED  %s (clean replacement)\n' "$fixture"

action 8 'Commit the clean replacement'
git commit --quiet -m 'Commit the clean replacement' ||
  fail 'The installed hook rejected the clean replacement.'
printf '  PASS  Git accepted the clean replacement.\n'

printf '\nAll four tests passed.\n'
