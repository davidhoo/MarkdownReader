#!/usr/bin/env bash
# Exercise the release guards and Tap sync against disposable local repositories.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export RUNNER_TEMP="$root" GITHUB_ENV="$root/env" GITHUB_ACTIONS=true
export GITHUB_REPOSITORY=davidhoo/MarkdownReader GITHUB_EVENT_NAME=workflow_dispatch
export GITHUB_REF=refs/heads/main PUBLISH=false
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$root/gitconfig"
git config --global user.name tester
git config --global user.email test@example.invalid
git init -q -b main "$root/app"
cp -R scripts "$root/app/"
cd "$root/app"
printf '## [Unreleased]\n\n## [2.4.14] - 2026-12-26\n\nNew content\n\n## [2.4.13] - 2026-12-03\nOld content\n' > CHANGELOG.md
git add CHANGELOG.md
git commit -qm test
GITHUB_SHA=$(git rev-parse HEAD)
export GITHUB_SHA
git update-ref refs/remotes/origin/main HEAD
git tag v2.4.14
reject() {
    if "$@" >/dev/null 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi
}
bash scripts/release.sh check
grep -q '^MR_VERSION=2.4.14$' "$GITHUB_ENV"
grep -q 'New content' "$root/notes.md"
reject grep 'Old content' "$root/notes.md"
reject env PUBLISH=true bash scripts/release.sh check
reject env GITHUB_REF=refs/heads/feature bash scripts/release.sh check
reject env GITHUB_REF=refs/tags/v2.4.1 bash scripts/release.sh check
reject env GITHUB_SHA=bad bash scripts/release.sh check
reject env GITHUB_REPOSITORY=fork/app bash scripts/release.sh check
reject bash scripts/release.sh publish
export GITHUB_REF=refs/tags/v2.4.14 PUBLISH=true GITHUB_EVENT_NAME=push
bash scripts/release.sh check
reject env GITHUB_ACTIONS=false bash scripts/release.sh publish
echo 'Release ref and notes checks passed'

# Route the exact production remote to a local bare repo. No network or real key.
git init -q -b main "$root/seed"
mkdir "$root/seed/Casks"
cask=Casks/markdownreader.rb
printf '  version "2.4.13"\n  sha256 "%064d"\n' 1 > "$root/seed/$cask"
git -C "$root/seed" add .
git -C "$root/seed" commit -qm initial
git clone -q --bare "$root/seed" "$root/tap.git"
git config --global url."file://$root/tap.git".insteadOf git@github.com:davidhoo/homebrew-markdownreader.git
export GIT_ALLOW_PROTOCOL=file TAP_KEY=fixture MR_VERSION=2.4.14
MR_DMG_SHA256=$(printf '%064d' 2)
export MR_DMG_SHA256
bash scripts/release-tap.sh check
[[ $(git -C "$root/tap.git" rev-list --count HEAD) == 1 ]] || exit 1
reject env PUBLISH=false bash scripts/release-tap.sh sync
reject env MR_DMG_SHA256=wrong bash scripts/release-tap.sh sync
bash scripts/release-tap.sh sync
bash scripts/release-tap.sh sync
[[ $(git -C "$root/tap.git" rev-list --count HEAD) == 2 ]] || exit 1
git -C "$root/tap.git" show "HEAD:$cask" | grep -F "$MR_DMG_SHA256"
reject env GITHUB_REF=refs/tags/v2.4.10 MR_VERSION=2.4.10 bash scripts/release-tap.sh sync
echo 'Tap preflight, sync, idempotency and downgrade checks passed'
