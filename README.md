# TwitchPlus — AdBlock & Live Rewind

Ad blocking, live rewind, read-only chat and local Forced Follow for iPhone and iPad, with the standard Twitch layout and LiveContainer support.

## Download

### [Download TwitchPlus v1.6.1](https://github.com/Kite1219/TwitchPlus-AdBlock-Rewind/releases/download/v1.6.1/TwitchPlus-v1.6.1-Standard-unsigned.ipa)

[Latest release](https://github.com/Kite1219/TwitchPlus-AdBlock-Rewind/releases/latest) · [Version history](https://github.com/Kite1219/TwitchPlus-AdBlock-Rewind/releases) · [Report a problem](https://github.com/Kite1219/TwitchPlus-AdBlock-Rewind/issues/new)

The home-screen name remains **Twitch**.

## Features

- **Ad blocking:** native live-playlist filtering and alternate-source recovery, without a third-party proxy.
- **Live rewind:** purple timeline, HH:MM:SS position, 10-second skips and LIVE. Automatic rewind is optional and off by default.
- **Read-only chat:** anonymous public-chat fallback in the native chat area when the signed-in view is blocked.
- **Forced Follow:** save channels in the local Following list for quick access, including the iPad sidebar.

Read-only chat and Forced Follow do not remove bans, enable posting while banned, or create real Twitch follows.

## Install

1. Download the **.ipa** asset, not the source-code ZIP.
2. Sign all executable components with your usual sideloading setup, or use your existing LiveContainer workflow.
3. Open a stream. Use the sliders button on the purple timeline to open **Rewind Settings**.

Keep the same app identity when updating to retain local settings and saved channels.

## Compatibility

Based on **Twitch 30.7**, minimum iOS **16.4**. Rewind requires an accessible ongoing recording. Ad blocking depends on available clean playback sources and may not suppress every ad.

v1.6 ships the Standard Layout IPA. It restores Twitch’s original window compatibility and removes the custom Duo navigation and player layout. Archive and download verification passed. The installed settings heading may still say “Beta 5.”

## Development

[Build guide](development/BUILD.md) · [Package tester](development/IPA-TESTER.md) · [Release notes](https://github.com/Kite1219/TwitchPlus-AdBlock-Rewind/releases/tag/v1.6.1) · [Changelog](CHANGELOG.md)

All development material is kept in `development/`: source, tests, build tools, release records and archived notes. Historical investigation notes are in [development/archive](development/archive/README.md).

Unofficial community project. Not affiliated with Twitch, Amazon or Apple. Upstream attribution is retained in [third_party](development/third_party/).
