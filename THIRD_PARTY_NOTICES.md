# Third-Party Notices

This repository contains no third-party source code. When you build the app, Swift Package Manager downloads the component below and links it into the app. If you distribute a built app, you must include the notices that apply to it.

| Component | Version | License | How it is used |
|---|---|---|---|
| [stasel/WebRTC](https://github.com/stasel/WebRTC) | 159.0.0 | BSD 3-Clause | Swift package that distributes the prebuilt framework |
| [WebRTC](https://webrtc.googlesource.com/src/) | M159 (`WebRTC-M159.xcframework`) | BSD 3-Clause | The framework itself, in the binary above |

`Package.resolved` is not committed. The project requires `159.0.0` up to, but not including, `160.0.0`.

Apple system frameworks (SwiftUI, SwiftData, AVFoundation, and others) are part of the operating system and are not redistributed.

## Libraries inside the WebRTC binary

The WebRTC binary is statically linked with other open source libraries. The package does not ship a list of them. The libraries below were identified from text embedded in the M159 binary, so this list may be incomplete. Their versions are the ones pinned by WebRTC M159 and were not determined individually. Licenses were read from each project's current license file, except where noted.

| Library | License |
|---|---|
| [BoringSSL](https://github.com/google/boringssl/blob/main/LICENSE) | Apache-2.0 (see the file for additional notices) |
| [Opus](https://github.com/xiph/opus/blob/main/COPYING) | BSD 3-Clause |
| [Abseil](https://github.com/abseil/abseil-cpp/blob/master/LICENSE) | Apache-2.0 |
| [Protocol Buffers](https://github.com/protocolbuffers/protobuf/blob/main/LICENSE) | BSD 3-Clause |
| [libvpx](https://github.com/webmproject/libvpx/blob/main/LICENSE) | BSD 3-Clause |
| [dav1d](https://github.com/videolan/dav1d/blob/master/COPYING) | BSD 2-Clause |
| [libsrtp](https://github.com/cisco/libsrtp/blob/main/LICENSE) | BSD 3-Clause |
| [libc++abi (LLVM)](https://github.com/llvm/llvm-project/blob/main/libcxxabi/LICENSE.TXT) | Apache-2.0 with LLVM Exceptions |
| [libyuv](https://chromium.googlesource.com/libyuv/libyuv/) | BSD 3-Clause |
| [libaom](https://aomedia.googlesource.com/aom/) | BSD 2-Clause and Alliance for Open Media Patent License 1.0 (as stated in the project's source headers) |
| [Rust standard library](https://github.com/rust-lang/rust/blob/main/COPYRIGHT), including [rustc-demangle](https://github.com/rust-lang/rustc-demangle) | MIT or Apache-2.0 |

WebRTC also has a separate patent grant in the [`PATENTS`](https://webrtc.googlesource.com/src/+/refs/heads/main/PATENTS) file of its source repository.

## License texts

### stasel/WebRTC

From `LICENSE.md` at tag `159.0.0`. That file also includes the WebRTC license reproduced in the next section.

```text
BSD 3-Clause License
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### WebRTC

From the `LICENSE` file inside `WebRTC-M159.xcframework.zip`.

```text
Copyright (c) 2011, The WebRTC project authors. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

  * Redistributions of source code must retain the above copyright
    notice, this list of conditions and the following disclaimer.

  * Redistributions in binary form must reproduce the above copyright
    notice, this list of conditions and the following disclaimer in
    the documentation and/or other materials provided with the
    distribution.

  * Neither the name of Google nor the names of its contributors may
    be used to endorse or promote products derived from this software
    without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
