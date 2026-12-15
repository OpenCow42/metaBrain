#!/usr/bin/env bash
set -euo pipefail
commit="$1"
fixture="$PWD/.github/scripts/verify-skills-https.py"
unset METABRAIN_VERSION
export GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0='url.https://github.com/.insteadOf'
export GIT_CONFIG_VALUE_0='git@github.com:'
work=$(mktemp -d "$HOME/metabrain-1.10.0.XXXXXX")
echo "BUILD_DIR=$work"
git clone --quiet --no-checkout https://github.com/OpenCow42/metaBrain.git "$work"
cd "$work"
git checkout --quiet --detach "$commit"
[[ "$(git rev-parse HEAD)" == "$commit" ]]
uname -sm
swift --version
bash Scripts/build-linux-release.sh --version 1.10.0
case "$(uname -m)" in
  x86_64) deb_arch=amd64; tar_arch=x86_64 ;;
  aarch64) deb_arch=arm64; tar_arch=aarch64 ;;
  *) exit 1 ;;
esac
cd dist
sha256sum -c ./*.sha256
archive="mb-1.10.0-linux-$tar_arch.tar.gz"
deb="metabrain_1.10.0_$deb_arch.deb"
test "$(dpkg-deb -f "$deb" Architecture)" = "$deb_arch"
test "$(dpkg-deb -f "$deb" Version)" = 1.10.0
scratch=$(mktemp -d "$work/validate.XXXXXX")
tar -xzf "$archive" -C "$scratch"
dpkg-deb -x "$deb" "$scratch/deb"
for binaries in "$scratch/mb-1.10.0-linux-$tar_arch/bin" "$scratch/deb/usr/bin"; do
  version=$("$binaries/mb" version --no-server --no-release-check)
  printf '%s\n' "$version" | grep -Fq '"currentTag":"1.10.0"'
  version=$("$binaries/mbd" version)
  printf '%s\n' "$version" | grep -Fq '"currentTag":"1.10.0"'
  "$binaries/mb" init --no-server --store "$scratch/store.leveldb" >/dev/null
  "$binaries/mb" put --no-server --store "$scratch/store.leveldb" /release 'release smoke passed' >/dev/null
  content=$("$binaries/mb" get --no-server --store "$scratch/store.leveldb" /release)
  printf '%s\n' "$content" | grep -Fq 'release smoke passed'
  (
    socket_dir=$(mktemp -d /tmp/mb1100-linux.XXXXXXXX)
    socket="$socket_dir/mbd.sock"
    "$binaries/mbd" serve --store "$scratch/store.leveldb" --socket "$socket" >"$socket_dir/daemon.log" 2>&1 &
    daemon_pid=$!
    trap 'kill "$daemon_pid" 2>/dev/null || true; wait "$daemon_pid" 2>/dev/null || true' EXIT
    for attempt in {1..40}; do
      [[ ! -S "$socket" ]] || break
      sleep 0.25
    done
    actual=$("$binaries/mb" --store "$scratch/store.leveldb" --server "$socket" get /release)
    [[ "$actual" == "$content" ]]
  )
done
cd "$work"
python3 Tests/MetaBrainCLITests/operation-history.py "$scratch/operation/store.leveldb" "$scratch/deb/usr/bin/mb" --no-server
METABRAIN_DAEMON_BIN="$scratch/deb/usr/bin/mbd" METABRAIN_CLIENT_BIN="$scratch/deb/usr/bin/mb" \
  bash Tests/MetaBrainServerTests/daemon-smoke.sh
if [[ "$deb_arch" == amd64 ]]; then
  python3 "$fixture" --bin-dir "$scratch/deb/usr/bin"
fi
printf 'VERIFIED=%s %s\n' "$deb_arch" "$commit"
