<img src="design/icon-preview.png" width="128" alt="Presence icon">

# Presence

A tiny macOS menubar app that tells your website when you're at your computer.

It posts a heartbeat to an endpoint you control. Your site reads that and
renders something like:

> I'm currently **online** in Ghostty.

> I'm currently **away** — in a call.

> I'm currently **offline**, last online 2 hours ago.

Think of it as a self-hosted Discord status, without needing Discord.

<img src="https://img.shields.io/badge/macOS-13%2B-black" alt="macOS 13+"> <img src="https://img.shields.io/badge/Swift-6.0-orange" alt="Swift 6.0">

## How it works

The app checks your local state every few seconds — free, nothing leaves the
machine — and POSTs to your endpoint only when something worth saying happens:

```json
{ "afk": false, "app": "Ghostty", "ttl": 300 }
```

- **`afk`** is true after 5 minutes without a keypress or mouse movement
  (`CGEventSource`, physical input only, so a long build or a film still reads
  as away) — or **immediately** when you lock the screen, the screensaver
  starts, or the displays sleep.
- **`app`** is the frontmost application's name, via `NSWorkspace`. This needs
  **no Accessibility permission** — that's only required for window _titles_.
  It's left out while you're away, and filtered by your [app rules](#privacy).
- **`ttl`** is how many seconds the server should trust this beat. The app
  sets it, because only the app knows when it'll next beat.

It beats:

- **on a change** — you sat down, walked off, locked the screen, joined a call —
  so the site reacts in seconds;
- **every 60 seconds** while active, to keep the TTL topped up, and every 3
  minutes while away, since nothing about an idle Mac is changing;
- **on failure**, after 5s, 10s, 20s… so a wake that beats Wi-Fi back costs
  seconds, not a whole interval. When the network returns it retries at once.

App switches don't trigger a beat — they'd multiply writes for little gain.
The new app rides along with the next regular beat.

The app also sends explicit offline beats on **sleep**, **quit**, **pause**
and **logout**:

```json
{ "offline": true }
```

Sleep is the tricky one: macOS will happily suspend the machine before an
async request leaves it. Presence registers with IOKit and holds sleep (for up
to 5 seconds) until the offline beat is sent. The TTL is only there to catch
what explicit beats can't — a crash, a dead network, a yanked cable.

### Why the heartbeat is slow

60 seconds is deliberate. Because changes and clean shutdowns are reported
explicitly, a faster heartbeat buys you almost no accuracy — it only narrows
the window on crashes. Meanwhile the cost is linear:

| Heartbeat | Writes/month (active 24/7) |
| --------- | -------------------------- |
| 30s       | 86,400                     |
| **60s**   | **43,200**                 |
| 120s      | 21,600                     |
| 300s      | 8,640                      |

Real numbers are lower, since away time beats a third as often. On a metered
store like Upstash's free tier (500k commands/month), that's the difference
between comfortable and constantly watching the meter. Change it with
`interval` in the config if you disagree (15–600 seconds).

## Setup

### 1. Install the app

Download the `.dmg` from the
[latest release](https://github.com/dk-e/presence/releases/latest), open it, and
drag Presence into Applications.

<img src="design/dmg-preview.png" width="480" alt="The Presence installer window">

Release builds are universal (Apple silicon and Intel) but not notarised —
that needs a paid Apple Developer ID. So the first launch is blocked: open
**System Settings → Privacy & Security**, scroll down, and choose
**Open Anyway**. (Right-click → Open no longer works for this since macOS 15.)
Or clear the quarantine flag yourself:

```bash
xattr -dr com.apple.quarantine /Applications/Presence.app
```

Or build it yourself:

```bash
git clone https://github.com/dk-e/presence.git
cd presence
./scripts/bundle.sh
```

This builds a universal release binary and wraps it in
`/Applications/Presence.app`, restarting it if it was running. Options:

```bash
./scripts/bundle.sh ~/Applications/Presence.app   # install elsewhere
BUNDLE_ID=com.you.presence ./scripts/bundle.sh    # your own identity
```

Set `BUNDLE_ID` if you're not me: it's what macOS keys Keychain and login item
approvals on. The bundle is ad-hoc signed and marked `LSUIElement`, so it lives
in the menubar only — no dock icon, no app switcher entry.

### 2. Configure it

Create `~/.config/presence/config.json` (**Open Config Folder** in the menu
gets you there):

```json
{
  "endpoint": "https://example.com/api/presence",
  "secret": "..."
}
```

Generate the secret with `openssl rand -hex 32`, and lock the file down:

```bash
chmod 600 ~/.config/presence/config.json
```

Or keep the secret out of the file entirely: leave `secret` out and put it in
the Keychain instead.

```bash
security add-generic-password -s presence -a secret -w
```

macOS asks whether Presence may read it — choose **Always Allow**. A self-built
app changes identity on every rebuild, so expect the prompt again after
rebuilding.

Edits to the config take effect as soon as you save. Everything optional:

```json
{
  "endpoint": "https://example.com/api/presence",
  "secret": "...",
  "device": "macbook",
  "interval": 60,
  "apps": {
    "mode": "deny",
    "list": ["1Password", "com.apple.Notes"],
    "rename": { "Code": "VS Code" }
  },
  "report": {
    "calls": true,
    "focus": true,
    "ignoreMicrophone": ["com.example.dictation"]
  }
}
```

| Key        | Default | What it does                                                    |
| ---------- | ------- | --------------------------------------------------------------- |
| `device`   | none    | Names this Mac, if you run Presence on more than one            |
| `interval` | `60`    | Seconds between beats while active (15–600)                     |
| `apps`     | show all| Which apps are broadcast, and as what — see [Privacy](#privacy) |
| `report`   | all off | Extra signals — see [Calls and Focus](#calls-and-focus)         |

Config lives in a file rather than environment variables on purpose: an app
launched from Finder or at login doesn't inherit your shell. For development,
`PRESENCE_CONFIG=/path/to/test.json swift run` points a build elsewhere.

### 3. Build the endpoint

Two complete examples, both with the same API:

- **`examples/nextjs-route.ts`** — a Next.js route handler on Upstash Redis.
  Drop it in at `app/api/presence/route.ts`. It needs:

  ```
  UPSTASH_REDIS_REST_URL=
  UPSTASH_REDIS_REST_TOKEN=
  PRESENCE_SECRET=          # must match your config
  ```

- **`examples/cloudflare/`** — a Cloudflare Worker on a Durable Object.
  `npx wrangler deploy`, then `npx wrangler secret put PRESENCE_SECRET`. Not KV:
  its free tier allows 1,000 writes a day and a 60s heartbeat needs 1,440.

`POST` is bearer-authenticated; `GET` is public and returns:

```json
{ "status": "online",  "app": "Ghostty", "lastSeen": null, "device": null }
{ "status": "idle",    "app": null,      "lastSeen": null, "call": true, "device": null }
{ "status": "offline", "app": null,      "lastSeen": 1788647314719, "device": null }
```

`call` and `focus` appear only if the Mac reports them. With several Macs, the
most active one wins and `device` says which. `lastSeen` is a raw epoch, not a
formatted string, so the client can render it in the visitor's own clock and
it stays correct as their tab ages.

Details worth keeping if you write your own backend:

- **Trust the client's `ttl`, within bounds.** The examples clamp it to
  30–3600s and fall back to 300 for beats without one.
- **Store liveness and last-seen together.** Deriving "online" from the age of
  a timestamp, rather than from whether a key exists, means one command per
  read and per write instead of two. On a per-command biller that halves your
  spend. The examples keep one hash field per device, so multiple Macs are
  still one command each way.
- **Cache the read.** Read volume scales with your traffic, which you don't
  control. The examples send `s-maxage=30` so a CDN answers most requests, and
  cache in memory for whatever gets through.
- **Treat `app` as untrusted text.** It ends up on a public page. The examples
  strip control and bidi-override characters and cap the length.
- **Compare the secret in constant time.**

### 4. Render it

Any client that polls `GET /api/presence` will do. A React example:

```tsx
const { data } = useSWR("/api/presence", fetcher, { refreshInterval: 30_000 });

// data: { status: "online" | "idle" | "offline", app, lastSeen, call?, focus?, device }
```

There's no point polling faster than your server-side cache.

### 5. Keep it running

Tick **Launch at Login** in the menu. If macOS wants approval it'll say so in
the menu; approve it under System Settings → General → Login Items.

Quitting from the menu stays quit until your next login — nothing relaunches
it behind your back.

#### Upgrading from 1.0

1.0 used a LaunchAgent. Remove it before enabling Launch at Login, or you'll
get two copies:

```bash
launchctl bootout gui/$UID/my.dann.presence
rm ~/Library/LaunchAgents/my.dann.presence.plist
```

The examples also moved from a `presence` string key to a `presence:devices`
hash, so last-seen starts fresh after upgrading the endpoint. The old key
expires by itself. The endpoints still accept beats from the 1.0 app, so you
can upgrade the server and the app in either order.

## Privacy

`app` broadcasts your frontmost application to anyone loading your site. The
menu shows exactly what's being shared ("Sharing: Ghostty"), and `apps` in the
config controls it:

```json
"apps": {
  "mode": "allow",
  "list": ["Ghostty", "Xcode", "com.figma.Desktop"],
  "rename": { "Code": "VS Code" }
}
```

- **`deny`** (the default) shows everything except what's listed.
- **`allow`** shows only what's listed. You still appear online with
  everything else — just without an app.
- Entries match the display name or the bundle ID, ignoring case. Bundle IDs
  are sturdier: they don't change with your language or a rebrand. Find one
  with `osascript -e 'id of app "Notes"'`.
- **`rename`** applies after filtering.

To go dark:

- **Broadcasting** off marks you offline immediately and stays off across
  restarts until you switch it back on.
- **Pause** marks you offline for 30 minutes, an hour, four hours, or until
  midnight, then resumes on its own.

## Calls and Focus

Both are off by default, and each is a yes/no — never which app or which mode.

**`report.calls`** sets `call: true` while the camera is on, or while
something holds the microphone for more than 15 seconds. On macOS 14+ the
microphone check knows which app is recording, so dictation tools don't count:
Superwhisper and Apple's own dictation and Siri are ignored out of the box, and
`report.ignoreMicrophone` takes more bundle IDs. On macOS 13 any microphone use
counts. No permission is needed — Presence only asks whether a device is busy,
never listens.

**`report.focus`** sets `focus: true` while a Focus mode is on. macOS has no
reliable public way to read this, so Presence tries two:

1. The Focus Status API. macOS asks once for permission, but may refuse it to
   apps without Apple-issued entitlements.
2. `~/Library/DoNotDisturb/DB/Assertions.json`, which records Focus modes
   switched on by hand (not scheduled ones). Reading it needs
   **Full Disk Access** for Presence, under System Settings → Privacy &
   Security.

If neither works the menu says "Focus unreadable" and `focus` is never sent as
true.

## Troubleshooting

The menubar reports the real state, so read it first:

| Menubar says                                  | Meaning                                              |
| --------------------------------------------- | ---------------------------------------------------- |
| `No config at ~/.config/presence/config.json` | No config file                                       |
| `Config error: missing "endpoint"`            | The file parsed, but something's wrong — it says what|
| `No secret in config or Keychain`             | Neither `secret` nor a Keychain item was found       |
| `Rejected — check the secret`                 | 401 — the secret doesn't match `PRESENCE_SECRET`     |
| `Error 404`                                   | The endpoint isn't deployed at that URL              |
| `Unreachable — retrying`                      | No network, or the host is down; it's backing off    |
| `Online` / `Idle`                             | Working — "Last sent" says when it last got through  |

Running `Presence` from a terminal appears to hang. It hasn't — a menubar app
runs an AppKit event loop that never returns. Ctrl-C quits it cleanly,
offline beat included.

## Development

```bash
swift test       # config, app filtering, scheduling, wire format
swift build
PRESENCE_CONFIG=/tmp/test.json .build/debug/Presence
```

The icon and the installer background are drawn in code by
`design/render.swift`. Edit it, then regenerate `Resources/`:

```bash
swift design/render.swift
```

To build the installer locally (needs `python3`; `dmgbuild` is installed into
a private venv under `.build/`):

```bash
./scripts/dmg.sh                  # → dist/Presence-<version>.dmg
```

Pushing a `v*` tag builds the app, the DMG and a zip, and attaches them to a
GitHub release.

## Licence

MIT
