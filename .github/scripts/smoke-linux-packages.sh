#!/usr/bin/env bash
set -euo pipefail

arch="$1"
assets="$2"
version=1.10.0
if command -v swift >/dev/null; then
  echo 'Swift present in validation environment' >&2
  exit 1
fi
. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 26.04 ]]
test "$(dpkg --print-architecture)" = "$arch"
case "$arch" in
  amd64) tar_arch=x86_64 ;;
  arm64) tar_arch=aarch64 ;;
  *) exit 1 ;;
esac
cd "$assets"
sha256sum -c ./*.sha256
apt-get install -y -qq "./metabrain_${version}_${arch}.deb"
[[ "$(dpkg-query -W -f='${Version}' metabrain)" == "$version" ]]
work=$(mktemp -d /tmp/meta1100.XXXXXXXX)
archive="mb-$version-linux-$tar_arch"
tar -xzf "$archive.tar.gz" -C "$work"
for binaries in "$work/$archive/bin" '/usr/bin'; do
  (
    test_work=$(mktemp -d "$work/check.XXXXXXXX")
    store="$test_work/store.leveldb"
    socket="$test_work/mbd.sock"
    mb="$binaries/mb"
    mbd="$binaries/mbd"
    for result in "$("$mb" version --no-server --no-release-check)" "$("$mbd" version)"; do
      [[ "$result" == *'"currentTag":"'"$version"'"'* ]]
    done
    "$mb" --store "$store" --no-server init --empty >/dev/null
    "$mb" --store "$store" --no-server put /check.md '[RFC](https://www.rfc-editor.org/rfc/rfc9110.html) [Loopback](http://127.0.0.1/test)' >/dev/null
    note=$("$mb" --store "$store" --no-server get /check.md)
    [[ "$note" == *'"path":"/check.md"'* ]]
    "$mbd" serve --store "$store" --socket "$socket" >"$test_work/daemon.log" 2>&1 &
    daemon_pid=$!
    trap 'kill "$daemon_pid" 2>/dev/null || true; wait "$daemon_pid" 2>/dev/null || true' EXIT
    for attempt in {1..40}; do
      [[ ! -S "$socket" ]] || break
      sleep 0.25
    done
    actual=$("$mb" --store "$store" --server "$socket" get /check.md)
    [[ "$actual" == "$note" ]]
    "$mb" --store "$store" --server "$socket" lint /check.md --check-external --format json \
      | python3 -c 'import json,sys; assert {check["status"] for check in json.load(sys.stdin)["externalChecks"]} == {"reachable", "blocked"}'
    printf 'Ubuntu %s %s verified direct, daemon, HTTPS, and loopback protection from %s\n' "$VERSION_ID" "$arch" "$binaries"
  )
done
