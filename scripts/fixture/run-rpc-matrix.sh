#!/usr/bin/env bash
# Native, loopback-only fixtures for the versioned RPC integration tests.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$DIR/../.." && pwd)"
PORT=19093
matrix_arch="$(uname -m)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/transmission-rpc-matrix.XXXXXXXX")"
daemon_pid=

stop_daemon() {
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
    echo "Usage: $0 VERSION=/absolute/path/to/transmission-daemon ..." >&2
    exit 2
fi

for entry in "$@"; do
    version="${entry%%=*}"
    daemon="${entry#*=}"
    case "$version" in
        3.00|4.0.6|4.1.0|4.1.4) ;;
        *) echo "Unsupported matrix version: $version" >&2; exit 2 ;;
    esac
    if [[ "$daemon" != /* || ! -x "$daemon" ]]; then
        echo "Supply an absolute executable path for Transmission $version." >&2
        exit 2
    fi
    if [[ "$("$daemon" --version 2>&1)" != "transmission-daemon $version "* ]]; then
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
    plutil -replace rpc-bind-address -string 127.0.0.1 "$settings"
    plutil -replace rpc-port -integer "$PORT" "$settings"
    plutil -replace rpc-url -string "$rpc_prefix" "$settings"
    plutil -replace rpc-password -string "$nonce" "$settings"
    plutil -replace download-dir -string "$downloads" "$settings"
    plutil -replace peer-port-random-on-start -bool true "$settings"
    plutil -insert bind-address-ipv4 -string 127.0.0.1 "$settings"
    plutil -insert bind-address-ipv6 -string ::1 "$settings"
    plutil -convert json "$settings"

    "$daemon" -f -g "$config" > "$config/daemon.log" 2>&1 &
    daemon_pid=$!
    ready=false
    for ((attempt = 0; attempt < 30; attempt++)); do
        kill -0 "$daemon_pid" 2>/dev/null || break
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
