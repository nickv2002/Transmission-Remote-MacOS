#!/usr/bin/env bash
# Loopback-only fixtures for the versioned RPC integration tests. Each entry is
# VERSION=/absolute/path/to/transmission-daemon (native) or VERSION=docker (the
# pinned image below). Run ad hoc; not part of `make test` / `make fixture-test`.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$DIR/../.." && pwd)"
PORT=19093
matrix_arch="$(uname -m)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/transmission-rpc-matrix.XXXXXXXX")"
daemon_pid=
CONTAINER=transgui-rpc-matrix

# linuxserver/transmission, pinned by digest so a moved tag can't change a run.
image_digest() {
    case "$1" in
        3.00) echo 1b067ac22b086cdc6988120b500f3504ce735415ab14c30516578f5f04476e09 ;;  # version-3.00-r8
        4.0.6) echo 541c41dd322c39895161e79af9ae4663544b4e82d141f0d1c2e90823180ca8d8 ;; # version-4.0.6-r0
        4.1.0) echo 3f75efdb5203efb4daecec06f1ecd728b488fc537651df0ba7dca94a3e39b6e4 ;; # version-4.1.0-r0
        4.1.2) echo 9e876c15ed4f9e7dbd9c7ad1b80664518b0733e3f7485de07f3e8cc8b436f2c0 ;; # version-4.1.2-r0
        4.1.3) echo ebefa8cb3e36a8ce667b7739f51b86c24e9fd07f367e9fee9f21df48ea4e6542 ;; # version-4.1.3-r0
        *) return 1 ;;
    esac
}
container_running=

stop_daemon() {
    if [ -n "$container_running" ]; then
        docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
        container_running=
    fi
    if [ -n "$daemon_pid" ]; then
        kill "$daemon_pid" 2>/dev/null || true
        wait "$daemon_pid" 2>/dev/null || true
        daemon_pid=
    fi
}

cleanup() {
    stop_daemon
    rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$#" -eq 0 ]; then
    echo "Usage: $0 VERSION=/absolute/path/to/transmission-daemon|docker ..." >&2
    exit 2
fi

for entry in "$@"; do
    version="${entry%%=*}"
    daemon="${entry#*=}"
    case "$version" in
        3.00|4.0.6|4.1.0|4.1.2|4.1.3|4.1.4) ;;
        *) echo "Unsupported matrix version: $version" >&2; exit 2 ;;
    esac
    if [ "$daemon" = docker ]; then
        if ! digest="$(image_digest "$version")"; then
            echo "No pinned image for Transmission $version." >&2
            exit 2
        fi
    elif [[ "$daemon" != /* || ! -x "$daemon" ]]; then
        echo "Supply \"docker\" or an absolute executable path for Transmission $version." >&2
        exit 2
    elif [[ "$("$daemon" --version 2>&1)" != "transmission-daemon $version "* ]]; then
        echo "The supplied daemon does not report Transmission $version." >&2
        exit 2
    fi
    if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | grep -q .; then
        echo "RPC test port $PORT is already in use." >&2
        exit 1
    fi

    # A random path and password keep the tests tied to this exact instance.
    nonce="$(uuidgen | tr '[:upper:]' '[:lower:]')"
    rpc_prefix="/rpc-matrix-$nonce/"
    config="$WORK/$nonce/config"
    downloads="$WORK/$nonce/downloads"
    mkdir -p "$config" "$downloads"
    settings="$config/settings.json"
    cp "$DIR/settings.json.template" "$settings"
    plutil -replace rpc-url -string "$rpc_prefix" "$settings"
    plutil -replace rpc-password -string "$nonce" "$settings"
    plutil -replace download-dir -string "$downloads" "$settings"
    plutil -replace peer-port-random-on-start -bool true "$settings"
    if [ "$daemon" = docker ]; then
        # The template's bind address, port and open whitelist suit a container,
        # which is published on loopback only.
        plutil -convert json -r "$settings"
        container_running=true
        # Downloads mount at the host path so the test can check the files.
        docker run -d --name "$CONTAINER" -e PUID="$(id -u)" -e PGID="$(id -g)" \
            -p "127.0.0.1:$PORT:9091" -v "$config:/config" -v "$downloads:$downloads" \
            "lscr.io/linuxserver/transmission@sha256:$digest" >/dev/null
    else
        plutil -replace rpc-bind-address -string 127.0.0.1 "$settings"
        plutil -replace rpc-port -integer "$PORT" "$settings"
        plutil -insert bind-address-ipv4 -string 127.0.0.1 "$settings"
        plutil -insert bind-address-ipv6 -string ::1 "$settings"
        plutil -convert json "$settings"
        "$daemon" -f -g "$config" > "$config/daemon.log" 2>&1 &
        daemon_pid=$!
    fi
    ready=false
    for ((attempt = 0; attempt < 30; attempt++)); do
        if [ -n "$daemon_pid" ]; then
            kill -0 "$daemon_pid" 2>/dev/null || break
        else
            [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || break
        fi
        status="$(curl --noproxy '*' -s -o /dev/null -w '%{http_code}' --max-time 1 \
            -u "fixture:$nonce" -H 'Content-Type: application/json' --data '{}' \
            "http://127.0.0.1:$PORT${rpc_prefix}rpc" || true)"
        if [ "$status" = 409 ]; then
            ready=true
            break
        fi
        sleep 1
    done
    if [ "$ready" != true ]; then
        echo "Transmission $version did not open its disposable RPC endpoint." >&2
        [ -z "$container_running" ] || docker logs --tail 20 "$CONTAINER" >&2
        exit 1
    fi

    echo "Testing Transmission $version on loopback port $PORT"
    test_log="$config/xcodebuild.log"
    TEST_RUNNER_RPC_MATRIX_VERSION="$version" TEST_RUNNER_RPC_MATRIX_PASSWORD="$nonce" \
    TEST_RUNNER_RPC_MATRIX_PATH="${rpc_prefix}rpc" TEST_RUNNER_RPC_MATRIX_DOWNLOADS="$downloads" \
        xcodebuild -project "$REPO_ROOT/TransmissionRemote.xcodeproj" -scheme TransmissionRemote \
        -configuration Debug -destination "platform=macOS,arch=$matrix_arch" \
        -derivedDataPath "$REPO_ROOT/build/RPCMatrix" \
        -clonedSourcePackagesDirPath "$REPO_ROOT/build/SourcePackages" \
        -parallel-testing-enabled NO -only-testing:TransmissionRemoteTests/FixtureRPCDialectTests \
        COMPILER_INDEX_STORE_ENABLE=NO test | tee "$test_log"
    if ! grep -q '\*\* TEST SUCCEEDED \*\*' "$test_log" ||
        ! grep -q 'testReadWriteAndRemovalOnTheNegotiatedProtocol.*passed' "$test_log"; then
        echo "No passing native RPC fixture test for Transmission $version." >&2
        exit 1
    fi

    stop_daemon
done
