#!/bin/sh
# Builds the guide from the parts in docs/guide/src/, in file-name order:
# 00-head.html (tokens, components, runtime), scene files, 99-tail.html (progress line, start).
#
#   index.html        page body only, for publishing as a Claude artifact (the host adds <html>/<head>)
#   inside-aere.html  a complete standalone page to send as one file and open in any browser
set -e
cd "$(dirname "$0")"
cat src/*.html > index.html
{
  printf '%s\n' '<!doctype html>' '<html lang="en">' '<head>' \
    '<meta charset="utf-8">' \
    '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">' \
    '<style>:root{padding-top:env(safe-area-inset-top,0px);padding-bottom:env(safe-area-inset-bottom,0px)}img{max-width:100%}[hidden]{display:none!important}</style>' \
    '</head>' '<body>'
  cat index.html
  printf '%s\n' '</body>' '</html>'
} > inside-aere.html
echo "built $(pwd)/index.html and inside-aere.html ($(wc -c < inside-aere.html | tr -d ' ') bytes, $(ls src/*.html | wc -l | tr -d ' ') parts)"
