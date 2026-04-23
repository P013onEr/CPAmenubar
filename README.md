# CPA menubar

`CPA menubar` is a macOS menu bar app that bundles `CLIProxyAPI` into a native desktop workflow.

It lets you run, monitor, and update CLIProxyAPI from the menu bar without separately installing or managing a standalone service directory.

## What This Repo Includes

- A native macOS menu bar app: `CPA menubar`
- Embedded `CLIProxyAPI` runtime using GitHub Releases
- Built-in service controls: start, stop, restart
- Codex account and quota display
- Local management page launcher
- Manual release update check from the About panel
- Launch at login support

## Why This Fork

This repository is focused on a desktop-first experience for CLIProxyAPI.

Compared with the upstream server project, this version adds:

- A standalone macOS app bundle
- Embedded release-based CLIProxyAPI runtime
- Menu bar status icons and account usage display
- Built-in release update flow
- Local app data management under `~/Library/Application Support/CPA menubar`

## App Behavior

`CPA menubar` runs CLIProxyAPI as an embedded local service and stores runtime data here:

```text
~/Library/Application Support/CPA menubar/CLIProxyAPI
```

This includes:

- `config.yaml`
- `auths/`
- `logs/`
- `bin/cli-proxy-api`

The app itself is installed to:

```text
/Applications/CPA menubar.app
```

## Menu Bar Features

- Service status indicator
- Start, stop, and restart controls
- Codex account quota overview
- Dashboard opener
- Log folder opener
- Launch at login toggle
- About dialog with:
  - current embedded CPA version
  - website link
  - manual update check
  - update action when a newer release is available

## Build

The app build uses a prebuilt `CLIProxyAPI` release archive instead of compiling the Go service locally.

Current build flow:

1. Download the configured CLIProxyAPI release archive
2. Extract the `cli-proxy-api` binary
3. Bundle it into `CPA menubar.app`
4. Bundle static management assets
5. Build the Swift menu bar app

Main build script:

[`build.sh`](build.sh)

## Package Output

Build artifacts are written to:

```text
build/
```

Main outputs:

- `CPA menubar.app`
- `CPA-menubar-macOS.zip`

## Update Strategy

This project uses the prebuilt macOS release from:

[CLIProxyAPI Releases](https://github.com/router-for-me/CLIProxyAPI/releases)

The app does not auto-check updates on launch.

Instead:

- open `About CPA menubar`
- click `检查更新`
- if a newer release exists, the dialog shows an update button

## Project Structure

```text
CLIProxyStatusBar.swift
build.sh
package.sh
IconGenerator.swift
SetBundleIcon.swift
assets/
build/
```

## Notes

- This project is intended for macOS.
- The embedded CLIProxyAPI runtime is currently wired to GitHub Release assets for macOS.
- The menu bar app is designed around local use on a single machine.

## Upstream

This project is based on:

[router-for-me/CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI)

Upstream provides the core proxy server and protocol compatibility layer.

This repository focuses on the standalone macOS menu bar packaging and local desktop experience.

## License

Please review the upstream project license and this repository's license before distribution.
