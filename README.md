<p align="center">
  <img src="Resources/Brand/MicDock-Black.png" width="84" height="84" alt="">
</p>
<h1 align="center">MicDock</h1>
<p align="center">
  <strong>Your DJI mic, connected to your Mac.</strong><br>
  Take calls, dictate with the Link button and record WAV files from the menu bar.
</p>
<p align="center">
  <a href="https://github.com/ruanbyte/MicDock/releases/download/v0.9.6/MicDock-0.9.6-arm64.dmg"><strong>Download for Mac ↓</strong></a> &nbsp; · &nbsp;
  <a href="https://github.com/ruanbyte/MicDock/releases/tag/v0.9.6">Release notes</a> &nbsp; · &nbsp;
  <a href="README.zh-CN.md" lang="zh-CN">简体中文</a>
  <br>
  <sub>0.9.6 &nbsp; · &nbsp; Apple silicon &nbsp; · &nbsp; macOS 26+ &nbsp; · &nbsp; Notarized by Apple</sub>
</p>

<p align="center">
  <img src="Docs/assets/desktop-en.png" width="760" alt="MicDock showing a Mic 2 connected over Bluetooth with the virtual microphone on and a simulated input level">
</p>
<p align="center">
  Created and maintained by <a href="https://github.com/ruanbyte">@ruanbyte</a><br>
  <sub>An independent project. Not affiliated with, authorized by or endorsed by DJI.</sub>
</p>

