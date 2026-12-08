#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
cd "${SCRIPT_DIR}" || exit 1
source "${SCRIPT_DIR}/../env_config.sh"

# AMF SDK headers for the h264_amf encoder (FFmpeg 7.1.1 needs >= 1.4.33),
# pinned to the release's header-only archive.  The runtime ships with the AMD
# driver, so nothing is linked.  Headers do not depend on the build type or
# architecture, so the arguments are ignored.
VERSION="1.4.35"
SHA256="2f24a97b08a7825168c75f852f4da9ad7065545d5707d240623d367d38184985"
CURRENTPATH="${SCRIPT_DIR}"
ARCHIVE="${DEPENDSPATH}/AMF-headers-v${VERSION}.tar.gz"
PREFIX="${CURRENTPATH}/output"

if [ ! -f "${ARCHIVE}" ]; then
    echo "Downloading AMF headers ${VERSION}"
    mkdir -p "${DEPENDSPATH}" || exit
    curl -fsSL -o "${ARCHIVE}.tmp" \
        "https://github.com/GPUOpen-LibrariesAndSDKs/AMF/releases/download/v${VERSION}/AMF-headers-v${VERSION}.tar.gz" || exit
    mv -f "${ARCHIVE}.tmp" "${ARCHIVE}" || exit
fi

archive_sha256="$(sha256sum "${ARCHIVE}" | cut -d ' ' -f 1)" || exit
if [ "${archive_sha256}" != "${SHA256}" ]; then
    echo "AMF headers checksum mismatch: expected ${SHA256}, got ${archive_sha256}" >&2
    rm -f "${ARCHIVE}"
    exit 1
fi

rm -rf "${PREFIX}"
mkdir -p "${PREFIX}/include" || exit
tar -xzf "${ARCHIVE}" -C "${PREFIX}/include" --strip-components=1 || exit

if [ ! -f "${PREFIX}/include/AMF/core/Version.h" ]; then
    echo "AMF headers missing after extraction: ${PREFIX}/include/AMF/core/Version.h" >&2
    exit 1
fi

echo "AMF headers ready: ${PREFIX}"
