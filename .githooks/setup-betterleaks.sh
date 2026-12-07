#!/usr/bin/env bash
set -euo pipefail

fail() {
  printf 'Betterleaks setup: %s\n' "$*" >&2
  exit 1
}

version=1.10.1
git_dir=$(git rev-parse --path-format=absolute --git-common-dir) ||
  fail 'Run this from a Git clone.'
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

case "$(uname -s)" in
  Darwin) platform=darwin ;;
  Linux) platform=linux ;;
  MINGW*|MSYS*) platform=windows ;;
  *) fail 'This operating system is unsupported.' ;;
esac

case "$(uname -m)" in
  arm64|aarch64) arch=arm64 ;;
  x86_64|amd64|AMD64) arch=x64 ;;
  *) fail 'This CPU architecture is unsupported.' ;;
esac

# SHA-256 digests for the v1.10.1 release archives.
case "$platform/$arch" in
  darwin/arm64) sha256=ca91eb3b006f15478411f235b5e2712fb15cea74f6701ebadc2364efe0af1403 ;;
  darwin/x64) sha256=1ae2e3885d161918d8ad2e911e205e73f0d9ffba52c85b38126586c52d355ef4 ;;
  linux/arm64) sha256=62a63199f9f61a6b5e5a6f58f048493db20fbc8c770014f4d903a4d97886e1bf ;;
  linux/x64) sha256=c174b42d7aa60caf58c0c3e555c0e4bed01fe6b0d99a412bce777b5af4ce913e ;;
  windows/arm64) sha256=f93d26dfc7b939f967c74e3f908b44faec1b1cb6ffb29c75c0a1d7e713ab8f70 ;;
  windows/x64) sha256=53d4b37635a999992fb8e1d79f8215279315cbb3b4139314289b69407e79143d ;;
esac

executable=betterleaks
extension=tar.gz
if [[ "$platform" == windows ]]; then
  executable=betterleaks.exe
  extension=zip
fi

cache="$git_dir/betterleaks"
release_dir="$version/$platform-$arch"
binary="$cache/$release_dir/$executable"
active="$cache/active"

if [[ -L "$binary" || ( -e "$binary" && ! -f "$binary" ) ]]; then
  fail "Expected a regular file at the release binary path $binary."
fi
if [[ -L "$active" || ( -e "$active" && ! -f "$active" ) ]]; then
  fail "Expected a regular file at the active release path $active."
fi

work_dir=$(mktemp -d "$git_dir/betterleaks-setup.XXXXXXXX")
trap 'rm -rf -- "$work_dir"' EXIT

mkdir -p "$cache/$release_dir"
if [[ ! -s "$binary" || ! -x "$binary" ]]; then
  asset="betterleaks_${version}_${platform}_${arch}.$extension"
  archive="$work_dir/$asset"
  staged_binary="$work_dir/$executable"

  curl --fail --silent --show-error --location --output "$archive" \
    "https://github.com/betterleaks/betterleaks/releases/download/v$version/$asset"

  if [[ "$platform" == darwin ]]; then
    actual_sha256=$(shasum -a 256 -b < "$archive")
  else
    actual_sha256=$(sha256sum -b < "$archive")
  fi
  [[ "${actual_sha256%% *}" == "$sha256" ]] ||
    fail "Checksum verification failed for $asset."

  if [[ "$platform" == windows ]]; then
    windows_dir=$(cygpath -u "${SYSTEMROOT:-${SystemRoot:-C:\\Windows}}")
    windows_tar="$windows_dir/System32/tar.exe"
    [[ -x "$windows_tar" ]] || fail 'Windows tar.exe is needed to unpack the release.'
    "$windows_tar" -xOf "$archive" "$executable" > "$staged_binary"
  else
    tar -xOzf "$archive" "$executable" > "$staged_binary"
  fi

  [[ -s "$staged_binary" ]] || fail "The executable extracted from $asset is empty."
  chmod +x "$staged_binary"
  mv -f "$staged_binary" "$binary"
fi

[[ -f "$binary" && -s "$binary" && -x "$binary" ]] ||
  fail "Could not install the release binary at $binary."

printf '%s/%s\n' "$release_dir" "$executable" > "$work_dir/active"
mv -f "$work_dir/active" "$active"

if [[ "$configure_hooks_path" == true ]]; then
  git config --local core.hooksPath .githooks
fi

printf 'Betterleaks v%s is installed and the shared pre-commit hook is enabled.\n' "$version"
