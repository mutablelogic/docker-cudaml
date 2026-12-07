# docker-cudaml

Docker images with [ggml](https://github.com/ggml-org/ggml),
[llama.cpp](https://github.com/ggml-org/llama.cpp) and
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) compiled against a single shared ggml,
for Linux amd64, arm64 and NVIDIA Jetson. llama.cpp includes libmtmd, for multimodal input and
text-to-speech.

ggml is built with dynamically loaded backends (`GGML_BACKEND_DL`), so one image picks the best
backend at runtime: the CPU variant that matches the host (AVX2, AVX-512, ARM dotprod, SVE, ...),
CUDA when an NVIDIA GPU is present, and Vulkan for other GPUs.

## Images

| Image | Platforms | Base | Backends |
|-------|-----------|------|----------|
| `ghcr.io/mutablelogic/ml-rt:<version>` | linux/amd64, linux/arm64 | Ubuntu 24.04, CUDA 12.9 | CPU, CUDA, Vulkan |
| `ghcr.io/mutablelogic/ml-dev:<version>` | linux/amd64, linux/arm64 | Ubuntu 24.04, CUDA 12.9 | CPU, CUDA, Vulkan |
| `ghcr.io/mutablelogic/ml-rt:<version>-jetson` | linux/arm64 | Ubuntu 24.04, CUDA 12.6 (JetPack 6) | CPU, CUDA |
| `ghcr.io/mutablelogic/ml-dev:<version>-jetson` | linux/arm64 | Ubuntu 24.04, CUDA 12.6 (JetPack 6) | CPU, CUDA |

- **`ml-rt`** contains the shared libraries and tools (`llama-server`, `llama-cli`, `whisper-cli`,
  `whisper-server`, ...) in `/opt/ggml`.
- **`ml-dev`** adds the compiler toolchain, CUDA toolkit, headers and pkg-config files
  (`PKG_CONFIG_PATH=/opt/ggml/lib/pkgconfig`), for building your own software on top.

The amd64 image has CUDA device code for Turing to consumer Blackwell (sm_75, 80, 86, 89, 90, 120),
which runs on NVIDIA drivers 525 and newer. Other GPUs JIT-compile PTX on first use and need
driver 575 or newer. The arm64 image targets server-class GPUs
(Grace Hopper, Grace Blackwell, DGX Spark); Jetson devices need the `-jetson` image.

## Running

NVIDIA GPU (requires the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)):

```bash
docker run --rm --gpus all ghcr.io/mutablelogic/ml-rt:<version> llama-cli --list-devices
```

Jetson (JetPack 6):

```bash
docker run --rm --runtime nvidia ghcr.io/mutablelogic/ml-rt:<version>-jetson llama-cli --list-devices
```

Vulkan on AMD or Intel GPUs (Mesa drivers are included in the image):

```bash
docker run --rm --device /dev/dri ghcr.io/mutablelogic/ml-rt:<version> llama-cli --list-devices
```

Serving a model:

```bash
docker run --rm --gpus all -p 8080:8080 -v $HOME/models:/models \
  ghcr.io/mutablelogic/ml-rt:<version> \
  llama-server -m /models/model.gguf --host 0.0.0.0 --port 8080
```

## Building

Upstream versions are pinned at the top of the [Makefile](Makefile). The ggml version must match
the ggml that llama.cpp was synced to (`scripts/sync-ggml.last` in llama.cpp).

```bash
make docker                       # dev + runtime images for this machine's architecture
make docker PLATFORM=jetson       # Jetson images (on an arm64 host)
make docker CUDA_ARCHITECTURES=89 # faster local build for a single GPU architecture
make test DOCKER_RUN_FLAGS="--gpus all"
```

### Without Docker

The same Makefile builds the libraries on the host (Linux or macOS), for example from a
submodule of this repository. It needs CMake, git, pkg-config and a C++ compiler.

```bash
make ggml whisper PREFIX=$HOME/.local   # or: make ggml llama whisper
make install PREFIX=$HOME/.local
pkg-config --cflags --libs whisper      # with PKG_CONFIG_PATH=$HOME/.local/lib/pkgconfig
```

- `make install` puts headers, shared libraries, CMake package files and pkg-config files under
  `PREFIX` (default `/opt/ggml`): `ggml`, `llama`, `mtmd`, `llama-common` and `whisper`.
- llama.cpp's `common` headers go in `include/llama-common`, for code that uses its chat
  templates or sampling helpers.
- Build and install with the same `PREFIX`. `DESTDIR` stages the install elsewhere.
- Sources are cloned at the pinned versions into `build/src`; `make clean` removes `build/`.
- Linux: CUDA is built if `nvcc` is found, Vulkan if `glslc` and the Vulkan headers are, with
  backends loaded at runtime and every CPU variant. macOS: Metal and the native CPU.
- Override with `GGML_CUDA`, `GGML_VULKAN`, `GGML_METAL`, `GGML_NATIVE`, `GGML_BACKEND_DL`,
  `CUDA_ARCHITECTURES` or `CPU_ARM_ARCH` (each `ON`/`OFF` except the last two).
- CUDA architectures default to ggml's own list; the images use the list described above.
- Programs linking the libraries need `PREFIX/lib` on their library path (an rpath, or
  `ldconfig` on Linux). On macOS the libraries' install names already point there.

The Docker images are built with these targets too.

The GitHub Actions workflow builds each architecture on a native runner. On pull requests it
only builds; on a release (or manual run) it pushes the images and creates the multi-arch
manifests.
