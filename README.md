# Usage Limits bar

A macOS menu bar item that shows how much quota is left on every AI coding account in
T3 Code: each Claude account and Codex, in one dropdown.

T3 Code's own `/usage-limits` command shows one provider at a time. This shows all of them,
all the time.

```
 ◔ 8%
┌──────────────────────────────────────────────┐
│ Claude  Ultra              resets in 12h 15m │
│ Weekly   ░░░░░░░░░░░░░░░░░░░░░░░░░       out │
│ Fable    ██████████░░░░░░░░░░░░░░░       41% │
│──────────────────────────────────────────────│
│ Claude second  Ultra         resets in 1d 2h │
│ Weekly   ██░░░░░░░░░░░░░░░░░░░░░░░        9% │
│ Fable    ██░░░░░░░░░░░░░░░░░░░░░░░        8% │
│──────────────────────────────────────────────│
│ Codex  ChatGPT Pro          resets in 5d 20h │
│ Weekly   █████████████████████░░░░       87% │
│──────────────────────────────────────────────│
│ Updated just now               Refresh  Quit │
└──────────────────────────────────────────────┘
```

- The number in the menu bar is the tightest limit that still has something left.
- Bars show what is **left**, not what is used. 15% or less turns amber; 0% reads "out".
- It refreshes every minute and whenever you open it.

## Requirements

- macOS 14 or later
- Xcode command line tools (`xcode-select --install`)
- T3 Code installed and running, with its CLI at `~/.t3/bin/t3`

## Install

```sh
git clone https://github.com/ryanlohyr/usage-limits-bar.git
```

```sh
cd usage-limits-bar && ./build.sh --install
```

That builds `build/UsageLimitsBar.app`, registers it to start at login, and starts it.
`./build.sh` without `--install` only builds.

### If the item does not appear

On a Mac with a notch and a full menu bar, new items land behind the notch. Pin this one
near the right edge, then install again to restart it:

```sh
defaults write com.ryan.usage-limits-bar "NSStatusItem Preferred Position Item-0" -float 250
```

A smaller number moves it further right.

## How it works

The numbers come only from T3 Code's local server on your Mac, which already tracks every
account. The app never calls Anthropic or OpenAI and never reads a CLI sign-in token.

1. It reads the server address from `~/.t3/userdata/server-runtime.json`.
2. It asks the server for a short-lived ticket: `POST /api/auth/websocket-ticket`.
3. It opens a WebSocket, sends one `server.getConfig` request, reads each provider's
   `usageLimits`, and closes the socket.

To authenticate, the app creates one read-only session in T3 Code the first time it runs
(scope `orchestration:read`, label `usage-limits-bar`, valid 90 days) and renews it when it
expires. This is the only thing it writes to T3 Code. The session token is kept in
`~/Library/Application Support/usage-limits-bar/t3-session-token`, readable only by you.

See the session:

```sh
~/.t3/bin/t3 auth session list
```

Revoke it:

```sh
~/.t3/bin/t3 auth session revoke --session-id <id>
```

`scripts/t3-usage-limits.mjs` does the same read from Node and prints the accounts as JSON.

## When T3 Code is closed

The last numbers stay on screen, dimmed, with "T3 Code is not running" and the time they
were read. They are also saved to disk, so the app is not empty after a restart.

## Stop and uninstall

Quit from the dropdown keeps it closed until your next login.

Stop it and remove it from login:

```sh
launchctl bootout gui/$(id -u)/com.ryan.usage-limits-bar; rm ~/Library/LaunchAgents/com.ryan.usage-limits-bar.plist
```

Remove its saved data:

```sh
rm -rf ~/Library/Application\ Support/usage-limits-bar
```

## Known limits

- **It reads an internal interface.** T3 Code does not publish this API, so an update can
  break it: the protocol version (now 2), the `server.getConfig` request, the shape of
  `usageLimits`, the ticket route, or the `t3 auth session issue` options. When a read
  fails the app keeps the last numbers; it does not crash.
- **It shows what T3 Code knows.** An account signed in twice appears twice, and a provider
  that reports no limits shows none.
- **Extra quota sources** configured in T3 Code are not shown.

## Debugging

Print the saved and live data as JSON:

```sh
build/UsageLimitsBar.app/Contents/MacOS/UsageLimitsBar --dump
```

Draw the dropdown to an image:

```sh
build/UsageLimitsBar.app/Contents/MacOS/UsageLimitsBar --render out.png
```

Log file: `~/Library/Logs/usage-limits-bar.log`
