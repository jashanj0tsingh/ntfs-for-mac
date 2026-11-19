#!/bin/zsh
# Cuts a release: tags the tip of main as vVERSION and pushes the tag, which starts the Release workflow.
#
#   make release-tag VERSION=0.1.0
#
# Refuses unless you're on main, it matches origin/main, the working tree is clean, the tag is new,
# and CI passed on that exact commit.
set -euo pipefail
cd "${0:A:h}/.."

VERSION=${1:-${VERSION:-}}
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "✗ usage: make release-tag VERSION=1.2.3"; exit 1; }
TAG="v$VERSION"

[[ "$(git branch --show-current)" == main ]] || { echo "✗ switch to main first"; exit 1; }
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "✗ commit or stash your changes first"; exit 1; }
git fetch --quiet --tags origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "✗ main differs from origin/main: pull or push first"; exit 1; }
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then echo "✗ $TAG already exists"; exit 1; fi

SHA=$(git rev-parse HEAD)
CI=$(gh run list --workflow CI --branch main --commit "$SHA" --json conclusion --jq '.[0].conclusion // "none"')
[[ "$CI" == success ]] || { echo "✗ CI on ${SHA:0:7} is '$CI', not success: wait for it or fix it"; exit 1; }

git tag -a "$TAG" -m "NTFS for Mac $VERSION"
git push origin "$TAG"
echo "✅ pushed $TAG: the Release workflow is building it"
echo "   gh run watch \$(gh run list --workflow Release --limit 1 --json databaseId --jq '.[0].databaseId')"
