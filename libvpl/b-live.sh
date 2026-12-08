#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
cd "${SCRIPT_DIR}" || exit 1
source "${SCRIPT_DIR}/../env_config.sh"

# Intel VPL dispatcher for the QSV encoders, pinned to the release tag's
# commit.  It loads the oneVPL runtime (Arc, Core Ultra and other recent GPUs)
# as well as the legacy Media SDK runtime, which the libmfx dispatcher cannot.
VERSION="2.15.0"
COMMIT="c45b5d786bf7cdabbe49ff1bab78693ad78feb78"
CURRENTPATH="${SCRIPT_DIR}"
SRC_DIR="${DEPENDSPATH}/libvpl-${VERSION}"
TARGET_ARCH=${2:-x64}

case "${TARGET_ARCH}" in
  x86|Win32|win32) TARGET_ARCH="x86" ;;
  x64|amd64|AMD64) TARGET_ARCH="x64" ;;
  *)
    echo "libvpl live build only supports x86 or x64, got: ${TARGET_ARCH}" >&2
    exit 1
    ;;
esac

set_target_archs "${TARGET_ARCH}"

OPTIMIZE="-fmerge-all-constants /Zc:sizedDealloc- /Zc:twoPhase /bigobj /utf-8"

if [ $# -lt 1 ]; then echo "Usage: $0 [debug|release|static] [x86|x64]" >&2; exit 1; fi
case $1 in
  debug)
      BUILD="debug"
      OPTIMIZE="/Od /MDd /D_DEBUG ${OPTIMIZE}"
      CMAKE_BUILD_TYPE="Debug"
      ;;
  release)
      BUILD="release"
      OPTIMIZE="/O2 /MD /DNDEBUG ${OPTIMIZE} /GF /Gy /Gw"
      CMAKE_BUILD_TYPE="Release"
      ;;
  static)
      BUILD="static"
      OPTIMIZE="/O2 /MT /DNDEBUG ${OPTIMIZE} /GF /Gy /Gw"
      CMAKE_BUILD_TYPE="Release"
      ;;
  *)
      echo "Only support [debug|release|static]" >&2; exit 1
      ;;
esac

if [ ! -e "${SRC_DIR}" ]; then
    echo "Downloading libvpl ${VERSION}"
    git clone --depth=1 --branch "v${VERSION}" https://github.com/intel/libvpl.git "${SRC_DIR}" || exit
fi

src_commit="$(git -C "${SRC_DIR}" -c safe.directory="${SRC_DIR}" rev-parse HEAD)" || exit
if [ "${src_commit}" != "${COMMIT}" ]; then
    echo "libvpl commit mismatch: expected ${COMMIT}, got ${src_commit}" >&2
    exit 1
fi

