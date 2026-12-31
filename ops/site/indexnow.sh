#!/usr/bin/env bash
# ops/site/indexnow.sh: tell IndexNow (Bing and the engines that share its list) which pages exist.
#
# Usage:
#   ops/site/indexnow.sh         print what would be sent
#   ops/site/indexnow.sh --go    send every address in sitemap.xml
# Run it after a deploy that adds or changes pages. The key is the 32-character .txt file in this
# folder: it is public by design and only proves that we control distavo.com.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEY="$(basename "$(find "$HERE" -maxdepth 1 -type f -name '????????????????????????????????.txt' | head -1)" .txt)"
[ -n "$KEY" ] || { echo "no key file in $HERE" >&2; exit 1; }
BODY="$(python3 -I - "$HERE/sitemap.xml" "$KEY" <<'PY'
import json, re, sys
urls = re.findall(r"<loc>(.*?)</loc>", open(sys.argv[1], encoding="utf-8").read())
print(json.dumps({"host": "distavo.com", "key": sys.argv[2], "urlList": urls}))
PY
)"
if [ "${1:-}" != "--go" ]; then echo "$BODY"; exit 0; fi
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 -H 'Content-Type: application/json; charset=utf-8' \
  --data "$BODY" https://api.indexnow.org/indexnow)"
echo "indexnow: http=$code"
case "$code" in 200|202) ;; *) exit 1 ;; esac
