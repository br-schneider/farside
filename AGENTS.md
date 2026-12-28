# Working on this project

A small, fast replacement for Apple's Screen Sharing app, written in Blood. Read `README.md` first. `AGENTS.local.md`, if present, has machine-specific notes and is never committed.

It started as a test of whether Blood can do the job; `main.blood`, `shim.m` and `test.sh` at the top level are that playback test. If Blood turns out to be the wrong tool, the same app in Swift is still worth building.

## Rules

- This repository is public. No real host names, addresses, account names or screenshots of a real Mac.
- The user types the remote Mac's password into the app. Never ask for it in chat, write it to a file or log it.
- Never fall back to login type 30.
- Run `./app/test.sh` before committing a change to `app/`.

## Plan

Sign in once with the Mac's normal account; full screen with no toolbar; ⌘Tab and ⌘Space go to the remote Mac; the remote display resizes to fit the laptop; automatic reconnect; clipboard and sound. No Windows support, file browser, chat or big settings screen.

## Status

Steps 1 and 2 are done: playback passed on both Macs, and every ⌘ shortcut tested can be captured. The app in `app/` logs in, encrypts, shows the screen and sends input, and was confirmed working by hand against a real Mac mini (M4, macOS 27.3.1) on 2026-12-28, over a direct Tailscale link on a home network. Login and encryption took 0.69 s. The mini sent its full 5120x2880 screen, at 2 to 15 pictures a second over the first minute. That rate depends on how much the screen was changing, so it is not a speed limit.

The native baseline is a bare player used as a speed limit, not Apple's Screen Sharing, which has not been measured.

### Playback on the mini (M4, macOS 27.3.1, 5K 60 Hz display)

| 10 s of 4K60 HEVC 4:4:4 at 50 Mbps | Native baseline | Blood |
|---|---|---|
| Frames per second on the display | 60.00 | 60.00 |
| Gaps over 25 ms | 0 | 0 |
| Decode time, median | 12.3 ms | 12.2 ms |
| Frame arrival to display, median | 52 ms | 46 and 56 ms (two runs) |
| Test key presses received | 475 of 475 | 475 of 475 |
| Key delay, p99 | 6.1 ms | 1.1 and 1.3 ms |
| CPU, share of one core | 13% | 22% and 25% |
| Memory footprint | 223 MB | 259 and 249 MB |

Blood's last frame was compared with the same frame decoded by ffmpeg and is nearly identical (PSNR 53.6 dB).

### Playback on the MacBook (M5, macOS 27.3.1, built-in 120 Hz display, on battery), 2026-12-28

| Same clip | Native baseline (2 runs) | Blood (3 runs) |
|---|---|---|
| Frames per second on the display | 60.00, 60.05 | 60.00, 59.90, 60.00 |
| Longest gap between frames | 25 ms, 25 ms | 50, 33, 25 ms |
| Frames replaced before display | 0, 0 | 1, 1, 0 |
| Frame arrival to display, median | 33, 34 ms | 36, 34, 36 ms |
| Test key presses received | 475 of 475 | 475 of 475 |
| Key delay, p99 | 7.1, 2.1 ms | 4.8, 2.9, 1.4 ms |
| CPU, share of one core | 10% | 21%, 23%, 18% |
| Memory footprint | 181, 180 MB | 214, 214, 184 MB |

Ignore `gaps_over_25ms` on a 120 Hz display: a frame one refresh late is exactly 25.0 ms, so rounding decides whether it counts. The 1920x1080 window is larger than this screen, so macOS shrinks it and the picture is cropped, not scaled. `last-frame.png` shows five bars here instead of six.

### Shortcuts (`keys/`), MacBook, 2026-12-28

| Shortcut | Blood by default | With capture on |
|---|---|---|
| ⌘S, ⌘C, ⌘V, ⌘⇧Z | reaches our code | reaches our code |
| ⌘Q, ⌘W | becomes a quit event | reaches our code |
| ⌘M, ⌘H | minimizes or hides the window | reaches our code |
| ⌘Space, ⌘Tab | taken by macOS | reaches our code |

Capture is two calls, with no change to Blood: swap `NSApp.mainMenu` for an empty menu, and call `PushSymbolicHotKeyMode(kHIHotKeyModeAllDisabled)`. Undo both to release. macOS restores its own shortcuts whenever the app is not in front. The second call needs Accessibility permission and does nothing, silently, without it. The test inherited that from the terminal; the real app must ask for its own. Key presses were synthetic. Not tested: a physical keyboard, Mission Control keys, screenshots, and media keys. The way out is pressing both ⌘ keys together.

### Not covered yet

What the playback test does not cover: network video, packet loss, mouse and scroll input, resizing, full screen, or a session longer than 10 seconds. The key presses were posted inside the process, not typed.

## Run it

`./test.sh` builds and runs the native baseline, then Blood, about 10 seconds each, and opens a window for each. The Blood run saves `last-frame.png`, which should show six colour bars with frame number 599 in the top left. `SPIKE_LOOPS=2 ./test.sh` doubles the length.

