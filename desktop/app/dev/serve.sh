#!/bin/sh
# Shows the window in a browser with pretend data, on http://localhost:8799
cd "$(dirname "$0")" && out=$(mktemp -d) && cp ../ui/* mock.js "$out" && sed -i.bak 's|<script src="app.js">|<script src="mock.js"></script>&|' "$out/index.html" && exec python3 -m http.server 8799 --bind 127.0.0.1 --directory "$out"
