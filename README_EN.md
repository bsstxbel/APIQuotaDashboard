<div align="center">

# 余刻 · Yuke

**See what’s left. Find out where it went.**

A lightweight macOS menu bar app for AI plan allowances, API balances and credits.

<img src="Docs/menu.png" width="540" alt="Dual quota arcs, weekly allowance and compact numbers in light and dark mode">

[**Download for Mac**](https://github.com/bsstxbel/APIQuotaDashboard/releases/latest) · [Supported providers](#supported-providers) · [简体中文](README.md)

macOS 13+ · Apple silicon and Intel · Source version **3.0.0 (Build 49)**

</div>

## Keep your work in view

Pin a provider to the menu bar. Color arcs show how much is left, with compact numbers for weekly and five-hour allowances. Open the dashboard to sort by remaining quota, check freshness and response times, or set alerts for low balances and upcoming resets.

## See the last 30 or 90 days

<img src="Docs/usage.png" width="430" alt="Simulated weekly quota history with a multi-month heatmap and hourly chart">

Each square represents one day. Darker blue means more usage. Gray marks missing data. Select a day to see hourly activity or export that month as CSV. The screenshot uses simulated data. The app interface is in Chinese.

The pinned provider refreshes on its own schedule. Opening Overview, Health or Usage also samples other enabled providers. The picker shows local providers with usable readings this session and omits five-hour windows. Changes across resets, capacity changes or gaps over an hour are excluded. Offline usage may be missed. Claude and OpenAI API supply daily UTC reports only. Gemini links to its console and Qwen supplies limits only.

## What happens after a spike?

Click the forecast or question mark to inspect the estimate. Yuke compares the last 15 minutes with earlier activity, then looks for similar bursts on the same account and metric. With at least three matches, it uses the median rate over the following half hour of up to nine past episodes. A one-off burst carries less weight than a sustained increase. Estimates depend on future usage and sampling coverage.

## Download and install

1. Download the ZIP for your chosen version from [GitHub Releases](https://github.com/bsstxbel/APIQuotaDashboard/releases/latest).
2. Extract the archive and drag `余刻.app` into Applications.
3. Launch the app, then use its menu bar item to view quota information, switch providers, or open Settings.

The current package is ad-hoc signed and has not been notarized with an Apple Developer ID. If macOS blocks the first launch, verify the source and checksum before reviewing the app in System Settings → Privacy & Security.

## Supported providers

| Provider | Information shown | Credential or dependency |
| --- | --- | --- |
| DeepSeek | Available, topped-up, and granted balances | DeepSeek API key stored in macOS Keychain |
| Volcengine | Agent/Coding Plan allowance and free model quota | Installed and authenticated `arkcli` |
| Codex | Weekly and five-hour allowance | Local Codex sign-in |
| Claude | Organization API token usage for the last seven days | Organization Admin API key stored in macOS Keychain |
| Gemini | Official Google AI Studio Usage and Billing pages | Google AI Studio sign-in |
| Kimi | Available, cash, and voucher balances | Moonshot API key stored in macOS Keychain |
| Qwen | Per-model request and token limits | DashScope API key and Workspace ID |
| Doubao consumer plan | Five-hour and seven-day remaining percentages | Signed-in local Doubao app |
| Zhipu GLM | Remaining token/request packs, scope, expiry, and account balance | Chrome signed in to BigModel |
| MiniMax | Token Plan and remaining allowance | Token Plan key stored in macOS Keychain |
| OpenAI API | Organization costs for the last 30 days | Organization Admin API key stored in macOS Keychain |
| OpenRouter | Purchased credits, total usage, and remaining credits | Management key stored in macOS Keychain |
| SiliconFlow | Total, topped-up, and granted balances | SiliconFlow API key stored in macOS Keychain |
| Antigravity | Model quota, five-hour and weekly allowance, resets | Running Antigravity client or the local `agy` language service |
| WorkBuddy | Remaining credits, total, usage in the current cycle, and package breakdown | Signed-in local WorkBuddy desktop app |
| Qoder | Remaining subscription and add-on credits, renewal date, plan tier | Signed-in local Qoder desktop app; the first query needs Keychain approval |

“Balance,” “usage,” and “subscription allowance” mean different things on different platforms. The app reports data through the currently available official APIs or local sign-in state and does not treat consumer subscriptions as developer API credit.

## How to use

1. Launch the app, click its quota text or icon in the macOS menu bar, and choose **Settings…**.
2. Configure the providers you want on the **Accounts** tab:
   - DeepSeek: enter an account name and API key, then choose **Save and Switch**.
   - Volcengine: install and sign in to `arkcli`, refresh the list, and select a profile.
   - Codex: sign in to Codex locally first; the app uses the existing local sign-in state.
   - Doubao: sign in to the local Doubao app and allow the macOS Keychain prompt on the first refresh.
   - Zhipu GLM: sign in to `open.bigmodel.cn` in Chrome and allow the Chrome Safe Storage prompt on the first refresh. A regular API key cannot read account resource packs.
   - Kimi, Qwen, MiniMax, Claude, OpenAI API, OpenRouter, and SiliconFlow: enter the required credentials and save them. Qwen also requires a Workspace ID.
   - Gemini: open Google AI Studio, sign in, and confirm that it should be added to the provider list.
3. On the **Providers** tab, select the items that should appear under **Switch Provider**, then save the selection.
4. Return to the menu bar menu to switch providers, refresh immediately, or choose an automatic refresh interval.

The **General** tab also controls launch at login, system or manual proxies, icon appearance, and custom refresh intervals. To reposition the menu bar item, hold Command (⌘) and drag it; macOS remembers the position.

## Build from source

### Requirements

- macOS 13.0+
- Xcode 26 (required to compile the Icon Composer release asset)
- Swift 5.9 or later

### Build and test

```bash
swift test
swift build -c release
```

SwiftPM places the executable at `.build/release/APIQuotaDashboard`. The downloadable GitHub Release is packaged separately as a macOS app bundle.

Run `bash Scripts/release.sh` to read the version from Info.plist, test, build, sign, verify the ZIP, archive the previous package and update local documentation. Use `--sync` for metadata only or `--check` for read-only verification.

## Configuration and security

- `config.example.json` is a credential-free configuration example.
- `config.live.*.json`, `.build`, and local caches are ignored by Git.
- DeepSeek, Claude, Kimi, Qwen, MiniMax, OpenAI API, OpenRouter, and SiliconFlow keys are stored in macOS Keychain.
- Volcengine uses the local `arkcli` authentication state; Codex uses the existing local Codex credentials.
- Doubao and Zhipu GLM read only their local signed-in sessions and send them only to the official quota endpoints on `www.doubao.com` and `open.bigmodel.cn`; sessions are never stored in app configuration or logs.
- This repository does not contain real API keys, login tokens, or personal session archives.

You should still review network requests, credential permissions, and third-party terms before use. Provider API changes may temporarily break individual queries.

## Disclaimer

This project is not affiliated with or endorsed by DeepSeek, Volcengine, Doubao, Zhipu AI, OpenAI, Anthropic, Google, Moonshot AI, Alibaba Cloud, MiniMax, Antigravity, WorkBuddy, or Qoder. All product names and trademarks belong to their respective owners.
