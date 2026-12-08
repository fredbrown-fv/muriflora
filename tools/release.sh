#!/bin/zsh
# Publishes a Muriflora release on GitHub.
#
#   tools/release.sh early 0.7.0-beta.1 [notes.md]   early release, from the `next` branch
#   tools/release.sh regular 0.7.0 [notes.md]        regular release: `next` is merged into `main` first
#
# Two kinds of release:
#   early    a GitHub pre-release. Only people who switched on "Get early releases" are offered it.
#            Work happens on `next`; release from it as often as you like.
#   regular  a normal ("latest") release, offered to everyone. `next` goes into `main`, so new installs
#            (install.sh clones main) get it too.
# People on early releases are offered the regular release too, once it's newer (0.7.0 is newer than 0.7.0-beta.3).
#
# Before anything is tagged or pushed, the regression tests run (tools/regress.sh: about 2 minutes, quiet, nothing
# of yours touched). If any fails, nothing is released. MURIFLORA_SKIP_TESTS=1 skips them; don't, unless a test
# itself is broken and you've checked the app by hand.
#
# Notes come from the file, if given; otherwise GitHub writes them from the commits since the last release.
# Needs a clean working tree, git push access and the gh command (signed in).
set -euo pipefail
cd "$(dirname "$0")/.."

kind=${1:-}; version=${2:-}; notes=${3:-}
fail() { print -P "%F{red}✗%f $1" >&2; exit 1 }
step() { print -P "%F{green}==>%f %B$1%b" }
[[ $kind == early || $kind == regular ]] && [[ -n $version ]] || fail "usage: tools/release.sh early|regular VERSION [notes.md]"
if [[ $kind == early ]]; then
  [[ $version == *-* ]] || fail "An early release needs a pre-release version, like ${version}-beta.1"
else
  [[ $version != *-* ]] || fail "A regular release needs a plain version, like ${version%%-*}"
fi
[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$' ]] || fail "Version should look like 0.7.0 or 0.7.0-beta.1"
[[ -z $(git status --porcelain) ]] || fail "Commit or stash your changes first."
git rev-parse -q --verify "refs/tags/v$version" >/dev/null && fail "v$version already exists."
[[ -z $notes || -f $notes ]] || fail "No notes file at $notes"
command -v gh >/dev/null || fail "Needs the gh command: brew install gh"
if [[ -n $notes ]]; then notesArgs=(--notes-file "$notes"); else notesArgs=(--generate-notes); fi

if [[ ${MURIFLORA_SKIP_TESTS:-} == 1 ]]; then
  print -P "%F{yellow}⚠ Skipping the regression tests (MURIFLORA_SKIP_TESTS=1).%f"
else
  step "Regression tests, on next"
  git checkout --quiet next
  tools/regress.sh || fail "Regression tests failed, so nothing was released. Fix them, commit, and run this again."
fi

git fetch --quiet origin
git rev-parse -q --verify refs/heads/next >/dev/null || { step "Making the next branch from main"; git branch next main; }

bump() {
  sed -i '' -E "s/^VERSION=\\$\\{MURIFLORA_VERSION:-[^}]*\\}/VERSION=\${MURIFLORA_VERSION:-$version}/" tools/make-app.sh
  grep -q "MURIFLORA_VERSION:-$version}" tools/make-app.sh || fail "Couldn't set the version in tools/make-app.sh"
  git commit --quiet -am "Muriflora $version"
}

if [[ $kind == early ]]; then
  step "Early release $version from next"
  git checkout --quiet next
  git merge --ff-only --quiet origin/next 2>/dev/null || true
  bump
  git tag -a "v$version" -m "Muriflora $version (early release)"
  git push --quiet origin next "v$version"
  gh release create "v$version" --prerelease --title "Muriflora $version (early release)" "${notesArgs[@]}"
else
  step "Regular release $version: next into main"
  git checkout --quiet main
  git merge --ff-only --quiet origin/main 2>/dev/null || true
  git merge --quiet --no-edit next
  bump
  git tag -a "v$version" -m "Muriflora $version"
  git push --quiet origin main "v$version"
  gh release create "v$version" --latest --title "Muriflora $version" "${notesArgs[@]}"
  # next carries on from the release
  git checkout --quiet next && git merge --ff-only --quiet main && git push --quiet origin next
  git checkout --quiet main
fi
if [[ $kind == early ]]; then who="people with early releases switched on"; else who="everyone"; fi
step "Published v$version, offered to $who."
