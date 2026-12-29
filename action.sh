#!/bin/bash
OS=${RUNNER_OS:-linux}
ARCH=${RUNNER_ARCH:-x64}

# Action inputs
FLUTTER_VERSION=${1:-"latest"}
FLUTTER_CHANNEL=${2:-"stable"}
FLUTTER_OS=$(echo "${OS}" | awk '{print tolower($0)}')
FLUTTER_ARCH=$(echo "${ARCH}" | awk '{print tolower($0)}')
FLUTTER_RELEASE_URL=${FLUTTER_RELEASE_URL:-"https://storage.googleapis.com/flutter_infra_release/releases"}

# WARNING:
# Setting the Flutter SDK version to "latest" will automatically determine the latest Flutter SDK version via the release manifest.
# But it will break the caching mechanism, and the action will download the Flutter SDK on every run.

# Flutter SDK release manifest
echo "Fetching Flutter SDK release manifest..."
FLUTTER_RELEASE_MANIFEST_URL="${FLUTTER_RELEASE_URL}/releases_${FLUTTER_OS}.json"
FLUTTER_RELEASE_MANIFEST_FILE="${RUNNER_TEMP}/releases_${FLUTTER_OS}.json"
curl --silent --connect-timeout 15 --retry 5 "$FLUTTER_RELEASE_MANIFEST_URL" -o "$FLUTTER_RELEASE_MANIFEST_FILE"
if [ $? -ne 0 ]; then
	echo -e "::error::Failed to fetch Flutter SDK release manifest."
	exit 1
fi

