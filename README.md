# Clipboard Helper (剪贴板助手)

A lightweight macOS menu-bar app that combines **clipboard history** and a **snippet library**, with one-click *auto-paste into whatever app you were just using*. Built as a single Swift file with SwiftUI — no dependencies, compiles in seconds.

## Features

- **Clipboard history** — automatically captures text *and images* you copy, de-duplicated, stored locally as JSON/PNG under `~/Library/Application Support/`.
- **Snippet library (话术库)** — save frequently used replies/templates with titles, organized for fast reuse. Ideal for customer support and sales workflows.
- **Auto-paste** — click an item and it is pasted directly into the previously focused app (via a synthesized ⌘V), not just copied. Handles apps that need different paste strategies.
- **Global hotkey** — summon the panel from anywhere (default ⌥R, customizable in-app with a key recorder). Implemented with Carbon `RegisterEventHotKey`, so it works *without* Accessibility permission.
- **Launch at login** — one toggle, implemented as a LaunchAgent.
- **Menu-bar native** — no Dock icon (`LSUIElement`), floating panel window, drag anywhere.
- **100% local** — no network access, no analytics, your clipboard never leaves the machine.

## Build & install

```bash
./build.sh
```

This compiles `main.swift` with `swiftc`, assembles `/Applications/剪贴板助手.app`, and code-signs it.

### Why the app signs with a fixed certificate

macOS ties the Accessibility/Automation permission to the code signature. If you re-compile with an ad-hoc signature, the designated requirement changes and you must re-grant permission every time. `build.sh` therefore signs with a persistent self-signed certificate kept in a dedicated keychain (`signing/` — not committed). If the certificate is missing it falls back to ad-hoc signing and everything still works, you just re-grant the permission after rebuilds.

To create your own signing identity, make a self-signed "Code Signing" certificate in Keychain Access and put its SHA-1 fingerprint in `build.sh`.

## Permissions

- **Accessibility** (only for auto-paste): System Settings → Privacy & Security → Accessibility → enable 剪贴板助手.

## Requirements

- macOS 13+
- Xcode Command Line Tools (`swiftc`)

## 中文说明

剪贴板历史 + 话术库二合一的 macOS 状态栏小工具：

- 自动记录复制过的文字和图片，本地存储、绝不联网
- 话术库可给常用回复加标题，点一下自动粘贴回刚才的应用
- 全局快捷键唤出（默认 ⌥R，可在应用内改）
- `./build.sh` 一键编译安装到 /Applications
- 用固定自签名证书签名，辅助功能权限跨重编译保留（证书私钥不入库）

## License

MIT
