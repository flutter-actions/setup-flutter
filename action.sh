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
if [ ! -f "$FLUTTER_RELEASE_MANIFEST_FILE" ]; then
	echo -e "::error::Failed to parse Flutter SDK release manifest."
	exit 1
fi

# Automatically determine the latest Flutter SDK version via the release manifest
if [[ $FLUTTER_VERSION == "latest" ]]; then
	echo "You have selected to install the latest Flutter SDK (${FLUTTER_CHANNEL}) channel on \"${FLUTTER_OS}_${FLUTTER_ARCH}\"."
	echo "Attempting to determine the latest Flutter SDK version..."

	# Determine the latest Flutter SDK version
	__HASH=$(jq -r ".current_release.${FLUTTER_CHANNEL}" "$FLUTTER_RELEASE_MANIFEST_FILE")
	__QUERY="select(.hash == \"${__HASH}\" and .dart_sdk_arch == \"${FLUTTER_ARCH}\")"

	# Find the version with matching current release hash and architecture
	# If no matching version is found, try to find the version with matching channel and architecture instead
	FLUTTER_VERSION=$(jq -r ".releases | map(${__QUERY}) | .[0].version" "$FLUTTER_RELEASE_MANIFEST_FILE")
	if [ -z "$FLUTTER_VERSION" ] || [ "$FLUTTER_VERSION" == "null" ]; then

		# This is the last ditch effort to find a matching version
		# Some architectures may not have a matching version in the current release
		# I guess well-played Flutter team, well-played...

		echo "::warning::No matching version found for the current release hash and architecture. (hash = ${__HASH})"
		echo "::warning::Attempting to find the latest version with matching channel and architecture instead..."
		__QUERY="select(.channel == \"${FLUTTER_CHANNEL}\" and .dart_sdk_arch == \"${FLUTTER_ARCH}\")"
		FLUTTER_VERSION=$(jq -r ".releases | map(${__QUERY}) | .[0].version" "$FLUTTER_RELEASE_MANIFEST_FILE")

		if [ -z "$FLUTTER_VERSION" ] || [ "$FLUTTER_VERSION" == "null" ]; then
			echo -e "::error::Failed to determine the latest Flutter SDK version."
			exit 1
		fi
	fi
	echo "Found the latest Flutter SDK version: ${FLUTTER_VERSION}"
fi

# Strip 'v' prefix from the version
if [[ $FLUTTER_VERSION == v* ]]
then
	FLUTTER_VERSION=$(echo $FLUTTER_VERSION | sed 's/^v//')
fi

# Fix Flutter SDK version for Apple Silicon
FLUTTER_BUILD_OS=$FLUTTER_OS
if [[ $FLUTTER_OS == "macos" && $FLUTTER_ARCH == "arm64" ]]; then
	if [[ $FLUTTER_VERSION < 3.* ]]; then
		echo -e "::error::Flutter SDK version \"${FLUTTER_VERSION}\" is not supported on Apple Silicon. Please use version 3.0.0 or higher."
		exit 1
	fi

	FLUTTER_BUILD_OS="macos_arm64"
	echo "Apple Silicon detected, using \"${FLUTTER_BUILD_OS}\" build!"
fi

# OS archive file extension
EXT="zip"
if [[ $FLUTTER_OS == "linux" ]]
then
	EXT="tar.xz"
fi

# Construct Flutter SDK build artifact URL
#   ---------- Linux ----------
#   /stable    /linux/     flutter_linux_2.10.2-stable.tar.xz
#   /beta      /linux/     flutter_linux_3.1.0-9.0.pre-beta.tar.xz
#   ---------- macOS ----------
#   /stable    /macos/     flutter_macos_3.0.2-stable.zip
#   /stable    /macos/     flutter_macos_arm64_3.0.2-stable.zip
#   /beta      /macos/     flutter_macos_arm64_3.1.0-9.0.pre-beta.zip
#   /beta      /macos/     flutter_macos_3.1.0-9.0.pre-beta.zip
#   ---------- Windows ----------
#   /stable    /windows/   flutter_windows_3.0.2-stable.zip
#   /beta      /windows/   flutter_windows_3.1.0-9.0.pre-beta.zip
FLUTTER_BUILD_ARTIFACT_ID="flutter_${FLUTTER_BUILD_OS}_${FLUTTER_VERSION}-${FLUTTER_CHANNEL}.${EXT}"
FLUTTER_BUILD_ARTIFACT_URL="${FLUTTER_RELEASE_URL}/${FLUTTER_CHANNEL}/${FLUTTER_OS}/${FLUTTER_BUILD_ARTIFACT_ID}"

# Flutter runner tool cache and pub cache
# Thanks to @alijvhr for providing a fix, https://github.com/flutter-actions/setup-flutter/pull/11
FLUTTER_RUNNER_TOOL_CACHE="${RUNNER_TOOL_CACHE}/flutter/${FLUTTER_VERSION}/${FLUTTER_CHANNEL}"
FLUTTER_PUB_CACHE="${RUNNER_TEMP}/flutter/pub-cache"

# Check if Flutter SDK already exists, otherwise download and install
if [ ! -d "${FLUTTER_RUNNER_TOOL_CACHE}" ]; then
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
	__QUERY="select(.version == \"${FLUTTER_VERSION}\" and .channel == \"${FLUTTER_CHANNEL}\" and .dart_sdk_arch == \"${FLUTTER_ARCH}\")"
	FLUTTER_RELEASE_SHA256=$(jq -r ".releases | map(${__QUERY}) | .[0].sha256" "$FLUTTER_RELEASE_MANIFEST_FILE")
	if [[ -n "${FLUTTER_RELEASE_SHA256}" ]]; then
		FLUTTER_RELEASE_SHA256_CODE=0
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