`cd keys && blood build keys.main -o ./keys && ./keys` runs the shortcut test, about 15 seconds. Leave the keyboard alone while it runs. It exits 0 if every captured shortcut arrived.

- `main.blood`: window, event loop, and binding each decoded frame with `Window.bind_external`.
- `shim.m`: clip reader, VideoToolbox decoder, measurements, and the native baseline behind `-DNATIVE`.
- `clip444.mp4`: the test clip, 10 s of 3840x2160 60 fps HEVC 4:4:4 at 50 Mbps. Ignored by git (62 MB), so a fresh clone cannot run this test until you make one.

## The app (`app/`)

`./app/test.sh` builds and checks it, about 30 seconds. `./app/app` asks for a Mac's address, account and password. It remembers the first two (`defaults read mac-screen-sharing`); the password stays in memory only.

- `main.blood`: window, frame loop, scaling the picture to fit with black bars.
- `session.m`: connection, encrypted records, zlib picture, cursor, keyboard, mouse, scroll, capture. It reads NSEvents before Blood does, because Blood's typed-text events carry no key code.
- `srp.c`: login type 36 only. It never falls back to type 30, which would show the password to an imposter.
- `fake_mac.py`: stand-in server with its own AES and SRP. Modes `ok`, `wrong`, `imposter`, `tamper`, `weak`.
- `SCREENSHARE_HOST`, `SCREENSHARE_PORT` and `SCREENSHARE_USER` override the defaults. `SCREENSHARE_TEST_PASSWORD` works only for 127.0.0.1.

Parts are adapted from other projects. Keep the credits in `NOTICE` and the file headers.

Not done: High Performance video, matching the display size to the laptop, reconnect, sound, clipboard, saved password, a list of Macs, pinch gestures.

## Setting up a Mac

Needs Apple silicon, macOS 15 or later, and Command Line Tools 16.3 or later. Blood is pinned to 0.0.26 because it has no backward compatibility yet.

```sh
curl -fsSL https://blood-lang.org/install.sh -o /tmp/blood-install.sh
shasum -a 256 /tmp/blood-install.sh
sh /tmp/blood-install.sh --version 0.0.26
```

The script read on 2026-12-28 had SHA-256 `274a4dcb8b763c0f565110f77aa764f26b1d46dd071cbed569ecf195ede8adb3`. It installs only into `~/.blood`, checks the download's checksum, uses no sudo and does not edit shell files. If the hash differs, read the script again before running it.

The language guide is `~/.blood/default/share/skill/SKILL.md`, plus `blood guide <topic>`.

## Next steps

1. High Performance video over UDP, with the display sized to the laptop, then reconnect, sound and clipboard.
2. Compare with Apple's app side by side, at home and on a phone hotspot.

## Protocol references

Apple does not document this protocol. These are reverse-engineered, so check them against a real Mac.

- Best write-up: [Marionette's protocol notes](https://github.com/TuringSoftware/Marionette/blob/46c05fa68e665b038f155c40d884f731fa794669/Docs/protocol/apple-screen-sharing.md). Its code under `Packages/` is Apache 2.0, except `SwiftVNCClient`; the app as a whole is GPL 3.
- MIT-licensed: [rootshell-vnc](https://github.com/kitknox/rootshell-vnc) and [remotex](https://github.com/andrewtheguy/remotex), since renamed zdesk.
- [iShareScreen](https://github.com/renegadelink/iShareScreen) is AGPL. Marionette used it only as documentation.

Points that shape the design, from Marionette's notes unless marked:

- Login is SRP (type 36) or Diffie-Hellman (type 30), then an AES-128-CBC encrypted connection on TCP 5900.
- High Performance video is HEVC 4:4:4 in SRTP on UDP 5901 (5902 for a second display), with sound on 5900. The Mac never resends lost packets.
- The client can cap the bitrate. The full profile bottoms out around 20 Mbps; a constrained profile tops out at 6 Mbps.
- Media goes straight to the address the TCP connection came from, so High Performance does not work through an SSH tunnel or proxy. It does work over Tailscale.
- On a type 36 login, send the type byte and first message in a single write. Splitting them can send macOS 15.6 into a loop that blocks later logins until its screen sharing service is restarted.
- Blood's `bind_external` takes 8-bit BGRA or RGBA pixel buffers only, so no HDR (read in Blood's source).
- Blood's own cryptography is unaudited, and this app handles a Mac's account password, so login and encryption use Apple's CommonCrypto plus the small SRP implementation in `app/srp.c`.

## Testing against a real Mac

- Only one High Performance session can be open at a time, so quit Apple's Screen Sharing first. The remote Mac's monitor goes dark during one.
- Useful log on the remote Mac: `/usr/bin/log show --last 5m --info --predicate 'process == "screensharingd" OR process == "ScreensharingAgent"'`

## Other apps, checked 2026-12-28

- TailRemote: 19k stars, needs its own host app on the remote Mac.
- OpenScreens: Swift, also uses the Mac's built-in server, now covers Windows, Linux and SFTP too.
- Echo: clean Swift app for your own Macs, must be installed on both.
- BloodDesk: written in Blood, Mac listed as coming soon, needs a host app.
