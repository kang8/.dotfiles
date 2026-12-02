#!/bin/sh
# Zip ~/Projects/main to the iCloud Desktop, replacing yesterday's archive.
set -eu

dest="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Desktop/main.zip"
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

# zip updates an existing archive in place; build fresh, then swap it in.
cd "$HOME/Projects"
/usr/bin/zip -rqy "$tmpdir/main.zip" main -x '*.DS_Store'
mv -f "$tmpdir/main.zip" "$dest"
