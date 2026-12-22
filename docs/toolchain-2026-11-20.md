# The toolchain as it was on the build server (20 November 2026)

Written down by `ruffle-ps5-title/tools/repo-audit.sh` on the server that built Ruffle5 1.000.040,
so that the same toolchain can be put together again elsewhere. The audit names neither the server
nor its account; nothing here does.

## The machine

Ubuntu 22.04.4 LTS, x86_64, glibc 2.35, no root. A shared machine with 48 cores: builds run at 4
jobs at the lowest priority. git 2.34.1, Python 3.10.12, cmake 3.22.1, meson 1.12.1 and ninja
1.13.2 (both under `~/.local`), GNU Make 4.3, gcc 11.4.0, zip 3.0. Chrome 126 for `crayon-probe`.

## Rust

| | |
|---|---|
| rustup | 1.29.1 |
| toolchain | `nightly`: rustc 1.101.0-nightly (07e526db9 2026-10-19), cargo 1.101.0-nightly (3960fa69b 2026-10-12), with `rust-src` |
| to get it again | `rustup toolchain install nightly-2026-10-20 --component rust-src`; `rustc -Vv` must then show commit 07e526db9 |
| std | built from source for the console's target; the one cast in `std/src/sys/fs/unix.rs` (`d_fileno as u64`) is put in by the build scripts |

## LLVM, the SDK, RADV

| what | where | which |
|---|---|---|
| LLVM | `~/llvm18` | 18.1.8 (llvm-project's release tarball) |
| the SDK | `PS5_Vulkan/.deps/native/ps5-payload-sdk` | upstream v0.42 with PS5_Vulkan's platform layer over it; `prospero-clang` is clang 18.1.8; 50 files in `target/lib`; `libps5platform.a` 371,420 bytes, sha256 starting e3562dc998daafe0 |
| the RADV archive | `PS5_Vulkan/.deps/native/radv-release/lib/libvulkan_radeon.ps5.a` | 272,881,522 bytes, sha256 8bda5233652e55874be2223d8edd6628b89a4a2f82f2f1ec5f2429c9bd95f0dd, from Mesa at 1ba9874f |

## The repositories it was built from, at these commits

| repository | commit | of |
|---|---|---|
| mihawk-99/PS5_Vulkan | f410e67a0241b3e8edcdbcd2a9b285dfc4a412ed | 2026-10-12 |
| mihawk-99/PS5_Mesa | 1ba9874f478657ccf6da72ce55f0260164cc0bd0 | 2026-10-12 |
| mihawk-99/PS5_PayloadSDK | b5efad528e0ac1b8289f39d72a0e890ff68ff0a6 | 2026-10-04 |
| KhronosGroup/SPIRV-LLVM-Translator | 0a0ed3f735cd7a7f14c69b21d90679c6ac380eed | 2025-01-27 |
| KhronosGroup/SPIRV-Tools | 7f2d9ee926f98fc77a3ed1e1e0f113b8c9c49458 | v2025.4 |
| KhronosGroup/glslang | a57276bf558f5cf94d3a9854ebdf5a2236849a5a | 16.0.0 |
| KhronosGroup/SPIRV-Headers | 1c6bb2743599e6eb6f37b2969acc0aef812e32e3 | 2023-12-06 |

Nothing was changed by hand in any of them: the only differences from those commits are the
executable bits `build-radv-server.sh` sets on the repositories' scripts. From its v15 that script
puts a fresh clone of PS5_Vulkan and of PS5_PayloadSDK at the commits above (Mesa was pinned
already). On 20 November 2026 all three commits could be fetched from GitHub, and PS5_PayloadSDK's
newest commit was already a later one (17 November).

## What the title's build fetches

| | |
|---|---|
| wgpu | v30.0.1, with `tools/wgpu-hal-ps5-surface.patch` |
| DirPlayer | b9b9466628721d810a0bd5fde8e3228ab04b73ed, with `tools/dirplayer-native.patch` |
| Ruffle | be342ba07b48f3045a16659bdda5bd654ba064fe, with `tools/ruffle-dirplayer.patch` |
| crates | `ruffle-ps5-title/Cargo.lock`: 517 packages, 478 of them from crates.io; sha256 b7318c89003983293c48825c0ef51c9e7766685248589c2cd72714d460476338 |

## How long, how large

The title's own crate compiled in 2 min 28 s (1.000.040, the rest already built); a build that
also compiled DirPlayer and Ruffle's changed crates took 8 min 24 s (1.000.038). Linked: 151 MB;
`eboot.bin`: 67 MB.

On disk: the title's folder 6.4 GB (nearly all of it `target/`), the three repositories and
their build 3.6 GB, `~/llvm18` 7.1 GB, `~/.cargo` 1.5 GB, `~/.rustup` 689 MB.

## On a fresh server, in this order

1. `ruffle-ps5-m1/build.sh --get-rust` (rustup, the nightly, `rust-src`).
2. `ruffle-ps5-title/build-radv-server.sh` (LLVM 18, the three repositories at the commits above,
   the SDK with its platform layer, the RADV archive; it writes `~/.ruffle-radv-env`).
3. `ruffle-ps5-title/build-title.sh --ruffle --bg`.

Not checked: that these steps, run on a new machine today, give an archive with the checksum
above. They are the steps that were run; the commits and versions are the ones that were there.
