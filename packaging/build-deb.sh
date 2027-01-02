#!/usr/bin/env bash
set -Eeuo pipefail
umask 022

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
FS_TAG="${FS_TAG:-v1.11.5}"
SOFIA_TAG="${SOFIA_TAG:-v1.13.20}"
SPANDSP_REF="${SPANDSP_REF:-51c5f417b1a9b9375a1b9c53ad7b78180de37611}"
PKG_VER="${PKG_VER:-1.11.5-16}"
PREFIX="/usr/local/freeswitch"
BUILD_ROOT="/tmp/fs-build"
STAGE="/tmp/fs-pkg"
DIST="$ROOT/dist"

echo "=== FreeSWITCH minimal Debian 13 ARM64 DEB build ==="
echo "FS_TAG=$FS_TAG SOFIA_TAG=$SOFIA_TAG SPANDSP_REF=$SPANDSP_REF PKG_VER=$PKG_VER"

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
  git ca-certificates build-essential autoconf automake libtool libtool-bin \
  pkg-config cmake yasm dpkg-dev file \
  libssl-dev libcurl4-openssl-dev libsqlite3-dev libpcre2-dev \
  libspeex-dev libspeexdsp-dev libldns-dev libedit-dev libsndfile1-dev \
  libopus-dev libtiff-dev libjpeg-dev libjbig-dev liblzma-dev uuid-dev zlib1g-dev \
  libminiupnpc-dev libsrtp2-dev libnatpmp-dev

rm -rf "$BUILD_ROOT" "$STAGE" "$PREFIX" "$DIST"
mkdir -p "$BUILD_ROOT" "$PREFIX" "$DIST"

export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
export LD_LIBRARY_PATH="$PREFIX/lib"
export CPPFLAGS="-I$PREFIX/include"
export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
export CFLAGS="-O2 -Wno-error"
export CXXFLAGS="-O2 -Wno-error"

NPROC="$(nproc)"

echo "=== Building sofia-sip ($SOFIA_TAG) ==="
git clone --depth 1 --branch "$SOFIA_TAG" https://github.com/freeswitch/sofia-sip.git "$BUILD_ROOT/sofia-sip"
pushd "$BUILD_ROOT/sofia-sip"
./bootstrap.sh
./configure --prefix="$PREFIX" --disable-static
make -j"$NPROC"
make install
popd

echo "=== Building spandsp ($SPANDSP_REF) ==="
git clone https://github.com/freeswitch/spandsp.git "$BUILD_ROOT/spandsp"
pushd "$BUILD_ROOT/spandsp"
git checkout "$SPANDSP_REF"
./bootstrap.sh
./configure --prefix="$PREFIX" --disable-static
make -j"$NPROC"
make install
popd

