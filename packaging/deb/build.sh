#!/usr/bin/env bash
# Собирает packaging/deb/out/vpnclient_<версия>_amd64.deb из исходников.
#
#   VERSION=0.1.0 packaging/deb/build.sh
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PKG=$ROOT/packaging/deb
VERSION=${VERSION:-0.1.0}
ARCH=amd64
OUT=$PKG/out
STAGE=$OUT/vpnclient_${VERSION}_${ARCH}
BUNDLE=$ROOT/app/build/linux/x64/release/bundle

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

echo "==> Xray Core"
read -r XRAY_URL XRAY_SHA256 < <(awk '$1 == "linux-x64" { print $2, $3 }' "$PKG/../xray-release.txt")
if [[ -n ${XRAY_ARCHIVE:-} ]]; then
  cp -- "$XRAY_ARCHIVE" "$WORK_DIR/xray.zip"
else
  curl --fail --silent --show-error --location --retry 2 --connect-timeout 15 --max-time 180 \
    --output "$WORK_DIR/xray.zip" "$XRAY_URL"
fi
(cd "$WORK_DIR" && printf '%s  xray.zip\n' "$XRAY_SHA256" | sha256sum --check)
unzip -q "$WORK_DIR/xray.zip" xray LICENSE -d "$WORK_DIR/xray"

echo "==> daemon"
make -C "$ROOT/daemon" build VERSION="$VERSION"

echo "==> app"
make -C "$ROOT/app" generate l10n
(cd "$ROOT/app" && flutter build linux --release --build-name="$VERSION")

echo "==> staging"
rm -rf "$STAGE"
install -Dm755 "$ROOT/daemon/bin/vpnd" "$STAGE/usr/lib/vpnclient/vpnd"
install -Dm755 "$ROOT/daemon/bin/vpnctl" "$STAGE/usr/bin/vpnctl"
install -Dm755 "$WORK_DIR/xray/xray" "$STAGE/usr/lib/vpnclient/xray"
mkdir -p "$STAGE/usr/lib/vpnclient/app"
cp -a "$BUNDLE/." "$STAGE/usr/lib/vpnclient/app/"
ln -s ../lib/vpnclient/app/vpnclient "$STAGE/usr/bin/vpnclient"

install -Dm644 "$PKG/vpnd.service" "$STAGE/usr/lib/systemd/system/vpnd.service"
install -Dm644 "$PKG/vpnd.socket" "$STAGE/usr/lib/systemd/system/vpnd.socket"
install -Dm644 "$PKG/org.vpnclient.policy" "$STAGE/usr/share/polkit-1/actions/org.vpnclient.policy"
install -Dm644 "$PKG/org.vpnclient.vpnclient.desktop" "$STAGE/usr/share/applications/org.vpnclient.vpnclient.desktop"
for size in 48 128 256; do
  install -Dm644 "$PKG/icons/vpnclient-$size.png" "$STAGE/usr/share/icons/hicolor/${size}x${size}/apps/vpnclient.png"
done
install -Dm644 "$PKG/copyright" "$STAGE/usr/share/doc/vpnclient/copyright"
install -Dm644 "$WORK_DIR/xray/LICENSE" "$STAGE/usr/share/doc/vpnclient/xray-license"
install -Dm644 "$ROOT/daemon/internal/configbuilder/geodata/NOTICE" "$STAGE/usr/share/doc/vpnclient/geodata-notice"
install -Dm644 "$ROOT/daemon/internal/configbuilder/geodata/LICENSE-V2Fly" "$STAGE/usr/share/doc/vpnclient/geodata-domain-list-license"

# Права из рабочего каталога (umask сборщика) в пакет не переносим.
chmod -R u=rwX,go=rX "$STAGE"
chmod 755 "$STAGE/usr/lib/vpnclient/vpnd" "$STAGE/usr/bin/vpnctl" "$STAGE/usr/lib/vpnclient/app/vpnclient"

echo "==> dependencies"
# dpkg-shlibdeps ищет debian/control в текущем каталоге.
SHLIBS_DIR=$WORK_DIR/shlibs
mkdir -p "$SHLIBS_DIR/debian"
printf 'Source: vpnclient\n\nPackage: vpnclient\nArchitecture: %s\n' "$ARCH" > "$SHLIBS_DIR/debian/control"
mapfile -t ELF_FILES < <(find "$STAGE/usr/lib/vpnclient/app" -type f \( -name '*.so' -o -name vpnclient \))
SHLIBS=$(cd "$SHLIBS_DIR" && dpkg-shlibdeps -O --ignore-missing-info \
  -l"$STAGE/usr/lib/vpnclient/app/lib" "${ELF_FILES[@]}" 2>/dev/null | sed -n 's/^shlibs:Depends=//p')
if [ -z "$SHLIBS" ]; then
  echo "dpkg-shlibdeps returned no dependencies" >&2
  exit 1
fi

INSTALLED_SIZE=$(du -sk --exclude=DEBIAN "$STAGE" | cut -f1)
mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<EOF
Package: vpnclient
Version: $VERSION
Architecture: $ARCH
Maintainer: VPN Client developers <noreply@example.invalid>
Installed-Size: $INSTALLED_SIZE
Depends: $SHLIBS, nftables, polkitd, systemd, dbus
Recommends: gnome-keyring, gnome-shell-extension-appindicator
Section: net
Priority: optional
Homepage: https://example.invalid/vpnclient
Description: VPN client for VLESS and Hysteria2
 Desktop VPN client with a Flutter interface and a privileged daemon based
 on sing-box. Supports VLESS (TLS, Reality, XTLS-Vision, WebSocket, gRPC, XHTTP)
 and Hysteria2, kill switch, DNS leak protection and domain-based bypass.
EOF
install -m755 "$PKG/postinst" "$PKG/prerm" "$PKG/postrm" "$STAGE/DEBIAN/"

echo "==> package"
dpkg-deb --root-owner-group -Zxz --build "$STAGE" "$OUT/vpnclient_${VERSION}_${ARCH}.deb"
rm -rf "$STAGE"
echo "Built $OUT/vpnclient_${VERSION}_${ARCH}.deb"
