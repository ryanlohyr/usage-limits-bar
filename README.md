# Usage Limits bar

A small macOS menu bar app that shows how much is left on every AI coding account T3 Code
tracks (each Claude account, plus Codex), in one dropdown. The menu bar shows the tightest
limit that still has something left (e.g. `9%`); `–` when nothing has loaded.

## Where the numbers come from

Only from T3 Code's own local server, which already polls every account. The app never calls
Anthropic or OpenAI and never reads any CLI OAuth token.

1. `~/.t3/userdata/server-runtime.json` gives the server origin (re-read on every fetch).
2. `POST <origin>/api/auth/websocket-ticket` with a bearer session token returns a short-lived signed ticket.
3. `ws://<origin>/ws?orchestrationProtocol=2&wsTicket=…`, one RPC request
   `{"_tag":"Request","tag":"server.getConfig",…}`; each enabled provider in the reply's `providers`
   carries `usageLimits.windows` (`label`, `usedPercent`, `resetsAt`). The socket is then closed.

The bearer token is a session with only the `orchestration:read` scope, minted with T3's own CLI
(`~/.t3/bin/t3 auth session issue --scope orchestration:read --label usage-limits-bar …`) the first
time it is needed or when it expires (90 days), and kept at
`~/Library/Application Support/usage-limits-bar/t3-session-token` (mode 0600). That one session row
is the only thing this app writes in T3. To see or revoke it:

```sh
~/.t3/bin/t3 auth session list
```

```sh
~/.t3/bin/t3 auth session revoke --session-id <id>
```

`scripts/t3-usage-limits.mjs` does the same read from Node and prints the accounts as JSON.

## Build, start, stop

```sh
./build.sh             # builds build/UsageLimitsBar.app
./build.sh --install   # builds, installs the LaunchAgent com.ryan.usage-limits-bar and starts it
```

Stop (until next login):

```sh
launchctl bootout gui/$(id -u)/com.ryan.usage-limits-bar
```

Remove from login:

```sh
launchctl bootout gui/$(id -u)/com.ryan.usage-limits-bar; rm ~/Library/LaunchAgents/com.ryan.usage-limits-bar.plist
```

The LaunchAgent starts the app at login and restarts it only if it crashes; Quit in the dropdown
keeps it closed until the next login (or `./build.sh --install`).

Debug flags:

```sh
build/UsageLimitsBar.app/Contents/MacOS/UsageLimitsBar --dump              # persisted + live data as JSON
build/UsageLimitsBar.app/Contents/MacOS/UsageLimitsBar --render out.png    # draws the dropdown to a PNG
```

If Bartender (or the notch) hides the item, drag it into the visible section.

## Behaviour

- Refreshes every 60 s and whenever the dropdown opens.
- If T3 Code is not running or the read fails, the last good numbers stay, dimmed, with
  "T3 Code is not running · last updated <time>". The last good snapshot is kept in
  `~/Library/Application Support/usage-limits-bar/snapshot.json`, so a relaunch is not empty.
- ≤15% left is amber; 0% reads "out". The number is always shown, so colour is never the only signal.

## Fragility

The server protocol is T3 Code Nightly's internal API, not a public one. Likely breakers on an
update: the `orchestrationProtocol` version (now 2; the server answers 426 when it changes), the
`server.getConfig` method name or the `usageLimits` shape, the `websocket-ticket` route, and the
`t3 auth session issue` flags. Unknown fields are ignored; a failed read keeps the last snapshot.
