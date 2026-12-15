# Cue Watch

<img src="Assets/CueWatch.png" width="128" alt="Cue Watch icon">

A local macOS assistant that listens to Zoom audio and alerts you when your name is mentioned.

**Zoom 后台点名提醒：可以静音会议、正常听歌，被叫到时查看通知或将提示窗口置前。**

## Requirements

- Apple Silicon Mac, macOS 13+; silent meeting capture requires macOS 14.2+.
- Zoom desktop app, connected to computer audio.
- Apple local speech recognition requires Dictation and the selected language's local resources.

## Install

Download the Apple Silicon test build from [GitHub Releases](https://github.com/adamleex/cue-watcher/releases/tag/v0.5.0). Open the DMG, then drag **Cue Watch.app** into **Applications**. Launch it from Applications.

The initial test build is locally signed and **not notarized by Apple**. Gatekeeper may block it on another Mac; this is not a seamless public installer yet. An official Developer ID signature and notarization are required for a normal public download experience. The DMG does not install certificates, disable Gatekeeper, or change security settings.

## 使用

1. 填写别人称呼你的名字或昵称，用逗号分隔。
2. 选择会议语言和识别引擎。默认苹果本地识别；也可选内置 Whisper small 或自选 MLX Whisper 模型。
3. 打开 Zoom 桌面会议，点击“开始监听 Zoom”，按提示授予相应录制/语音识别权限。
4. 开启“识别到称呼就弹到桌面最前”后，普通提及也会置前；“知道了”取消置顶。
5. 开始监听前可勾选“静音 Zoom 并继续识别”。监听期间可反复切换“恢复会议声音 / 静音会议声音”，不重启识别。
6. “切回 Zoom”恢复会议声音并激活 Zoom；不会替你开麦或发言。

System notifications and foreground popups are independent. Notifications may be suppressed by Focus or screen-sharing settings.

## 下载或选择模型

在“识别引擎”中选择 **Whisper（自选 MLX 模型）**：

- 已有模型：选择本地目录，或直接输入路径。
- Hugging Face：输入公开仓库名，例如 `mlx-community/whisper-large-v3-turbo`，点击“下载并选用”。
- 下载有进度、取消和错误提示；成功后自动填入路径，可在“已下载模型”菜单再次选择。
- 模型保存在 `~/Library/Application Support/Cue Watch/Models`，不在 app 包内，更新应用不会删除它们。
- 只支持兼容的 **MLX Whisper** 配置和 `weights.npz` / `weights.safetensors`。不支持直接加载 GGUF、Transformers、faster-whisper 或其他模型架构。
- 当前支持无需登录的公开仓库，不支持私有/需授权仓库。配置与权重固定到同一 commit；权重校验长度及服务器提供的 SHA-256。未完成下载不进入可用列表。

Larger models may improve some speech recognition but use more memory and may increase latency. No real-meeting accuracy comparison is claimed for different models.

## Privacy and behavior

- Audio and transcripts stay in memory; the app does not save meeting recordings or upload audio.
- Apple recognition requests on-device processing only; unavailable local recognition reports an error rather than falling back to cloud processing.
- Whisper runs in the bundled local Python/MLX runtime with offline mode enabled.
- Network access is used only when you explicitly download a model. This sends the requested model name and normal network metadata to Hugging Face and its download CDN, not meeting content.
- Capture is limited to Zoom output, not your microphone or music apps. This is not a separate meeting participant or an autonomous meeting bot.
- Respect meeting participants' and your organization's transcription policies.

## How it works

Normal capture uses ScreenCaptureKit audio output. Silent capture uses a private Core Audio process tap for Zoom with `mutedWhenTapped`. Both feed local speech recognition, name matching, duplicate suppression, notifications and an optional floating window.

Whisper checks for new audio approximately every 2 seconds, with an overlapping window of up to 8 seconds and one request in flight. This is **not** a 2-second end-to-end latency guarantee. The UI shows model processing time. Recognition mistakes, overlaps and accented/mixed-language names can cause missed or false alerts.

## Build

Requires Xcode Command Line Tools and Python 3.12 from python.org (framework build) for standalone packaging.

```sh
python3 setup_signing.py  # create one persistent local signing identity in login Keychain
bash build.sh
bash test.sh
bash setup-whisper.sh    # install uv first; downloads Python dependencies and bundled model
bash scripts/make_fixtures.sh
python3 package_app.py   # use Python 3.12; creates dist/Cue Watch.app
bash scripts/package_dmg.sh
```

`build.sh` builds the native app. `package_app.py` creates a self-contained Apple Silicon app with Python, dependencies, model and synthetic self-test audio. It refuses to overwrite an existing `dist/Cue Watch.app`; move the old package aside before repackaging.

Signing uses a persistent certificate-bound app identity. Its private key stays in Keychain; neither key nor signing configuration belongs in this repository. Missing identities fail the build rather than silently using ad-hoc signing. See [DISTRIBUTION.md](DISTRIBUTION.md) for public distribution.

## Validation

```sh
bash test.sh
swiftc -module-cache-path build/module-cache Sources/ModelDownloads.swift Tests/ModelDownloadsTest.swift -o build/download-tests
build/download-tests
# Optional real network test: downloads about 74 MB to a disposable test directory.
build/download-tests build/download-integration
```

The in-app Whisper self-test uses synthetic samples and is not a Zoom end-to-end test. To validate an actual meeting, have another device/participant say your configured name, verify the transcript, and then verify the notification/popup while working in another app. Hearing a local microphone is not the same as receiving Zoom output.

## License

Cue Watch source code and original app icon: [MIT](LICENSE). Bundled third-party components retain their respective licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Downloaded model licenses remain those of their authors.