# Use one release for the version, archive path and checksum. The current
# release may not yet be available for every architecture in the channel.
FLUTTER_VERSION=${FLUTTER_VERSION#v}
if ! FLUTTER_RELEASE=$(jq -cj --arg channel "$FLUTTER_CHANNEL" --arg arch "$FLUTTER_ARCH" --arg version "$FLUTTER_VERSION" '
	.current_release[$channel] as $current
	| [.releases[] | select(.channel == $channel and .dart_sdk_arch == $arch)]
	| if $version == "latest" then
		(map(select(.hash == $current))[0] // .[0])
	  else
		map(select(.version == $version))[0]
	  end
	| select(. != null)
	| {version, archive, sha256, current: (.hash == $current)}
' "$FLUTTER_RELEASE_MANIFEST_FILE"); then
	echo "::error::Failed to parse Flutter SDK release manifest."
	exit 1
fi

if [[ $FLUTTER_VERSION == "latest" && -n $FLUTTER_RELEASE ]]; then
	if ! FLUTTER_VERSION=$(jq -ej '.version // empty' <<< "$FLUTTER_RELEASE"); then
		echo "::error::Missing version in the Flutter SDK release manifest."
		exit 1
	fi
	if ! jq -e '.current' <<< "$FLUTTER_RELEASE" >/dev/null; then
		echo "::warning::The current ${FLUTTER_CHANNEL} release is unavailable for ${OS} ${ARCH}. Using ${FLUTTER_VERSION} instead."
	fi
	echo "Found the latest Flutter SDK version: ${FLUTTER_VERSION}"
fi

# Preserve the minimum version hint for Apple Silicon.
if [[ $FLUTTER_OS == "macos" && $FLUTTER_ARCH == "arm64" && $FLUTTER_VERSION < 3.* ]]; then
	echo "::error::Flutter SDK version \"${FLUTTER_VERSION}\" is not supported on Apple Silicon. Please use version 3.0.0 or higher."
	exit 1
fi

# Flutter runner tool cache and pub cache
# Thanks to @alijvhr for providing a fix, https://github.com/flutter-actions/setup-flutter/pull/11
FLUTTER_RUNNER_TOOL_CACHE="${RUNNER_TOOL_CACHE}/flutter/${FLUTTER_VERSION}/${FLUTTER_CHANNEL}"
FLUTTER_PUB_CACHE="${RUNNER_TEMP}/flutter/pub-cache"

# Check if Flutter SDK already exists, otherwise download and install
if [[ $FLUTTER_VERSION == "latest" || ! -d "$FLUTTER_RUNNER_TOOL_CACHE" ]]; then
	if [[ -z $FLUTTER_RELEASE ]]; then
		echo "::error::No Flutter SDK is available for ${OS} ${ARCH} (version: ${FLUTTER_VERSION}, channel: ${FLUTTER_CHANNEL}). Choose another runner or SDK version."
		exit 1
	fi

	FLUTTER_RELEASE_ARCHIVE=$(jq -j '.archive // empty' <<< "$FLUTTER_RELEASE")
	FLUTTER_RELEASE_SHA256=$(jq -j '.sha256 // empty' <<< "$FLUTTER_RELEASE")
	if [[ -z $FLUTTER_RELEASE_ARCHIVE || -z $FLUTTER_RELEASE_SHA256 ]]; then
		echo "::error::Missing archive or checksum in the Flutter SDK release manifest."
		exit 1
	fi
	FLUTTER_BUILD_ARTIFACT_ID="${FLUTTER_RELEASE_ARCHIVE##*/}"
	FLUTTER_BUILD_ARTIFACT_URL="${FLUTTER_RELEASE_URL}/${FLUTTER_RELEASE_ARCHIVE}"

	echo "Installing Flutter SDK version: ${FLUTTER_VERSION} (${FLUTTER_CHANNEL}) on \"${FLUTTER_OS}_${FLUTTER_ARCH}\" ..."

	# Download Flutter SDK build artifact
	echo "Downloading ${FLUTTER_BUILD_ARTIFACT_URL}"
	FLUTTER_BUILD_ARTIFACT_FILE="${RUNNER_TEMP}/${FLUTTER_BUILD_ARTIFACT_ID}"
	curl --connect-timeout 15 --retry 5 -C - -o "${FLUTTER_BUILD_ARTIFACT_FILE}" "$FLUTTER_BUILD_ARTIFACT_URL"
	if [ $? -ne 0 ]; then
		echo -e "::error::Download failed! Please check passed arguments."
		exit 1
	fi

	# Verifying checksum
	echo -n "Verifying checksum: "
	if [[ $FLUTTER_OS == "macos" ]]
	then
		# Note: on macOS put 2 spaces between the hash and the filename
		echo "${FLUTTER_RELEASE_SHA256}  ${FLUTTER_BUILD_ARTIFACT_FILE}" | shasum -a 256 -c -
		FLUTTER_RELEASE_SHA256_CODE=$?
	else
		echo "${FLUTTER_RELEASE_SHA256} ${FLUTTER_BUILD_ARTIFACT_FILE}" | sha256sum -c -
		FLUTTER_RELEASE_SHA256_CODE=$?
	fi
	if [ $FLUTTER_RELEASE_SHA256_CODE -ne 0 ]; then
		echo "${FLUTTER_RELEASE_SHA256} ${FLUTTER_BUILD_ARTIFACT_FILE}: FAILED"
		echo "::error::Checksum verification failed! Please check passed arguments."
		exit 1
	fi

	# Prepare runner tool cache
	mkdir -p "${FLUTTER_RUNNER_TOOL_CACHE}"

	# Extracting installation archive
	echo -n "Extracting Flutter SDK archive..."
	if [[ $FLUTTER_OS == linux ]]
	then
		tar -C "${FLUTTER_RUNNER_TOOL_CACHE}" -xf ${FLUTTER_BUILD_ARTIFACT_FILE} >/dev/null
		EXTRACT_ARCHIVE_CODE=$?
	elif command -v unzip >/dev/null 2>&1
	then
		unzip ${FLUTTER_BUILD_ARTIFACT_FILE} -d "${FLUTTER_RUNNER_TOOL_CACHE}" >/dev/null
		EXTRACT_ARCHIVE_CODE=$?
	elif [[ $FLUTTER_OS == "windows" ]]
	then
		# Git for Windows no longer ships unzip; use Windows' built-in tar.exe (bsdtar),
		# since Git Bash's tar is GNU tar and cannot extract zip archives.
		"$(cygpath --sysdir)/tar.exe" -xf "$(cygpath -w "${FLUTTER_BUILD_ARTIFACT_FILE}")" -C "$(cygpath -w "${FLUTTER_RUNNER_TOOL_CACHE}")" >/dev/null
		EXTRACT_ARCHIVE_CODE=$?
	else
		echo ""
		echo "::error::unzip not found. Unable to extract Flutter SDK archive."
		exit 1
	fi
	if [ $EXTRACT_ARCHIVE_CODE -eq 0 ]; then
		echo ": OK"
	else
		echo -e "::error::Failed to extract Flutter SDK archive."
		exit 1
	fi
else
	echo "Flutter SDK version restored from cache: ${FLUTTER_VERSION} (${FLUTTER_CHANNEL}) on \"${FLUTTER_OS}_${FLUTTER_ARCH}\""
fi

# Configure pub to use a fixed location.
echo "PUB_CACHE=${FLUTTER_PUB_CACHE}" >> $GITHUB_ENV
mkdir -p $FLUTTER_PUB_CACHE

# Update paths.
echo "${FLUTTER_PUB_CACHE}/bin" >> $GITHUB_PATH
echo "${FLUTTER_RUNNER_TOOL_CACHE}/flutter/bin" >> $GITHUB_PATH

# Invoke Flutter SDK to suppress the analytics.
${FLUTTER_RUNNER_TOOL_CACHE}/flutter/bin/flutter --version --suppress-analytics 2>&1 >/dev/null

# Disable Google Analytics and CLI animations
${FLUTTER_RUNNER_TOOL_CACHE}/flutter/bin/flutter config --no-analytics 2>&1 >/dev/null
${FLUTTER_RUNNER_TOOL_CACHE}/flutter/bin/flutter config --no-cli-animations 2>&1 >/dev/null

# Report success, and print version.
echo "Succesfully installed Flutter SDK:"
echo "------------------------------------------------------------------------------"
${FLUTTER_RUNNER_TOOL_CACHE}/flutter/bin/dart --version
${FLUTTER_RUNNER_TOOL_CACHE}/flutter/bin/flutter --version
