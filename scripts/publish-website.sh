#!/usr/bin/env bash
# Publishes website/ to https://aere.sanskar.dev (GitHub Pages: sskarz/aere-site, main branch, root folder).
# Usage: scripts/publish-website.sh ["commit message"]
#
# That repo also holds the Aere Browser pages, so this refuses to publish when it would delete any page or file
# that is live but missing from website/. In that case, edit sskarz/aere-site directly.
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
gh repo clone "$SITE_REPO" "$WORK" -- --quiet
rsync -a --delete --exclude '.git' --exclude 'README.md' --exclude 'DESIGN.md' "$ROOT_DIR/website/" "$WORK/"
echo "$DOMAIN" > "$WORK/CNAME"
touch "$WORK/.nojekyll"   # plain static files, no Jekyll processing

cd "$WORK"
git add -A
if git diff --cached --quiet; then
  echo "Nothing changed; $DOMAIN is up to date."
  exit 0
fi
# --no-renames: a live file that only moved still counts as deleted.
DELETED="$(git diff --cached --no-renames --name-only --diff-filter=D)"
if [ -n "$DELETED" ]; then
  echo "ERROR: nothing published. This would delete these live files from $DOMAIN:" >&2
  echo "$DELETED" | sed 's/^/  /' >&2
  echo "website/ is out of date. Edit $SITE_REPO directly instead." >&2
  echo "Don't copy these files into website/ to get past this: its other pages may be old too and would replace the live ones." >&2
  exit 1
fi
git commit --quiet -m "$MESSAGE"
git push --quiet origin HEAD:main
echo "Pushed. GitHub Pages will update https://$DOMAIN in a minute or two."
