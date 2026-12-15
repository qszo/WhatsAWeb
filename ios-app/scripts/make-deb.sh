#!/bin/bash
# Packages a built (and ldid-signed) .app into a .deb for a jailbroken iPhone/iPad.
#
#   make-deb.sh <path/to/LinkedChat.app> <rootful|rootless> <version> <output-dir>
#
#   rootful   installs to /Applications            (checkra1n, unc0ver, Taurine, Odyssey, older jailbreaks)
#   rootless  installs to /var/jb/Applications     (palera1n rootless, Dopamine, newer jailbreaks)
#
# Needs: bash, python3, dpkg-deb. Works on Linux and macOS (macOS: brew install dpkg).
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: $0 <App.app> <rootful|rootless> <version> <output-dir>" >&2
  exit 2
fi
APP="${1%/}"; LAYOUT="$2"; VERSION="$3"; OUT="$4"

[ -d "$APP" ]            || { echo "error: $APP is not a directory" >&2; exit 1; }
[ -f "$APP/Info.plist" ] || { echo "error: $APP/Info.plist not found" >&2; exit 1; }
command -v dpkg-deb >/dev/null || { echo "error: dpkg-deb not found" >&2; exit 1; }
echo "$VERSION" | grep -Eq '^[0-9][A-Za-z0-9.+~-]*$' || { echo "error: bad version '$VERSION' (must start with a digit)" >&2; exit 1; }

case "$LAYOUT" in
  rootful)  PREFIX="";        ARCH="iphoneos-arm";   UICACHE_FALLBACK="/usr/bin/uicache" ;;
  rootless) PREFIX="/var/jb"; ARCH="iphoneos-arm64"; UICACHE_FALLBACK="/var/jb/usr/bin/uicache" ;;
  *) echo "error: layout must be rootful or rootless" >&2; exit 1 ;;
esac

# Read the identity of the app from its Info.plist (works for binary and XML plists).
read_key() {
  python3 -I -c 'import plistlib,sys
d = plistlib.load(open(sys.argv[1], "rb"))
v = d.get(sys.argv[2]) or ""
print(v if isinstance(v, str) else "")' "$APP/Info.plist" "$1"
}
BUNDLE_ID="$(read_key CFBundleIdentifier)"
NAME="$(read_key CFBundleDisplayName)"
[ -n "$NAME" ] || NAME="$(read_key CFBundleName)"
[ -n "$BUNDLE_ID" ] || { echo "error: CFBundleIdentifier missing from Info.plist" >&2; exit 1; }
[ -n "$NAME" ] || NAME="$(basename "$APP" .app)"

PKG_ID="$(echo "$BUNDLE_ID" | tr 'A-Z' 'a-z')"
APP_NAME="$(basename "$APP")"
INSTALL_DIR="$PREFIX/Applications/$APP_NAME"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE$PREFIX/Applications" "$STAGE/DEBIAN" "$OUT"
# mktemp creates the staging dir as 0700, and the package root's mode is applied to / on install.
chmod 755 "$STAGE" "$STAGE/DEBIAN"
[ -z "$PREFIX" ] || chmod 755 "$STAGE$PREFIX"
cp -R "$APP" "$STAGE$PREFIX/Applications/"

# Normalise permissions: owner rw, everyone else read-only; keep the execute bits the build produced.
chmod -R u+rwX,go+rX,go-w "$STAGE$PREFIX/Applications/$APP_NAME"
find "$STAGE$PREFIX/Applications/$APP_NAME" \( -name '.DS_Store' -o -name '._*' \) -delete

SIZE_KB="$(du -sk "$STAGE$PREFIX" | cut -f1)"

cat > "$STAGE/DEBIAN/control" <<EOF
Package: $PKG_ID
Name: $NAME
Version: $VERSION
Architecture: $ARCH
Description: WhatsApp linked-device client that runs entirely on this device
Maintainer: Linked Chat <noreply@example.invalid>
Author: Linked Chat <noreply@example.invalid>
Section: Applications
Depends: firmware (>= 13.0)
Installed-Size: $SIZE_KB
EOF

cat > "$STAGE/DEBIAN/postinst" <<EOF
#!/bin/sh
# Make SpringBoard notice the new app.
UC="\$(command -v uicache 2>/dev/null || true)"
[ -n "\$UC" ] || UC="$UICACHE_FALLBACK"
if [ -x "\$UC" ]; then
  "\$UC" -p "$INSTALL_DIR" >/dev/null 2>&1 || "\$UC" >/dev/null 2>&1 || true
fi
exit 0
EOF

cat > "$STAGE/DEBIAN/postrm" <<EOF
#!/bin/sh
case "\$1" in
  remove|purge)
    UC="\$(command -v uicache 2>/dev/null || true)"
    [ -n "\$UC" ] || UC="$UICACHE_FALLBACK"
    if [ -x "\$UC" ]; then
      "\$UC" -u "$INSTALL_DIR" >/dev/null 2>&1 || "\$UC" >/dev/null 2>&1 || true
    fi
    ;;
esac
exit 0
EOF
chmod 755 "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/postrm"

DEB="$OUT/${PKG_ID}_${VERSION}_${ARCH}.deb"
# gzip + root ownership: the dpkg on older jailbreaks can't read zstd/xz and rejects non-root files.
dpkg-deb --root-owner-group -Zgzip -b "$STAGE" "$DEB" >/dev/null
echo "Built $DEB  ($LAYOUT, $(du -h "$DEB" | cut -f1))"
