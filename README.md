<img src="Resources/AppIcon.png" width="128" alt="A small robot holding a gold coin">

# Toko

Your Claude plan limits in the macOS menu bar: how much you've used, when it resets, and whether it will last at your current pace.

> Unofficial project. Not affiliated with, or endorsed by, Anthropic.

## Features

- Shows how much of the current five-hour window you've used, such as `12%`. The robot's coin fills up along with it.
- The robot and the figure turn red once 90% of either the five-hour or the weekly limit is used. Rest the pointer on them to see which.
- Rest the pointer on it to see the same figure and the time until reset. If the weekly limit is nearly used up, it says that too.
- Click it for the weekly limit, reset times, a forecast and the time of the last update.
- Opening the panel gets newer figures if the ones shown are over five minutes old. Refresh (⌘R) gets them right away.
- The line on each bar marks the time now. If the bar is past the line, your average pace would use up the limit before it resets.
- Warns you when the limit won't last until its reset, or once 90% is used. Warnings show a symbol as well as a color.
- Can open at login. Turn it on in the **⋯** menu.
- The **⋯** menu also opens your usage page on claude.ai, changes the language and quits Toko (⌘Q).
- Shows your subscription plan, if Claude Code reports it.
- Counts the tokens Claude Code used on this Mac today, in the last 7 days and in the last 30 days.
- Sign-in is handled by the official Claude Code in your browser.
- Available in English and Traditional Chinese. It follows your system language unless you choose one in the **⋯** menu. Any other system language gets English.

## Requirements

