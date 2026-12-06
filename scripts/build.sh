#!/bin/sh
# Build ggml once, then llama.cpp and whisper.cpp against that shared ggml.
# Backends are built as loadable modules (GGML_BACKEND_DL) so a single build
# picks CPU variant / CUDA / Vulkan at runtime depending on the host.
#
# Environment:
#   SRC                 directory containing ggml/, llama.cpp/, whisper.cpp/ (default /src)
#   PREFIX              install prefix (default /opt/ggml)
#   GGML_CUDA           ON|OFF (default ON)
#   GGML_VULKAN         ON|OFF (default ON)
#   CUDA_ARCHITECTURES  CMAKE_CUDA_ARCHITECTURES; empty uses ggml's default list
#   JOBS                parallel build jobs (default nproc)
set -eu

SRC="${SRC:-/src}"
PREFIX="${PREFIX:-/opt/ggml}"
BUILD="${BUILD:-/tmp/build}"
GGML_CUDA="${GGML_CUDA:-ON}"
GGML_VULKAN="${GGML_VULKAN:-ON}"
CUDA_ARCHITECTURES="${CUDA_ARCHITECTURES:-}"
JOBS="${JOBS:-$(nproc)}"

COMMON="-G Ninja
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_INSTALL_PREFIX=${PREFIX}
  -DCMAKE_INSTALL_LIBDIR=lib
  -DCMAKE_INSTALL_RPATH=${PREFIX}/lib
  -DCMAKE_PREFIX_PATH=${PREFIX}
  -DBUILD_SHARED_LIBS=ON"

CUDA_ARCH_FLAG=""
[ -n "${CUDA_ARCHITECTURES}" ] && CUDA_ARCH_FLAG="-DCMAKE_CUDA_ARCHITECTURES=${CUDA_ARCHITECTURES}"

echo ">>> ggml (CUDA=${GGML_CUDA} VULKAN=${GGML_VULKAN} CUDA_ARCHITECTURES=${CUDA_ARCHITECTURES:-default})"
# shellcheck disable=SC2086
cmake -S "${SRC}/ggml" -B "${BUILD}/ggml" ${COMMON} ${CUDA_ARCH_FLAG} \
  -DGGML_NATIVE=OFF \
  -DGGML_BACKEND_DL=ON \
  -DGGML_BACKEND_DIR="${PREFIX}/lib/ggml" \
  -DGGML_CPU_ALL_VARIANTS=ON \
  -DGGML_CUDA="${GGML_CUDA}" \
  -DGGML_VULKAN="${GGML_VULKAN}" \
  -DGGML_BUILD_TESTS=OFF \
  -DGGML_BUILD_EXAMPLES=OFF
cmake --build "${BUILD}/ggml" -j "${JOBS}"
cmake --install "${BUILD}/ggml"

echo ">>> llama.cpp"
# shellcheck disable=SC2086
cmake -S "${SRC}/llama.cpp" -B "${BUILD}/llama.cpp" ${COMMON} \
  -DLLAMA_USE_SYSTEM_GGML=ON \
  -DLLAMA_BUILD_TESTS=OFF \
  -DLLAMA_BUILD_EXAMPLES=OFF \
  -DLLAMA_BUILD_TOOLS=ON \
  -DLLAMA_BUILD_SERVER=ON \
  -DLLAMA_OPENSSL=ON
cmake --build "${BUILD}/llama.cpp" -j "${JOBS}"
cmake --install "${BUILD}/llama.cpp"

echo ">>> whisper.cpp"
# shellcheck disable=SC2086
cmake -S "${SRC}/whisper.cpp" -B "${BUILD}/whisper.cpp" ${COMMON} \
  -DWHISPER_USE_SYSTEM_GGML=ON \
  -DWHISPER_BUILD_TESTS=OFF \
  -DWHISPER_BUILD_EXAMPLES=ON \
  -DWHISPER_BUILD_SERVER=ON
cmake --build "${BUILD}/whisper.cpp" -j "${JOBS}"
cmake --install "${BUILD}/whisper.cpp"

rm -rf "${BUILD}"
echo ">>> installed to ${PREFIX}"
ls -la "${PREFIX}/bin" "${PREFIX}/lib" "${PREFIX}/lib/ggml"
