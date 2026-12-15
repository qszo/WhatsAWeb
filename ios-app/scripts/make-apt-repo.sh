#!/bin/bash
# Builds a static APT repository (for Sileo, Zebra, Cydia, Installer) from the .deb files.
#
#   make-apt-repo.sh <debs-dir> <site-dir> <base-url>
#
# Produces two separate flat repositories, because rootful and rootless devices need different packages:
#   <site-dir>/rootful/    add as   <base-url>/rootful/
#   <site-dir>/rootless/   add as   <base-url>/rootless/
# plus an index.html with one-tap "add to package manager" links. Serve <site-dir> with GitHub Pages.
#
# Needs: bash, dpkg-scanpackages (package dpkg-dev), gzip, bzip2, sha256sum.
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <debs-dir> <site-dir> <base-url>" >&2
  exit 2
fi
DEBS="$1"; SITE="$2"; BASE="${3%/}"

command -v dpkg-scanpackages >/dev/null || { echo "error: dpkg-scanpackages not found (apt-get install dpkg-dev)" >&2; exit 1; }

rm -rf "$SITE"
mkdir -p "$SITE"
: > "$SITE/.nojekyll"   # tell GitHub Pages to serve the files as they are

make_repo() {  # <layout> <arch> <label>
  local layout="$1" arch="$2" label="$3"
  local dir="$SITE/$layout"
  mkdir -p "$dir"

  local found=0
  for f in "$DEBS"/*_"$arch".deb; do
    [ -e "$f" ] || continue
    cp "$f" "$dir/"
    found=1
  done
  [ "$found" = 1 ] || { echo "error: no *_$arch.deb found in $DEBS" >&2; exit 1; }

  (
    cd "$dir"
    dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null
    [ -s Packages ] || { echo "error: dpkg-scanpackages produced an empty Packages file for $layout" >&2; exit 1; }
    gzip  -9 -c Packages > Packages.gz
    bzip2 -9 -c Packages > Packages.bz2

    {
      echo "Origin: Linked Chat"
      echo "Label: Linked Chat ($label)"
      echo "Suite: stable"
      echo "Version: 1.0"
      echo "Codename: ios"
      echo "Architectures: $arch"
      echo "Components: main"
      echo "Description: Linked Chat packages for $label jailbreaks"
      echo "SHA256:"
      for p in Packages Packages.gz Packages.bz2; do
        printf ' %s %s %s\n' "$(sha256sum "$p" | cut -d' ' -f1)" "$(wc -c < "$p" | tr -d ' ')" "$p"
      done
    } > Release
  )
  echo "Built $layout repo ($arch): $(ls "$dir" | tr '\n' ' ')"
}

make_repo rootful  iphoneos-arm   "rootful"
make_repo rootless iphoneos-arm64 "rootless"

cat > "$SITE/index.html" <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Linked Chat repo</title>
<style>
  body { font-family: -apple-system, Helvetica, Arial, sans-serif; margin: 0; background: #ece5dd; color: #111; }
  header { background: #075e54; color: #fff; padding: 18px 16px; font-size: 20px; font-weight: bold; }
  main { padding: 0 16px 24px; max-width: 640px; margin: 0 auto; }
  .card { background: #fff; border-radius: 10px; padding: 14px 16px; margin-top: 16px; }
  h2 { margin: 0 0 6px; font-size: 18px; }
  p { margin: 6px 0; line-height: 1.4; }
  code { background: #f0f0f0; padding: 2px 5px; border-radius: 4px; word-break: break-all; }
  a.btn { display: inline-block; margin: 6px 6px 0 0; padding: 8px 12px; background: #128c7e; color: #fff; border-radius: 6px; text-decoration: none; }
  .muted { color: #666; font-size: 14px; }
</style>
</head>
<body>
<header>Linked Chat</header>
<main>
  <p class="muted">A WhatsApp linked-device client that runs entirely on a jailbroken iPhone/iPad (iOS 13 or newer, 64-bit). Pick the repo that matches your jailbreak, add it to your package manager, then install <b>Linked Chat</b>.</p>

  <div class="card">
    <h2>Rootless</h2>
    <p class="muted">Dopamine, palera1n (rootless) and other rootless jailbreaks.</p>
    <p><code>$BASE/rootless/</code></p>
    <a class="btn" href="sileo://source/$BASE/rootless/">Add to Sileo</a>
    <a class="btn" href="zbra://sources/add/$BASE/rootless/">Add to Zebra</a>
    <a class="btn" href="cydia://url/https://cydia.saurik.com/api/share#?source=$BASE/rootless/">Add to Cydia</a>
  </div>

  <div class="card">
    <h2>Rootful</h2>
    <p class="muted">checkra1n, unc0ver, Taurine, Odyssey and other rootful jailbreaks.</p>
    <p><code>$BASE/rootful/</code></p>
    <a class="btn" href="sileo://source/$BASE/rootful/">Add to Sileo</a>
    <a class="btn" href="zbra://sources/add/$BASE/rootful/">Add to Zebra</a>
    <a class="btn" href="cydia://url/https://cydia.saurik.com/api/share#?source=$BASE/rootful/">Add to Cydia</a>
  </div>

  <p class="muted">This is an unofficial WhatsApp client. Using it can get your WhatsApp account restricted or banned.</p>
</main>
</body>
</html>
EOF

echo "Site ready in $SITE"
