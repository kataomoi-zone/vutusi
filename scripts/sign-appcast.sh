#!/usr/bin/env bash
# Print a Sparkle appcast for one release's disk image, signed with the EdDSA key.
#
# The feed holds only that release: the app reads it from the latest release's assets
# (SUFeedURL), and Sparkle needs only the newest version to offer an update.
#
# Usage: scripts/sign-appcast.sh <dmg> <app> <download-url> <ed-key-file>

set -euo pipefail

[[ $# -eq 4 ]] || { echo "usage: $0 <dmg> <app> <download-url> <ed-key-file>" >&2; exit 2; }
dmg=$1 app=$2 url=$3 key=$4

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist"; }

# Prints the enclosure's attributes: sparkle:edSignature="…" length="…"
signature="$("$REPO_ROOT/.sparkle/bin/sign_update" --ed-key-file "$key" "$dmg")"

cat << XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Vutusi</title>
    <item>
      <title>$(plist CFBundleShortVersionString)</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$(plist CFBundleVersion)</sparkle:version>
      <sparkle:shortVersionString>$(plist CFBundleShortVersionString)</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(plist LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
      <enclosure url="$url" type="application/octet-stream" $signature />
    </item>
  </channel>
</rss>
XML
