#!/bin/bash
# Exercise the action with a local release manifest, without downloading an SDK.
set -eu
cd "$(dirname "$0")"
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
export RUNNER_OS=Windows RUNNER_ARCH=ARM64
export RUNNER_TEMP="$TEST_DIR/temp" RUNNER_TOOL_CACHE="$TEST_DIR/tools"
export FLUTTER_RELEASE_URL="file://$TEST_DIR"
mkdir -p "$RUNNER_TEMP" "$TEST_DIR/stable/windows"
touch "$TEST_DIR/stable/windows/flutter_windows_3.35.5-stable.zip"

cat > "$TEST_DIR/releases_windows.json" <<'EOF'
{
  "current_release": {"stable": "new"},
  "releases": [
    {"hash":"new","channel":"stable","version":"3.35.5","dart_sdk_arch":"x64","archive":"stable/windows/flutter_windows_3.35.5-stable.zip","sha256":"unused"},
    {"hash":"new","channel":"beta","version":"3.35.5","dart_sdk_arch":"arm64","archive":"beta/windows/wrong-channel.zip","sha256":"unused"}
  ]
}
EOF

expect_unavailable() {
	if output=$(bash action.sh "$1" stable 2>&1); then
		echo "Expected $1 to fail on Windows ARM64"
		exit 1
	fi
	if [[ $output != *"::error::"*"Windows ARM64"*"$1"*"stable"* || $output == *"Downloading "* ]]; then
		echo "Expected an availability error before download for $1, got: $output"
		exit 1
	fi
	echo "ok: unavailable $1"
}

expect_unavailable 3.35.5
expect_unavailable latest

# A new architecture may have a different archive name and lag the current hash.
jq '.releases += [{
	"hash":"old", "channel":"stable", "version":"3.35.4", "dart_sdk_arch":"arm64",
	"archive":"stable/windows/arm64-sdk.zip", "sha256":("0" * 64)
}]' "$TEST_DIR/releases_windows.json" > "$TEST_DIR/updated.json"
mv "$TEST_DIR/updated.json" "$TEST_DIR/releases_windows.json"
touch "$TEST_DIR/stable/windows/arm64-sdk.zip"
for version in v3.35.4 latest; do
	# A deliberately bad checksum stops the action before extraction.
	if output=$(bash action.sh "$version" stable 2>&1) ||
		[[ $output != *"Downloading $FLUTTER_RELEASE_URL/stable/windows/arm64-sdk.zip"*"Checksum verification failed"* ]]; then
		echo "Expected verification of the manifest archive for $version, got: $output"
		exit 1
	fi
	echo "ok: selected the ARM64 archive and rejected a bad checksum for $version"
done
