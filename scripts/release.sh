#!/bin/bash
# Bump VERSION, commit, then run this script to build and publish a GitHub Release.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="$(tr -d '[:space:]' < VERSION)"
TAG="v$VERSION"

if [ -n "$(git status --porcelain)" ]; then
  echo "工作区还有未提交修改，请先提交再发版。"
  exit 1
fi

if ! git rev-parse "$TAG" >/dev/null 2>&1; then
  git tag "$TAG"
fi
git push origin main
git push origin "$TAG"

./scripts/build_app.sh
rm -f dist/MouseBridge.zip
ditto -c -k --keepParent dist/MouseBridge.app dist/MouseBridge.zip
shasum -a 256 dist/MouseBridge.zip

if gh release view "$TAG" >/dev/null 2>&1; then
  gh release upload "$TAG" dist/MouseBridge.zip --clobber
else
  gh release create "$TAG" dist/MouseBridge.zip --title "键鼠桥 $TAG" \
    --notes "键鼠桥 $TAG。更新说明请在这里补充。"
fi
echo "Published: $(gh release view "$TAG" --json url --jq .url)"
