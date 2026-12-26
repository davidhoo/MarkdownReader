#!/usr/bin/env bash
# GitHub Actions only. Commands share the checked-out commit and runner temp directory.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=davidhoo/MarkdownReader
fail() { echo "$*" >&2; exit 1; }

[[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_REPOSITORY:-} == "$repo" ]] || fail "Run the Release macOS workflow"
[[ $(git rev-parse HEAD) == "$GITHUB_SHA" ]] || fail "Unexpected checkout"
git merge-base --is-ancestor HEAD refs/remotes/origin/main || fail "Release commit is not on main"
# main trials use the most recent numbered entry; only a matching tag may publish.
version=$(sed -nE 's/^## \[v?([0-9]+\.[0-9]+\.[0-9]+)\] - [0-9]{4}-[0-9]{2}-[0-9]{2}$/\1/p' CHANGELOG.md | sed -n '1p')
[[ "$version" =~ ^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$ ]] || fail "Missing numbered CHANGELOG entry"
tag="v$version"
if [[ "$GITHUB_REF" == "refs/tags/$tag" ]]; then
    [[ $(git rev-parse "$GITHUB_REF^{commit}") == "$GITHUB_SHA" ]] || fail "Tag moved"
elif [[ "$GITHUB_REF" != refs/heads/main || "$PUBLISH" != false || "$GITHUB_EVENT_NAME" != workflow_dispatch ]]; then
    fail "Expected tag $tag matching the latest CHANGELOG entry"
fi
notes="$RUNNER_TEMP/notes.md"
app=MarkdownReader.app
assets=(MarkdownReader.dmg MarkdownReader.zip)

check() {
    local changes="$RUNNER_TEMP/changes.md"
    awk -v version="$version" '
      /^## \[/ && printing {exit}
      $2 == "[" version "]" || $2 == "[v" version "]" {if ($1 == "##") printing=1}
      printing {print}
    ' CHANGELOG.md > "$changes"
    tail -n +2 "$changes" | grep '[^[:space:]]' >/dev/null || fail "Empty changelog for $tag"
    if [[ -s "docs/releases/release-notes-$tag.md" ]]; then
        changes="docs/releases/release-notes-$tag.md"
    fi
    {
        echo '## 安装说明'
        echo
        echo '下载 MarkdownReader.dmg，将应用拖入「应用程序」。首次打开如遇 macOS 拦截，可在「系统设置 → 隐私与安全性」中确认打开。'
        echo
        cat "$changes"
    } > "$notes"
    echo "MR_VERSION=$version" >> "$GITHUB_ENV"
    echo "Release check: $tag ($GITHUB_REF), publish=$PUBLISH"
}

verify_bundle() {
    local bundle="$1" id="$2" plist="$1/Contents/Info.plist" exe
    codesign --verify --deep --strict "$bundle"
    codesign -dvv "$bundle" 2>&1 | grep -Fx "Authority=$SIGN_IDENTITY" >/dev/null || fail "Unexpected signing identity"
    [[ $(plutil -extract CFBundleIdentifier raw "$plist") == "$id" ]] || fail "Wrong bundle ID"
    for key in CFBundleShortVersionString CFBundleVersion; do
        [[ $(plutil -extract "$key" raw "$plist") == "$version" ]] || fail "Wrong $key"
    done
    exe=$(plutil -extract CFBundleExecutable raw "$plist")
    [[ $(lipo -archs "$bundle/Contents/MacOS/$exe") == arm64 ]] || fail "Expected arm64"
}

verify_app() {
    verify_bundle "$1" com.markdownreader.app
    verify_bundle "$1/Contents/PlugIns/MarkdownReaderQL.appex" com.markdownreader.app.QuickLook
}

verify_archives() (
    local unpack mount
    unpack=$(mktemp -d "$RUNNER_TEMP/unpack.XXXXXX")
    ditto -x -k "$1/MarkdownReader.zip" "$unpack"
    verify_app "$unpack/$app"
    mount=$(mktemp -d "$RUNNER_TEMP/mount.XXXXXX")
    hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$1/MarkdownReader.dmg"
    trap 'hdiutil detach "$mount"' EXIT
    verify_app "$mount/$app"
)

build() {
    [[ "$SIGN_IDENTITY" == 'Apple Development: '* ]] || fail "Expected Apple Development identity"
    ./package.sh --identity "$SIGN_IDENTITY" --version "$version"
    python3 scripts/test-packaged-app.py "$app" scripts/.verify-render-resources-bin
    ditto -c -k --keepParent "$app" MarkdownReader.zip
    verify_archives "$PWD"
    shasum -a 256 "${assets[@]}"
}

check_remote_tag() {
    [[ $(gh api "repos/$repo/commits/refs/tags/$tag" --jq .sha) == "$GITHUB_SHA" ]] || fail "Remote tag changed"
}

publish() {
    [[ $GITHUB_REF == "refs/tags/$tag" && "$PUBLISH" == true ]] || fail "Publishing requires a version tag"
    check_remote_tag
    local latest draft dir asset digest
    latest=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
    if [[ "$latest" != "$tag" ]]; then
        python3 - "$tag" "$latest" <<'PY'
import re, sys
def version(tag):
    if not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag):
        raise SystemExit('Invalid release tag')
    return tuple(map(int, tag[1:].split('.')))
if version(sys.argv[1]) <= version(sys.argv[2]):
    raise SystemExit("Refusing a release downgrade")
PY
        if draft=$(gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft); then
            [[ "$draft" == true ]] || fail "Refusing to overwrite public release"
            gh release edit "$tag" --repo "$repo" --notes-file "$notes"
        else
            gh release create "$tag" --repo "$repo" --verify-tag --draft --title "$tag" --notes-file "$notes"
        fi
        gh release upload "$tag" --repo "$repo" "${assets[@]}" --clobber
        dir=$(mktemp -d "$RUNNER_TEMP/draft.XXXXXX")
        gh release download "$tag" --repo "$repo" --dir "$dir" --pattern MarkdownReader.dmg --pattern MarkdownReader.zip
        for asset in "${assets[@]}"; do cmp "$asset" "$dir/$asset"; done
        check_remote_tag
        gh release edit "$tag" --repo "$repo" --draft=false --latest
    fi

    # A retry after a Tap failure must reuse the published bytes, never a rebuilt DMG.
    [[ $(gh api "repos/$repo/releases/latest" --jq .tag_name) == "$tag" ]] || fail "Unexpected latest release"
    dir=$(mktemp -d "$RUNNER_TEMP/public.XXXXXX")
    gh release download "$tag" --repo "$repo" --dir "$dir" --pattern MarkdownReader.dmg --pattern MarkdownReader.zip
    for asset in "${assets[@]}"; do
        digest=$(shasum -a 256 "$dir/$asset" | awk '{print $1}')
        [[ $(gh api "repos/$repo/releases/latest" --jq ".assets[] | select(.name == \"$asset\") | .digest") == "sha256:$digest" ]] || fail "Unexpected public digest"
        if [[ "$latest" != "$tag" ]]; then cmp "$asset" "$dir/$asset"; fi
    done
    verify_archives "$dir"
    shasum -a 256 "$dir/MarkdownReader.dmg" | awk '{print "MR_DMG_SHA256=" $1}' >> "$GITHUB_ENV"
}

case "${1:-}" in
    check) check ;;
    build) build ;;
    publish) publish ;;
    *) fail 'Expected check, build or publish' ;;
esac