echo "=== Building FreeSWITCH ($FS_TAG) ==="
git clone --depth 1 --branch "$FS_TAG" https://github.com/signalwire/freeswitch.git "$BUILD_ROOT/freeswitch"
pushd "$BUILD_ROOT/freeswitch"
for p in "$ROOT"/patches/*.patch; do
  if [ -f "$p" ]; then
    echo "=== Applying patch: $(basename "$p") ==="
    git apply --check "$p"
    git apply "$p"
  fi
done
./bootstrap.sh -j
cp "$ROOT/modules.conf" ./modules.conf
./configure --prefix="$PREFIX" --disable-static
make -j"$NPROC"
make install
popd

echo "=== Installed layout ==="
ls -la "$PREFIX"
rm -f "$PREFIX/bin/switch_eavesdrop"

echo "=== Stripping binaries and trimming build-only files ==="
find "$PREFIX/bin" "$PREFIX/lib" -type f 2>/dev/null | while read -r f; do
  if file "$f" | grep -q 'ELF'; then
    strip --strip-unneeded "$f" || true
  fi
done
find "$PREFIX" -name '*.la' -delete
rm -rf "$PREFIX/include" "$PREFIX/lib/pkgconfig"

echo "=== Staging Debian package ==="
mkdir -p "$STAGE/DEBIAN" "$STAGE/usr/local/bin" "$STAGE/usr/lib/systemd/system"
cp -a "$PREFIX" "$STAGE/usr/local/freeswitch"
if [ -d "$STAGE/usr/local/freeswitch/etc/freeswitch" ]; then
  mv "$STAGE/usr/local/freeswitch/etc/freeswitch" "$STAGE/usr/local/freeswitch/etc/freeswitch-example"
fi
if [ -f "$ROOT/packaging/dialplan-default.xml" ] && [ -d "$STAGE/usr/local/freeswitch/etc/freeswitch-example/dialplan" ]; then
  install -m 0640 "$ROOT/packaging/dialplan-default.xml" "$STAGE/usr/local/freeswitch/etc/freeswitch-example/dialplan/default.xml"
fi
if [ -d "$STAGE/usr/local/freeswitch/conf" ]; then
  mv "$STAGE/usr/local/freeswitch/conf" "$STAGE/usr/local/freeswitch/conf-example"
fi
mkdir -p \
  "$STAGE/usr/local/freeswitch/var/lib/freeswitch" \
  "$STAGE/usr/local/freeswitch/var/log/freeswitch" \
  "$STAGE/usr/local/freeswitch/var/run/freeswitch" \
  "$STAGE/usr/local/freeswitch/db" \
  "$STAGE/usr/local/freeswitch/log" \
  "$STAGE/usr/local/freeswitch/run" \
  "$STAGE/usr/local/freeswitch/storage" \
  "$STAGE/usr/local/freeswitch/recordings"

ln -s /usr/local/freeswitch/bin/freeswitch "$STAGE/usr/local/bin/freeswitch"
ln -s /usr/local/freeswitch/bin/fs_cli "$STAGE/usr/local/bin/fs_cli"
install -m 0644 "$ROOT/packaging/freeswitch.service" "$STAGE/usr/lib/systemd/system/freeswitch.service"

echo "=== Computing runtime shared library dependencies ==="
SHLIB_DIR="$(mktemp -d)"
mkdir -p "$SHLIB_DIR/debian"
cat > "$SHLIB_DIR/debian/control" <<'EOF'
Source: freeswitch-minimal

Package: freeswitch-minimal
Architecture: arm64
EOF

ELFS=(
  "$PREFIX/bin/freeswitch"
  "$PREFIX/bin/fs_cli"
)
while IFS= read -r -d '' f; do
  ELFS+=("$f")
done < <(find "$PREFIX/lib" -type f \( -name '*.so' -o -name '*.so.*' \) -print0)

pushd "$SHLIB_DIR" >/dev/null
SHLIBS_DEP="$(dpkg-shlibdeps -O --ignore-missing-info -l"$PREFIX/lib" "${ELFS[@]}" | sed -n 's/^shlibs:Depends=//p')"
popd >/dev/null
rm -rf "$SHLIB_DIR"

DEPS="adduser, ca-certificates, systemd"
if [ -n "$SHLIBS_DEP" ]; then
  DEPS="$DEPS, $SHLIBS_DEP"
fi
echo "Resolved Depends: $DEPS"

cat > "$STAGE/DEBIAN/control" <<EOF
Package: freeswitch-minimal
Version: $PKG_VER
Architecture: arm64
Section: comm
Priority: optional
Maintainer: Local Builder <builder@example.invalid>
Depends: $DEPS
Description: Minimal FreeSWITCH $FS_TAG build for Debian 13 (trixie) arm64
 Self-contained minimal build with sofia-sip ($SOFIA_TAG), spandsp, mod_sofia
 (TLS + proxy_media / bypass_media), mod_opus, mod_dialplan_xml and
 mod_event_socket installed under /usr/local/freeswitch.
EOF

cat > "$STAGE/DEBIAN/postinst" <<'SCRIPT'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
  if ! getent passwd freeswitch >/dev/null 2>&1; then
    adduser --system --group --no-create-home --home /usr/local/freeswitch --shell /usr/sbin/nologin freeswitch
  fi
  if [ ! -e /usr/local/freeswitch/etc/freeswitch ] && [ -d /usr/local/freeswitch/etc/freeswitch-example ]; then
    cp -a /usr/local/freeswitch/etc/freeswitch-example /usr/local/freeswitch/etc/freeswitch
  fi
  if [ ! -e /usr/local/freeswitch/conf ] && [ -d /usr/local/freeswitch/conf-example ]; then
    cp -a /usr/local/freeswitch/conf-example /usr/local/freeswitch/conf
  fi
  for d in var/lib/freeswitch var/log/freeswitch var/run/freeswitch db log run storage recordings; do
    mkdir -p "/usr/local/freeswitch/$d"
    chown -R freeswitch:freeswitch "/usr/local/freeswitch/$d"
  done
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload
  fi
  echo "freeswitch-minimal installed under /usr/local/freeswitch."
  echo "Configure /usr/local/freeswitch/conf, then run: sudo systemctl enable --now freeswitch"
fi
exit 0
SCRIPT

cat > "$STAGE/DEBIAN/prerm" <<'SCRIPT'
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -d /run/systemd/system ]; then
  systemctl stop freeswitch.service || true
  systemctl disable freeswitch.service || true
fi
exit 0
SCRIPT

cat > "$STAGE/DEBIAN/postrm" <<'SCRIPT'
#!/bin/sh
set -e
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload
fi
exit 0
SCRIPT

chmod 0755 "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/prerm" "$STAGE/DEBIAN/postrm"

OUT_DEB="$DIST/freeswitch-minimal_${PKG_VER}_arm64.deb"
dpkg-deb --root-owner-group --build "$STAGE" "$OUT_DEB"
(cd "$DIST" && sha256sum "$(basename "$OUT_DEB")" > SHA256SUMS)
dpkg-deb --info "$OUT_DEB"
ls -lh "$DIST"