for ((i=0; i<${#archs[@]}; i++))
do
    OUTPUT="output/live/${BUILD}/${archs[i]}"
    WSLPREFIX="${CURRENTPATH}/${OUTPUT}"
    rm -rf "${WSLPREFIX}" && mkdir -p "${WSLPREFIX}" || exit

    WSLBUILD="${DEPENDSPATH}/libvpl-build/${BUILD}/${archs[i]}"
    rm -rf "${WSLBUILD}" && mkdir -p "${WSLBUILD}" || exit
    pushd "${WSLBUILD}" || exit

    export ARCH=${archs[i]}
    export PATH="${DEPENDSPATH}/bin:${TOOLCHAIN}/bin:${PATH}"

    export AR="${LLVM_LIB_TOOL}"
    export NM="${LLVM_NM_TOOL}"
    export MT="${LLVM_MT_TOOL}"
    export CC="${CLANG_CL_TOOL}"
    export CXX="${CLANG_CL_TOOL}"
    export LD="${LLD_LINK_TOOL}"
    export RANLIB="${LLVM_RANLIB_TOOL}"
    export STRIP="${LLVM_STRIP_TOOL}"

    set_msvc_arch_env "${archs[i]}"

    case ${ARCH} in
      x86)
          msvc_arch_cflags="--target=i686-pc-windows-msvc -m32 -msse3"
          ;;
      x64)
          msvc_arch_cflags="--target=x86_64-pc-windows-msvc -m64 -msse3"
          ;;
    esac

    export CFLAGS="${OPTIMIZE} ${msvc_arch_cflags} -fuse-ld=lld -fms-compatibility"
    export CXXFLAGS="${CFLAGS} /EHsc"

    # The runtime library (/MT, /MD or /MDd) comes from CFLAGS, so CMake must
    # not add its own: hence the empty CMAKE_MSVC_RUNTIME_LIBRARY and the
    # replaced Release flags.  INSTALL_LIB only installs the shared dispatcher
    # DLL and the MSVC runtime DLLs via InstallRequiredSystemLibraries, whose
    # VS_<n>_DIR host queries fail under MSYS2's CMake; the static library,
    # headers and vpl.pc are installed by INSTALL_DEV.
    run_cmake_configure "-DCMAKE_INSTALL_PREFIX=${WSLPREFIX}" \
          "-DCMAKE_BUILD_TYPE=${CMAKE_BUILD_TYPE}" "-DCMAKE_INSTALL_LIBDIR=lib" \
          "-DCMAKE_SYSTEM_NAME=Windows" "-DCMAKE_MSVC_RUNTIME_LIBRARY=" \
          "-DCMAKE_AR=$(cmake_tool_path "${AR}")" \
          "-DCMAKE_NM=$(cmake_tool_path "${NM}")" \
          "-DCMAKE_MT=$(cmake_tool_path "${MT}")" \
          "-DCMAKE_RC_COMPILER=$(cmake_tool_path "${RC}")" \
          "-DCMAKE_LINKER=$(cmake_tool_path "${LD}")" \
          "-DCMAKE_C_COMPILER=$(cmake_tool_path "${CC}")" \
          "-DCMAKE_CXX_COMPILER=$(cmake_tool_path "${CXX}")" \
          "-DCMAKE_C_FLAGS_RELEASE=/Ob2" "-DCMAKE_CXX_FLAGS_RELEASE=/Ob2" \
          "-DBUILD_SHARED_LIBS=OFF" "-DBUILD_TESTS=OFF" "-DINSTALL_LIB=OFF" \
          "-DBUILD_EXAMPLES=OFF" "-DINSTALL_EXAMPLES=OFF" \
          "-DCMAKE_VERBOSE_MAKEFILE=ON" "${SRC_DIR}" || exit

    run_cmake_build_install || exit
    popd || exit

    # Debug builds are named vpld.lib, but vpl.pc always links -lvpl.
    if [ -f "${WSLPREFIX}/lib/vpld.lib" ] && [ ! -f "${WSLPREFIX}/lib/vpl.lib" ]; then
        cp -f "${WSLPREFIX}/lib/vpld.lib" "${WSLPREFIX}/lib/vpl.lib" || exit
    fi

    # vpl.pc lists no system libraries for MSVC; the static dispatcher reads the
    # registry (advapi32), and the libmfx build linked ole32 as well.
    vpl_pc_file="${WSLPREFIX}/lib/pkgconfig/vpl.pc"
    if [ ! -f "${WSLPREFIX}/lib/vpl.lib" ] || [ ! -f "${vpl_pc_file}" ] ||
       [ ! -f "${WSLPREFIX}/include/vpl/mfxdispatcher.h" ]; then
        echo "libvpl output missing under ${WSLPREFIX}" >&2
        exit 1
    fi
    sed -i -e 's|^Libs:.*|Libs: -L${libdir} -lvpl -ladvapi32 -lole32|' "${vpl_pc_file}" || exit
done

ls -l "${CURRENTPATH}/output/live/${BUILD}/"*/lib/vpl.lib
