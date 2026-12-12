#!/usr/bin/env bash
# Publishes website/ to https://aere.sanskar.dev (GitHub Pages: sskarz/aere-site, main branch, root folder).
# Usage: scripts/publish-website.sh ["commit message"]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SITE_REPO="sskarz/aere-site"
DOMAIN="aere.sanskar.dev"
MESSAGE="${1:-Publish website}"

if grep -rnE 'class="placeholder">\[' "$ROOT_DIR/website" --include='*.html'; then
  echo "ERROR: fill in the placeholders above before publishing (see website/README.md)." >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
gh repo clone "$SITE_REPO" "$WORK" -- --quiet 2>/dev/null || git -C "$WORK" init --quiet -b main
rsync -a --delete --exclude '.git' --exclude 'README.md' --exclude 'DESIGN.md' "$ROOT_DIR/website/" "$WORK/"
echo "$DOMAIN" > "$WORK/CNAME"
touch "$WORK/.nojekyll"   # plain static files, no Jekyll processing

cd "$WORK"
git add -A
if git diff --cached --quiet; then
  echo "Nothing changed; $DOMAIN is up to date."
  exit 0
fi
git commit --quiet -m "$MESSAGE"
git remote get-url origin >/dev/null 2>&1 || git remote add origin "https://github.com/$SITE_REPO.git"
git push --quiet origin HEAD:main
echo "Pushed. GitHub Pages will update https://$DOMAIN in a minute or two."
