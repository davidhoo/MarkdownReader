#!/usr/bin/env bash
# No personal token. The deploy key can only write to the Homebrew Tap.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/homebrew-cask-sync.sh

[[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_REPOSITORY:-} == davidhoo/MarkdownReader ]] || exit 1
homebrew_cask_validate_version "$MR_VERSION"
case "${1:-}" in
    check) ;;
    sync)
        [[ "$PUBLISH" == true && "$GITHUB_REF" == "refs/tags/v$MR_VERSION" ]] || exit 1
        homebrew_cask_validate_sha256 "$MR_DMG_SHA256"
        ;;
    *) exit 2 ;;
esac

umask 077
work=$(mktemp -d "$RUNNER_TEMP/tap.XXXXXX")
trap 'rm -rf "$work"' EXIT
printf '%s\n' "${TAP_KEY:?Missing Tap deploy key}" > "$work/key"
unset TAP_KEY
# GitHub Ed25519 host key from https://api.github.com/meta
echo 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl' > "$work/hosts"
export GIT_SSH_COMMAND="ssh -F /dev/null -i '$work/key' -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile='$work/hosts'"
git clone -q --depth=1 -b "$HOMEBREW_CASK_BRANCH" "git@github.com:$HOMEBREW_CASK_REPO.git" "$work/repo"
cd "$work/repo"
path=$HOMEBREW_CASK_PATH
before=$(cat "$path")
current=$(homebrew_cask_extract_version "$before")
homebrew_cask_validate_version "$current"
homebrew_cask_validate_sha256 "$(homebrew_cask_extract_sha256 "$before")"
if [[ $1 == check ]]; then
    git push --dry-run origin HEAD:main
    echo "Tap access checked (v$current)"
    exit 0
fi

python3 - "$current" "$MR_VERSION" <<'PY'
import sys
def version(v):
    return tuple(map(int, v.split('.')))
if version(sys.argv[1]) > version(sys.argv[2]):
    raise SystemExit('Refusing to downgrade the Cask')
PY
homebrew_cask_render_metadata "$before" "$MR_VERSION" "$MR_DMG_SHA256" > "$path"
if ! git diff --quiet -- "$path"; then
    git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
        commit -m "chore(cask): update markdownreader to v$MR_VERSION" -- "$path"
    git push origin HEAD:main
fi
git fetch -q origin main
after=$(git show "FETCH_HEAD:$path")
[[ $(homebrew_cask_extract_version "$after") == "$MR_VERSION" ]] || exit 1
[[ $(homebrew_cask_extract_sha256 "$after") == "$MR_DMG_SHA256" ]] || exit 1
echo "Homebrew verified: $MR_VERSION ($MR_DMG_SHA256)"