[Watch the demo](#dictate-and-send-with-one-button) · [Quick start](#get-started) · [Compatible mics](#microphones-and-connections) · [Button dictation](#dictate-with-the-link-button) · [Privacy](#privacy-and-permissions) · [Troubleshooting](#troubleshooting)

**Mic 2 and the original Mic Mini** can connect over Bluetooth without a receiver. We tested audio, battery reporting and the Link button on both. For other models, check the [connection guide](#microphones-and-connections).

> **LC3plus patent notice.** Direct Bluetooth audio uses the 5 ms mode of LC3plus. MicDock has not obtained a separate LC3plus patent license. [What this means for use and distribution](Docs/Licensing.md).

## Dictate and send with one button

Press the Link button once to dictate and again to stop. To add another thought, press again while the **blue waveform** is on screen. Ready to send? Wait for the **gold paper plane**, then press to review the entire draft. **Press once more on green to send.**

<p align="center">
  <img src="Docs/assets/review-en.gif" width="760" alt="Mic 2 demo. Dictation adds “tomorrow at ten” to “Let’s meet”. The blue prompt passes, a press on gold opens review, and a separate press on green confirms the whole message.">
</p>

This demo pairs MicDock’s actual prompts with a simulated draft. It shows the default sequence on a Mic 2 over Bluetooth. Let the timer run out to keep the draft. With a USB receiver, click the green button on your Mac to confirm. [Set up Review & Send](#review-before-sending)

> **A special thank-you to [@Misakago](https://github.com/Misakago)**
>
> Your work on [dji-vibe-mic](https://github.com/Misakago/dji-vibe-mic) inspired me to build MicDock. What stuck with me was how you made one button do several things. The actions light up one at a time. You press once when the one you want appears. That avoids the rapid double press that can switch some transmitters into a different wireless mode.
>
> That idea inspired MicDock’s paper plane. I wanted to give people a few seconds after dictation to add another thought or read the whole draft before sending it. Thank you for sharing the code and the thinking behind it.

## Get started

1. **Install MicDock.** [Download the DMG](https://github.com/ruanbyte/MicDock/releases/download/v0.9.6/MicDock-0.9.6-arm64.dmg), drag MicDock to Applications, eject the disk image and launch the app. Quit any older copy from the menu bar first. If you’re on 0.9.4, replace the app once. From 0.9.5 on, click **Update** in the main window or menu bar when a new version is available.
2. **Review permissions.** Choose Bluetooth for a direct connection or Microphone for USB and macOS inputs. Accessibility is for button dictation and Review & Send. You can skip it for recording.
3. **Connect your mic.** Click the model name in MicDock. For Bluetooth, pair once in **System Settings → Bluetooth**, then click **Connect** in MicDock. For USB, plug in the receiver with a data cable and select it under **Source**.
4. **Check Sound settings.** If sound goes to the transmitter, switch output to speakers or headphones. Each app can override the Mac’s default input. Select MicDock in the app where you want MicDock’s mute control. Apps using the physical mic bypass it.
5. **Choose where audio goes.** A connected mic stays in standby until you turn on the virtual microphone or start a recording. You can do both at once.

<details>
<summary>Show the drag-and-drop installer</summary>
<p><img src="Docs/assets/install.png" width="600" alt="MicDock disk image with an arrow from the app to the Applications folder"></p>
</details>

| Goal | What to do | Where the sound goes |
| --- | --- | --- |
| Join a call or dictate | Install the optional driver in **Settings → App & Driver**. Turn on **Virtual microphone** and select **MicDock** in the other app. | A 48 kHz mono input. MicDock saves no recording. |
| Record a file | Click **Record**, then stop when you're done. No driver needed. | A local 24-bit PCM WAV file. Open **Recordings** with ⌘L to play it. |

<details>
<summary>Installing or updating the virtual microphone driver</summary>

Before changing the driver, stop audio and close apps using the virtual input. Choose **Open Installer & Quit**, approve the system-wide installation as an administrator, then reopen MicDock. If the input doesn't appear after installation, restart the Mac when convenient. Earlier drivers may still show **MicDesk**.

</details>

<details>
<summary>Input levels, menu bar controls and recording recovery</summary>

Speak and check the input meter. Negative dBFS values are normal. Leave some room below 0 dBFS to avoid clipping. Closing the last main or settings window hides the Dock icon and leaves the menu bar controls and any active audio running. Minimizing a window keeps the Dock icon. Use **Quit** to exit.

- **Menu bar.** Reopen the window, switch mics or start a recording. In **Settings → General**, you can start in the menu bar only. Battery readings appear during direct capture when the transmitter reports them.
- **Quick mute.** Enable ⌃⌥⌘M under **Settings → Controls & Alerts** to toggle the virtual mic from another app. Local recording continues.
- **3D preview.** Drag to rotate the transmitter. Hover for viewpoints, zoom and reset. You can hide the model in Settings.
- **Recordings.** Play, rename or export a copy from the library. After an unexpected quit, choose **Recover…** to try repairing an interrupted MicDock WAV.

</details>

## Microphones and connections

| DJI transmitter | Direct Bluetooth in MicDock | Recommended starting point |
| --- | --- | --- |
| Mic 2 | Audio, battery and Link button tested on hardware | Direct Bluetooth |
| Mic Mini (first generation) | Audio, battery range and Link button tested on hardware | Direct Bluetooth |
| Mic Mini 2 | Dedicated profile, hardware verification pending | Try direct Bluetooth or use a compatible receiver |
| Mic Mini 2S | Experimental Mini compatibility mode, manual opt-in | Compatible USB receiver |
| Mic 3 | Experimental Mini compatibility mode, manual opt-in | Compatible USB receiver |
| Mic (first generation) | Unavailable | Compatible USB receiver required |

All six profiles can use a compatible receiver exposed as a macOS audio input. Receiver and firmware combinations need individual testing. Select the transmitter model yourself when a receiver is shared across models. A recognized receiver alone cannot confirm the transmitter is live.

### Which source should I choose?

| Source | What MicDock receives |
| --- | --- |
| **Direct Bluetooth** | Audio straight from the transmitter, plus battery and button events on supported models |
| **macOS Bluetooth** | Audio only, through the standard macOS input |
| **USB receiver** | System audio input and optional button control after **Verify button** on supported receivers |

MicDock mixes multi-channel inputs down to mono. Converting to 48 kHz cannot restore detail lost at the source.

**Use single presses on Mic 3, Mini 2 and Mini 2S.** Rapid presses can change the transmitter’s wireless mode. MicDock ignores repeated events on those profiles, but the hardware may still react. [Button and receiver notes](Docs/Remote.md)

## Audio settings that matter

- **One app or the whole Mac.** Choosing MicDock inside a call app leaves other apps alone. Choosing it under **System Settings → Sound → Input** makes it the default. Apps following that default get silence when the virtual mic is muted or off. Leave **Output** on your speakers or headphones. Route protection can restore the previous audio devices if a newly connected mic takes over.
- **macOS Dictation.** Check **System Settings → Keyboard → Dictation → Microphone source** separately. Choosing MicDock here makes system dictation depend on the virtual mic. Automatic selection may use a different mic. Third-party tools can have their own input setting.
- **Recovery.** After an unexpected direct Bluetooth drop, reconnecting the same device within 60 seconds can restore the session. An active recording resumes in a new file. Manual stops, sleep, device changes and expired recovery windows require a manual start. System audio inputs also require a manual restart after disconnection.

## Dictate with the Link button

Set **Button shortcuts → Single press** to dictation. Turn on the virtual mic and focus a text field. **Press once to speak. Press again to stop.**

| Mode | How it works |
| --- | --- |
| **Automatic by app** | Uses the active app’s shortcut. Codex is preset. Choose **Add app…** for others. Unlisted apps are off unless you set a fallback. |
| **One tool for all apps** | Use macOS Dictation, VoiceInk or a shortcut for another tool such as Typeless. Match the tool’s shortcut and press or hold behavior. |

<details>
<summary>VoiceInk, custom shortcuts and USB buttons</summary>

- **VoiceInk** needs to be running. Use a custom primary shortcut in Toggle or Hybrid mode, choose Paste and turn off auto-send.
- **Custom shortcut** uses Control + Option + a letter. Match it in the other tool. Select the running tool in MicDock to enable review.
- **USB receiver** users should connect just one transmitter and receiver, choose a single-press action, then use **Verify button** for each new session. The first press only verifies the button.

</details>

### Review before sending

**Review & Send** is optional and saved per model. Assign single press to dictation, set double and triple press to **No action** where available, and leave the virtual mic unmuted. Enable the switch after choosing a dictation method.

Supported desktop targets include Codex and its ChatGPT mode, Claude, Gemini, Grok Bot, Grok Build, WeChat and the native Telegram for Mac app (`ru.keepcoder.Telegram`). Availability depends on the app version, the dictation tool and the active chat. Other apps and websites can use dictation shortcuts. An unrecognized layout can also prevent built-in dictation from starting. MicDock offers no send action in these cases.

1. After new text appears, the blue waveform offers another dictation pass. By default it lasts 1.5 seconds. After a 0.25-second pause, the gold paper plane appears for 4 seconds. You can change the timing and order.
2. Press during gold to review the **entire draft**, including text that was there before. Check the action shown, especially **Steer** or **Queue** in Codex.
3. The default confirmation window lasts 5 seconds and stays locked for the first 0.75 seconds. Once green, press again to confirm. For USB receiver controls, click the green button instead. A timeout, changed draft or lost target cancels confirmation. If there is no prompt, review and send manually.

Disable auto-send in any external dictation tool. In WeChat, match the send key to your configuration, Return or ⌘Return. MicDock cannot prevent another tool from sending on its own.

## Privacy and permissions

Open **Settings → Permissions** to check access at any time. On macOS 27.3, look for **System & App Protection Override** under Privacy & Security. After making a change, return to MicDock to refresh the status.

| Permission | When it is used |
| --- | --- |
| Bluetooth | Discover paired transmitters, connect and receive direct audio |
| Microphone | Capture from a selected macOS Bluetooth or USB audio input |
| Accessibility | Trigger shortcuts and check the focused chat for Review & Send |
| Input Monitoring | Optional receiver button verification when requested by macOS |
| Notifications | Optional battery and connection alerts |

Audio routing and WAV recording run locally. New recordings go to `~/Music/MicDock/`. Existing users may keep `~/Music/MicDesk/`. The library keeps the latest 50 entries. Removing an entry leaves its file on disk. Moving a verified file to Trash requires confirmation.

For built-in dictation or Review & Send, MicDock may read and compare the current draft and, when needed, the chat title in memory. It does not log that text. The selected dictation service handles transcription and may process audio in the cloud. Local performance history covers up to seven days. The official app checks GitHub for updates at launch and every four hours. Turn this off in **Settings → App & Driver**. The default source build has no online updater.

## Troubleshooting

| Symptom | Try this |
| --- | --- |
| Paired but disconnected | Power on the transmitter, check the selected model, close competing connections and click **Connect**. |
| The meter moves but another app hears nothing | Check the driver, virtual mic switch, mute state and that app’s selected input. Check the separate Dictation source too. |
| Audio works but the button does nothing | Check **Source**, Accessibility and the single-press action. For USB, connect one receiver and one transmitter and run **Verify button**. |
| The paper plane never appears | Focus a supported desktop chat, enable Review & Send and check the tool’s input. If MicDock cannot verify new text and a unique action, send manually. |
| macOS cannot verify a downloaded build | Check the SHA-256 checksum and the release source. Avoid local test builds from third parties. Do not disable Gatekeeper. |

For diagnostics, open **Troubleshoot → Performance**. For an issue report, include the app and macOS versions, mic model, firmware if known, source and steps to reproduce. Remove device identifiers, private paths, chat text and audio.

**Uninstall.** First switch away from MicDock wherever you use it as an input. Stop audio, remove the optional driver in **Settings → App & Driver** and let the installer finish. Quit any remaining copy and move the app to Trash. Keep or delete your recordings separately.

## Build from source

Use Xcode with Swift 6.2 or newer and the macOS 26 SDK or newer. Run these commands from the repository root. The default build uses the vendored decoder and Apple frameworks. Python is only needed for release tooling.

```sh
swift test -c release -j 4
./script/build_and_run.sh --preview-local
```

Open `dist/Preview-0.9.6/MicDock.app` after quitting any running copy. The build does not install the driver. Running the script with no arguments starts the read-only device probe. Use `--installer` for local PKG files. See the [release guide](Docs/Release.md) for the DMG, source export and verification steps.

Further reading in Simplified Chinese

[Desktop guide](Docs/Desktop.md) · [Driver installation](Docs/Installation.md) · [Recording format](Docs/Recording.md) · [Controls](Docs/Remote.md) · [Updates](Docs/Updates.md) · [3D models](Docs/Models.md)

## License

[MicDock contributors](https://github.com/ruanbyte) · [Project credits](CONTRIBUTORS.md) · [Changelog](CHANGELOG.md)

MicDock was previously called MicDesk. Some internal identifiers keep that name for compatibility. Original code is under the [MIT License](LICENSE). Google’s [liblc3](Vendor/liblc3/UPSTREAM.md) is under [Apache 2.0](Vendor/liblc3/LICENSE).

The [Apache 2.0 patent grant](https://www.apache.org/licenses/LICENSE-2.0) is limited to certain claims that contributors can license. MicDock cannot confirm coverage of all third-party patents for source builds, the DMG or downstream products. See the [LC3plus notice](Docs/Licensing.md) for details and how to report a concern.

### DJI trademarks and 3D previews

MicDock is an independent project. It is not affiliated with DJI. DJI has not authorized, sponsored, approved or endorsed MicDock. DJI and its product names are trademarks of DJI. We use these names to identify the devices and explain compatibility.

The 3D previews are independent approximations based on public product information. They help you identify a mic, find its buttons and understand MicDock’s status indicators. MicDock does not distribute official DJI CAD files, 3D assets, product photos or firmware.

Rights in the underlying product designs and trademarks remain with their respective owners. MicDock’s MIT license grants no rights to third-party trademarks or industrial designs. See the [third-party notices](THIRD_PARTY_NOTICES.md#appearance-and-branding) for details.

## Acknowledgments

Thank you to the authors and contributors who shared their findings and code.

- **[Misakago](https://github.com/Misakago)** shared how the original Mini handles audio frames, device status and input routing in [dji-vibe-mic](https://github.com/Misakago/dji-vibe-mic).
- **conradwhitmore and the DJI Mic RXless contributors** documented Mic 2 Bluetooth framing, battery queries, connection handling and Mini battery levels in [DJI Mic Bridge](https://github.com/conradwhitmore/DJI-Mic-Bridge).
- **Lucas (Lucas-learner)** shared details of the original Mini’s Bluetooth transport in [MicFlow](https://github.com/Lucas-learner/MicFlow).
- **JosssphZhou** explored USB receivers and hardware button controls in a fork of [dji-vibe-mic](https://github.com/JosssphZhou/dji-vibe-mic). We used this work as a design reference.
- **Google and the [liblc3](https://github.com/google/liblc3) contributors** built the audio decoder MicDock uses.

See [third-party notices](THIRD_PARTY_NOTICES.md) for exact revisions, copyrights and license terms. The listed apps are independent of MicDock.
