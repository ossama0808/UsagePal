# UsagePal

A free Mac menu bar app that shows how much of your Claude Code and Codex limits you have used, whether you will run out before they reset, and which sessions need you.

- **Limits:** session, weekly and per-model limits, with a mark for how much of the window has passed and a run-out time.
- **Sessions:** every Claude Code and Codex session, live status, search, resume, archive and Trash with undo.
- **After a limit:** continue a stopped session by itself when the limit resets, or hand it to the other tool with a summary you can edit first.
- **What used it:** see which sessions, projects and models used each limit (an estimate).
- **Desktop widget:** limits, today, 7 days and sessions on your desktop, in your theme.
- **Breaks:** today's timeline, and optional reminders to rest, eat and stop.
- **Calendar:** meeting reminders, one-click join, and quiet during calls. Reads the Mac's own calendars and never changes them.
- **Shortcut:** ⌃⌥U opens it from any app. You can change it.
- **Prompts:** answer permission requests and questions from a card. Off until you turn it on.
- **History:** 7, 30 and 90 days of tokens and cost at API prices.
- **Themes:** eight, each in light and dark, or matching your Mac.

Requires macOS 15 or later, on Apple silicon or Intel.

## Install

1. Download the DMG from the latest release and drag UsagePal into Applications.
2. Open it. macOS will say it can't check the app, because it isn't signed by Apple.
3. Open System Settings, Privacy & Security, and click **Open Anyway** next to UsagePal. You only do this once.

UsagePal has no window of its own: look for the buoy in the menu bar. It updates itself from this repository, and refuses any update that isn't signed with its own key.

## Privacy

No account, no server, no tracking. UsagePal reads the login Claude Code already saved to ask Anthropic for your limits. It never changes, renews or stores it. Codex limits come from Codex itself. Everything else is read from logs on your Mac. A hand-off to the other tool sends only the text you see and confirm.

UsagePal isn't made by or connected with Anthropic or OpenAI.

## License

MIT. See [LICENSE](LICENSE). Updates use [Sparkle](https://sparkle-project.org), under its own license.

## Build

    swift test                # tests
    scripts/build.sh          # dist/UsagePal.app and a DMG
    scripts/test-update.sh    # proves self-update works and tampered updates are refused
    scripts/release.sh        # signed DMG and update feed in dist/release; publishes nothing

The update key lives in the Keychain of the Mac that made it (account "UsagePal"). Back it up with Sparkle's `generate_keys --account UsagePal -x <file>`. Without it, installed copies can't be updated.
