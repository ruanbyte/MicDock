# Third-party notices and source register

The original read-only probe uses Apple system frameworks. The local desktop app and P1 lab also link Google liblc3 as described below. The standard builds contain no external driver, firmware, artwork, captured audio, 3D model or prebuilt binary. The transport audit was written for synthetic envelopes using the published protocol descriptions and reviewed sources below. These credits preserve upstream attribution even where we used only protocol facts. They do not grant trademark rights or cover unrelated dependencies in the upstream repositories.

## Appearance and branding

MicDock generates transmitter meshes and materials from code. The desktop icon, menu bar template, body and clip use the project's MicDock artwork. No external faceplate file is used. DJI and its product names are referenced for device compatibility. MicDock is an independent project with no affiliation or endorsement. See [the model notes](Docs/Models.md).

## Google liblc3

[Google liblc3 v1.1.3](https://github.com/google/liblc3/tree/96a3af0beb5487aca3b98a4b992a539a1f6d80d1), licensed under [Apache License 2.0](Vendor/liblc3/LICENSE). Unchanged C sources and headers retain their copyright notices. See [UPSTREAM.md](Vendor/liblc3/UPSTREAM.md) for scope. Each app bundle contains liblc3-LICENSE.txt and liblc3-UPSTREAM.md in Contents/Resources. The probe does not link the codec. No claim of separate codec patent clearance is made.

## Optional updater

Builds configured for online application updates link [Sparkle 2.11.2](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.2). Those builds include the upstream license and third-party notices in the app’s Resources/Sparkle-LICENSE.txt. The local build does not include Sparkle.

## Reviewed snapshots

Additional Mini link report reference [Misakago/dji-vibe-mic](https://github.com/Misakago/dji-vibe-mic/tree/8c5f16fbad756bc0ea9cf0e2c28416f128ad6235) (MIT, terms below).

- [conradwhitmore/DJI-Mic-Bridge](https://github.com/conradwhitmore/DJI-Mic-Bridge/tree/71d5ab88043ef87fb64f71b503ad8e1de511adeb) at `71d5ab88043ef87fb64f71b503ad8e1de511adeb` — [MIT](https://github.com/conradwhitmore/DJI-Mic-Bridge/blob/71d5ab88043ef87fb64f71b503ad8e1de511adeb/LICENSE). Mic 2 framing, battery query, link state, Mini series battery bands, checksums and channel lifecycle observations. The GPL BlackHole fork and product imagery are excluded.
- [Lucas-learner/MicFlow](https://github.com/Lucas-learner/MicFlow/tree/75ca29a2a9c84d8db4403dfbefaeff70bc04291f) at `75ca29a2a9c84d8db4403dfbefaeff70bc04291f` — [MIT](https://github.com/Lucas-learner/MicFlow/blob/75ca29a2a9c84d8db4403dfbefaeff70bc04291f/LICENSE). First-generation Mini transport observations. No USB bridge or codec copied.
- [Misakago/dji-vibe-mic](https://github.com/Misakago/dji-vibe-mic/tree/b917d4f7d523d0b865b84c97ebd1d5c398ec9ff8) at `b917d4f7d523d0b865b84c97ebd1d5c398ec9ff8` — [MIT](https://github.com/Misakago/dji-vibe-mic/blob/b917d4f7d523d0b865b84c97ebd1d5c398ec9ff8/LICENSE). First-generation Mini framing, status and input routing observations. No driver or artwork copied.
- [JosssphZhou/dji-vibe-mic](https://github.com/JosssphZhou/dji-vibe-mic/tree/ebfeffac0e0cba0fa826bd9b9ce6bfdcd571e4b5) at `ebfeffac0e0cba0fa826bd9b9ce6bfdcd571e4b5` — [MIT](https://github.com/JosssphZhou/dji-vibe-mic/blob/ebfeffac0e0cba0fa826bd9b9ce6bfdcd571e4b5/LICENSE). USB receiver and button design review only. No libusb or mic3-bridge files included.

## Upstream MIT terms

### conradwhitmore/DJI-Mic-Bridge

```text
MIT License

Copyright (c) 2026 DJI Mic RXless contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Lucas-learner/MicFlow

```text
MIT License

Copyright (c) 2026 Lucas

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Misakago/dji-vibe-mic and the retained notice in JosssphZhou/dji-vibe-mic

```text
MIT License

Copyright (c) 2026 Misakago

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Before importing anything else

Record each source revision, path, local modifications and artifact in the review. Keep all applicable copyright, license and NOTICE texts in the source and user-facing distribution. Check [MicBridge's component list](https://github.com/conradwhitmore/DJI-Mic-Bridge/blob/71d5ab88043ef87fb64f71b503ad8e1de511adeb/THIRD_PARTY_NOTICES.md) and [the Mic 3 fork's notice](https://github.com/JosssphZhou/dji-vibe-mic/blob/ebfeffac0e0cba0fa826bd9b9ce6bfdcd571e4b5/NOTICE.md) separately. An upstream MIT file does not relicense a separate component. See [the distribution assessment](Docs/Licensing.md).
