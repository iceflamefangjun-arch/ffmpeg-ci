SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
cd "${SCRIPT_DIR}" || exit 1
source "${SCRIPT_DIR}/../env_config.sh"

VERSION="1.5.5"
DAV1D_REPO_URL="${DAV1D_REPO_URL:-https://code.videolan.org/videolan/dav1d.git}"

CURRENTPATH="${SCRIPT_DIR}"

set_target_archs "${2:-all}"

# The CRT flag comes from OPTIMIZE, so meson is told not to add its own (b_vscrt=none).
OPTIMIZE="-fmerge-all-constants /bigobj /utf-8"

if [ $# -lt 1 ]; then echo "Usage: $0 [debug|release|static]" >&2; exit 1; fi
case $1 in
  debug)
      BUILD="debug"
      OPTIMIZE="/Od /MDd /D_DEBUG ${OPTIMIZE}"
      ;;
  release)
      BUILD="release"
      OPTIMIZE="/O2 /MD /DNDEBUG ${OPTIMIZE} /GF /Gy /Gw"
      ;;
  static)
      BUILD="static"
      # No thin LTO for dependencies, same as the other static dependency builds.
      OPTIMIZE="/O2 /MT /DNDEBUG ${OPTIMIZE}"
      ;;
  *)
      echo "Only support [debug|release|static]" >&2; exit 1
      ;;
esac

command -v meson >/dev/null 2>&1 || { echo "meson not found in PATH." >&2; exit 1; }
command -v ninja >/dev/null 2>&1 || { echo "ninja not found in PATH." >&2; exit 1; }

# Meson's clang-cl and llvm-lib command lines use switches that env_config.sh does not
# protect (it covers the configure/CMake set), and MSYS2 would rewrite them into paths.
# /c also matches /c/... paths: the clang-cl wrapper converts those itself, and llvm-lib
# only gets relative paths.
if [ "${BUILD_HOST}" = "msys2" ]; then
    export MSYS2_ARG_CONV_EXCL="/c;/showIncludes;/EP;/link;/largeaddressaware;/NOLOGO${MSYS2_ARG_CONV_EXCL:+;${MSYS2_ARG_CONV_EXCL}}"
fi

############################################################################################
if [ ! -e "${DEPENDSPATH}/dav1d" ]; then
    echo "Downloading dav1d"
    pushd "${DEPENDSPATH}" || exit
    git clone "${DAV1D_REPO_URL}" dav1d || exit
    popd
fi
pushd "${DEPENDSPATH}/dav1d" || exit
git fetch --tags || true
git reset --hard && git checkout "${VERSION}" || exit
popd
############################################################################################

for ((i=0; i<${#archs[@]}; i++))
do
    OUTPUT="output/${BUILD}/${archs[i]}"
    WSLPREFIX="${CURRENTPATH}/${OUTPUT}"
    rm -rf "${WSLPREFIX}" && mkdir -p "${WSLPREFIX}" || exit

    WSLBUILD="${DEPENDSPATH}/dav1d-build/${BUILD}/${archs[i]}"
    rm -rf "${WSLBUILD}" && mkdir -p "${WSLBUILD}" || exit

    echo "Target:" ${archs[i]}

    export ARCH=${archs[i]}
    export PATH="${DEPENDSPATH}/bin:${TOOLCHAIN}/bin:${PATH}"

    set_msvc_arch_env "${archs[i]}"
    echo "INCLUDE:$INCLUDE"
    echo "LIB:$LIB"

    case ${ARCH} in
      x86)
          target_flag="--target=i686-pc-windows-msvc"
          cpu_family="x86"
          cpu="i686"
          arch_cflags="-m32 -msse3"
          ;;
      x64)
          target_flag="--target=x86_64-pc-windows-msvc"
          cpu_family="x86_64"
          cpu="x86_64"
          arch_cflags="-m64 -msse3"
          ;;
      arm64)
          target_flag="--target=aarch64-pc-windows-msvc"
          cpu_family="aarch64"
          cpu="aarch64"
          arch_cflags=
          ;;
    esac

    c_args=
    for flag in ${OPTIMIZE} ${arch_cflags}; do
        c_args="${c_args}${c_args:+, }'${flag}'"
    done

    cross_file="${WSLBUILD}/cross.ini"
    cat > "${cross_file}" <<EOF
[binaries]
c = ['${CLANG_CL_TOOL}', '${target_flag}']
c_ld = '${LLD_LINK_TOOL}'
ar = '${LLVM_LIB_TOOL}'
strip = '${LLVM_STRIP_TOOL}'
nasm = 'nasm'
pkg-config = 'pkg-config'

[host_machine]
system = 'windows'
cpu_family = '${cpu_family}'
cpu = '${cpu}'
endian = 'little'

[built-in options]
c_args = [${c_args}]
EOF
    cat "${cross_file}"

    meson setup "${WSLBUILD}" "${DEPENDSPATH}/dav1d" \
        --cross-file "${cross_file}" \
        --prefix "${WSLPREFIX}" \
        --libdir lib \
        --buildtype plain \
        --default-library static \
        -Db_vscrt=none \
        -Denable_tools=false \
        -Denable_tests=false \
        -Denable_docs=false || exit

    ninja -C "${WSLBUILD}" -v && ninja -C "${WSLBUILD}" install || exit

    # meson names static libraries libdav1d.a; FFmpeg's MSVC link line turns -ldav1d into dav1d.lib.
    mv -f "${WSLPREFIX}/lib/libdav1d.a" "${WSLPREFIX}/lib/dav1d.lib" || exit
    sed -i -e 's|^prefix=.*|prefix=${pcfiledir}/../..|' "${WSLPREFIX}/lib/pkgconfig/dav1d.pc" || exit
done

ls -l ${CURRENTPATH}/output/*/*/lib/*.lib