- macOS 15 or later, on Apple silicon or Intel
- [Claude Code](https://code.claude.com/docs/en/setup), signed in with a Pro, Max or Ultra subscription. The Claude desktop app alone isn't enough: Toko needs the `claude` command.
- Team and Enterprise are untested. Claude Code documents these limits only for Pro, Max and Ultra.
- To build: Xcode 16 or later, or the matching Command Line Tools. Neither building nor testing needs the full Xcode.

## Install

There is no ready-made download: you build Toko on your own Mac. If you don't have Xcode, install the Command Line Tools first with `xcode-select --install`. Then copy this repository's address from the **Code** button on GitHub and run this in Terminal:

```bash
git clone <address>
cd Toko
make install
```

This builds Toko, puts it in `~/Applications`, connects it to Claude Code and opens it. To connect, it backs up `~/.claude/settings.json`, unless an earlier backup already has the same status line, and then changes only the `statusLine` entry, so there is nothing to edit by hand. If you had no status line before, a line with your usage appears at the bottom of Claude Code. To leave your settings alone, use `make install ARGS=--no-connect`.

To build without installing, run `make`. The app is then in `dist/Toko.app`. Add `ARGS=--universal` to support both CPU types, which does need the full Xcode.

The first time:

1. Click Toko in the menu bar. If you aren't signed in to Claude Code yet, press **Sign in to Claude** and finish in your browser.
2. Use Claude Code in Terminal, or press Refresh. Your limits appear after the next response.

If you installed without connecting, the panel has a **Show my limits** button that makes the same backup and change.

## Update

```bash
git pull
make install
```

Your settings stay as they are. If Toko isn't connected to the status line, it stays that way.

## How it works

```
Claude Code gets a response → status line runs toko-helper → snapshot.json → menu bar
```

Claude Code hands your limits to the [status line](https://code.claude.com/docs/en/statusline) program you've configured. Toko plugs into that documented interface. If you already had a status line, it still gets the same input and still shows.

Refresh runs `claude -p`, Claude Code's documented [non-interactive mode](https://code.claude.com/docs/en/headless), and reads the limits from its output.

## Limitations

- **Toko updates by itself only while you use Claude Code in Terminal.** The limits do include what you use in the desktop app and on the web, but while you use only those, the figure stays where it was. After 15 minutes without an update it is dimmed and marked `≥`. Open the panel to catch up.
- **Right after connecting, a figure can be marked `≥` as well.** It may come from a session that was already open, and Toko can't tell how old it is. The next response settles it.
- **Some accounts have no five-hour limit.** The menu bar then shows the weekly one, such as `7d 34%`.
- **Refresh uses a tiny part of your limit.** Claude Code reports limits only along with a response, so Refresh sends one very short message using Haiku. If no five-hour window is running, this starts one. Opening the panel does the same if the figures are over five minutes old, but not if that would start a window or if a limit is used up, when it could cost usage credits. Toko never sends anything in the background.
- **The forecast is a straight line** from your average pace since the window began. It is hidden when the data is old or there is too little of it.
- **The token counts aren't your total usage.** They cover Claude Code on this Mac only, and include cache reads and writes (rest the pointer on a number for details). They come from session files whose format isn't documented and may change. Claude Code keeps those files for about 30 days by default.
- A `statusLine` in a project's own settings overrides yours, so Toko gets no data from those projects.
- If you switch accounts entirely in Terminal, the earlier account's figures stay until the next response. Press Refresh to replace them.
- If you set `CLAUDE_CONFIG_DIR` only in your shell's start-up files, Toko can't see it when opened from Finder.

## Privacy

- Toko doesn't read or store tokens, passwords, cookies or Keychain items.
- It makes no network requests of its own. The official `claude` on your Mac handles sign-in and Refresh, and web pages open in your browser.
- In `~/Library/Application Support/Toko` it keeps limit figures, reset times, session IDs and what it needs to restore your settings.
- From the session files in `~/.claude/projects` it takes only token counts, times and message IDs. It doesn't store any conversation text.

## Uninstall

Don't just drag the app to the Trash: Claude Code's settings would still point to Toko's helper. Run this instead:

```bash
make uninstall ARGS=--dry-run   # see what it would do
make uninstall
```

This quits Toko, takes it off your login items, restores your previous status line, and then deletes the app and its data. Claude Code, your sign-in and your conversations aren't touched. If your settings can't be restored, or a status line of your own runs `toko-helper`, it stops without deleting anything.

The settings backups (`settings.json.toko-backup-*`) are kept. To delete them too, use `make uninstall ARGS=--purge`. If you no longer have the source code, run the copy inside the app:

```bash
~/Applications/Toko.app/Contents/Resources/uninstall.sh
```

## Troubleshooting

| Problem | What to do |
|---|---|
| It says "Connected" but shows no numbers | Press Refresh. For automatic updates, start a new `claude` in Terminal, trust the folder and wait for a response. |
| Toko is running, but its icon isn't in the menu bar | macOS hides icons that don't fit, for example behind the camera. Open Toko again from `~/Applications` or Spotlight to see the panel in a window. |
| Refresh says Claude Code didn't report any limits | Run `claude update` and try again. If that doesn't help, your plan may not provide them. |
| Numbers never update by themselves | Check whether `disableAllHooks` is `true` in `~/.claude/settings.json`. Settings managed by your company can also turn the status line off. |
| Toko no longer opens at login | An update can make macOS forget it. Open Toko once after updating, and it adds itself again. If you turned it off in System Settings > General > Login Items & Extensions, turn it on there. |
| Sign-in didn't finish | Run `claude auth login` in Terminal, then open the panel again. |
| Claude Code wasn't found | Check that `command -v claude` prints a path in Terminal. |
| `swift test` says `plugin for module 'TestingMacros' not found` | This is a [known bug](https://github.com/swiftlang/swift-build/issues/1870) in Swift 6.4 with only the Command Line Tools installed, and `Package.swift` works around it. If it comes back after switching between Xcode and the Command Line Tools, run `swift package purge-cache`. |

## Development

```bash
make test
make clean
```

| Location | Contents |
|---|---|
| `Sources/TokoCore` | All the logic. Depends only on Foundation, so its tests also run on Linux. |
| `Sources/toko-helper` | The small program Claude Code calls |
| `Sources/Toko` | The menu bar item and its panel |
| `Tests/TokoCoreTests` | Unit tests |
| `Tests/TokoIntegrationTests` | Runs the real helper and the real install and uninstall scripts against a stand-in for `claude`. Needs no account or network. |

To add a language, start with `Sources/TokoCore/Language.swift`. Each text is written next to its translation, in calls to `text(…)`.

The tests work in temporary folders. They don't touch your `~/.claude` or an installed Toko.

### Versions

Toko follows [Semantic Versioning](https://semver.org). Nobody types a version in: on every push to `main`, CI works it out from the commit messages since the last release, creates the tag and publishes the release notes.

| Message | Version |
|---|---|
| `feat!: …`, or any type with `!` or a `BREAKING CHANGE:` line | major |
| `feat: …` | minor |
| `fix: …`, also `perf:`, `refactor:` and `revert:` | patch |
| `docs:`, `test:`, `chore:`, `ci:`, `build:`, `style:` | no release |

A change is breaking when people have to do something after updating, such as connecting again or getting a newer macOS.

CI fails on messages in any other form. To have Git check them before you commit, run this once:

```bash
git config core.hooksPath scripts/hooks
```

`scripts/version.sh next` shows what would be released now. A build of anything but a release shows its commit in the **⋯** menu.

## License

[MIT](LICENSE)
