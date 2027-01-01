# Working on Farside

Called Mac Screen Sharing until 2026-12-28, and its sender Fast Screen Host. Only the visible names changed, and on 2026-12-29 the bundle identifiers. The signing certificate for local builds, `~/.config/mac-screen-sharing`, the settings name, the pairing salt and the virtual display's name keep the old ones, because permissions, pairings and macOS's display records depend on them. `icon/icon.swift` draws the icon; both build scripts copy `icon/Farside.icns` in.

A small, fast replacement for Apple's Screen Sharing app, partly written in Blood. Read `README.md` first. If `AGENTS.local.md` is present, read it too: it has machine-specific notes and is never committed.

It started as a test of whether Blood can do the job; `main.blood`, `shim.m` and `test.sh` at the top level are that playback test. If Blood turns out to be the wrong tool, the same app in Swift is still worth building.

## Rules

- This repository is public. No real host names, addresses, account names or screenshots of a real Mac.
- The user types the remote Mac's password into the app. Never ask for it in chat, write it to a file or log it.
- Never fall back to login type 30.
- Run `./app/test.sh` before committing a change to `app/`.

## Plan

Sign in once with the Mac's normal account; full screen with no toolbar; ⌘Tab and ⌘Space go to the remote Mac; the remote display resizes to fit the laptop; automatic reconnect; clipboard and sound. No Windows support, file browser, chat or big settings screen.

## Status

First released on 2026-12-29, now 0.1.5 (2026-12-31): two signed apps, Farside and Farside Host, that update themselves. The current numbers are under "Against Apple's app again, final version" and "Against Parsec"; everything before those is history. What's left is under "Next steps" and "Releases and updates".

How it started: playback passed on both Macs, and every ⌘ shortcut tested can be captured. The app in `app/` logs in, encrypts, shows the screen and sends input, and was confirmed working by hand against a real Mac mini (M4, macOS 27.3.1) on 2026-12-28, over a direct Tailscale link on a home network. Login and encryption took 0.69 s. The mini sent its full 5120x2880 screen, at 2 to 15 pictures a second over the first minute. That rate depends on how much the screen was changing, so it is not a speed limit.

The native baseline in the next two tables is a bare player used as a speed limit, not Apple's Screen Sharing.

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

Capture is two parts, with no change to Blood: the menu bar ignores its own shortcuts, and `PushSymbolicHotKeyMode(kHIHotKeyModeAllDisabled)` stops the system's. macOS restores its own shortcuts whenever the app is not in front. The second call needs Accessibility permission and does nothing, silently, without it. The test inherited that from the terminal; the real app must ask for its own. Key presses were synthetic. Not tested: screenshots and media keys. The way out is pressing both ⌘ keys together.

**The menu stays, 2026-12-30.** Up to 0.1.3 the app swapped in an empty menu while capturing, so Check for Updates flashed up and vanished. Apple's guidelines say to keep the same menu items visible. `keep_menu_usable` in `app/session.m` now leaves the menu alone and makes `performKeyEquivalent:` answer no for the menu bar and everything in it. Blood calls that method on each submenu directly, so blocking only the main menu isn't enough. An open menu or another Farside window takes the keyboard back until it closes. macOS leaves no window with the keyboard after an alert closes, so `take_keyboard_back` gives it to ours. Without that, Brett's shortcuts stopped after he closed the update window. Posting events to our own process missed it; key presses posted at `kCGHIDEventTap` with a real menu and alert showed it. Brett confirmed the fix on the MacBook on 2026-12-31. It shipped in 0.1.4.

**Keys macOS drops, 2026-12-30.** With capture on, the Mission Control (160), Launchpad (131) and Spotlight (177) keys reach no app at all: macOS drops them after the session event taps. `catch_dropped_keys` in `app/session.m` takes them from a tap that is only on while capturing and has its own thread. Brett confirmed F3 and F4 with a real MacBook keyboard. Volume, brightness and playback keys stay on the Mac you sit at.

**Shift missed and keys stuck, 2026-12-31.** Brett couldn't type a password with a capital at the mini's lock screen, and the mini thought left Control and Option were held with nobody connected. Host let macOS fill in which modifiers were held, and macOS only knows once the key before has taken effect. Keys that arrive together, as they do after a Wi-Fi pause, are too quick for it. Tried on the MacBook with Shift and the release of F20, 20 rounds: the next key missed Shift 20 times, and Shift was left stuck 11 times. Host now says which are held on every key, click and scroll (`post` in `fast/host.swift`): 0 and 0, also when a key was already stuck. `app/test.sh` checks what Host decides, not what macOS does with it. Shipped in 0.1.5, and Brett confirmed it at the mini's lock screen the same day. If keys are stuck on an older Host, pressing and releasing each of them through Farside clears them: that got Brett in. How the mini's two keys got stuck wasn't seen happening.

**The permission.** Capture and the tap both need Accessibility, which macOS 27 calls System & App Protection Override. Without it everything else works and ⌘Tab and F3 quietly stay on this Mac, which is what happened on Brett's MacBook after the identifiers changed. The app now asks before the first connection (`set_up_shortcuts`), carries on by itself once it's allowed, and says so in the window title if it was skipped. Brett went through it on the MacBook with the permission turned off first, and it worked. The title note hasn't been seen on a real connection.

### Delay on a real session, 2026-12-28

`bench/run.sh SSH_HOST PID` scores any screen sharing window from the outside: it moves the pointer and times the change on this screen through macOS screen capture. The capture adds the same small delay to every app, so compare results with each other only. M4 mini at 5120x2880 to M5 MacBook, Tailscale on a home network, 8 ms ping.

| | `app/`, Standard mode | Apple's Screen Sharing, High Performance (3840x2160 virtual display) |
|---|---|---|
| Pointer to picture, still screen | median 82 ms, best 59, p95 172 | median 57 ms, best 48, p95 64 |
| Pointer to picture, moving screen | median 83 ms, best 71, p95 98 | median 57 ms, best 47, p95 64 |
| New pictures a second, of 60 sent | 58.3, longest gap 41 ms | 58.7, longest gap 34 ms |

One run of 40 trials each, with only a 720 pt square changing. Full-screen motion is not measured.

### Our own sender (`fast/`), both ends on the M5 MacBook, 2026-12-28

`fast/host.swift` captures, encodes (HEVC 4:4:4) and sends over an encrypted UDP link (`link.swift`) that resends lost packets; `fast/viewer.swift` is a bare viewer. `fast/build.sh` builds and signs both. Tested with a 3024x1964 120 Hz virtual display and the sender's own test square. **There is no network in these numbers, and the test square skips real input injection, so they are not comparable with the table above.**

| | No loss | 5% of packets dropped |
|---|---|---|
| Delay, still screen | median 41 ms, p95 55 | median 56 ms, p95 81 |
| Delay, moving screen | median 36 ms, p95 44 | median 55 ms, p95 74 |
| Pictures shown a second | 74 to 85 | about 76 |

A wrong key is refused by both ends. One run each.

Over the real network (M4 mini to M5 MacBook, Tailscale), still using the sender's own test square, while an Apple High Performance session was open on the same mini:

| Bitrate target | Delay, still screen | Delay, moving screen | Pictures a second, of 60 sent |
|---|---|---|---|
| 60 Mbps | median 65 ms, p95 73 | median 62 ms, p95 74 | 58.9 |
| 25 Mbps | median 56 ms, p95 66 | median 55 ms, p95 64 | 59.1 |

Those runs were a tie with Apple's 57 ms.

**Fair comparison** (`bench/run.sh`, real input injection, the same separate square app, no Apple session open, 25 Mbps, 3024x1964 virtual display). One run of 40 trials per row:

| Sender and viewer | Still screen | Moving screen |
|---|---|---|
| Apple, High Performance | median 57 ms, p95 64 | median 57 ms, p95 64 |
| Ours, real-time encoder mode on | median 64 ms, p95 75 | median 70 ms, p95 76 |
| Ours, off | median 58 ms, p95 68 | median 54 ms, p95 65 |
| Ours, off, and off in the decoder too | median 52 ms, p95 63 | median 53 ms, p95 60 |

The last row leads by 4 to 5 ms in one run on one network, and runs vary by a few ms, so repeat it, alternating the two apps, before claiming it anywhere. Resolutions differ too: Apple sent 3840x2160.

Where the time goes in the last row (medians): encode 11 ms, captured to fully received 20 ms, decode 9 ms, decoded to screen 5 ms. The rest is input reaching the mini and the mini drawing.

**Keep `kVTCompressionPropertyKey_RealTime` off.** With it on, the M4's encoder goes from 13 to 23 ms a frame after 5 to 10 seconds of light work and stays there; off, it held 11 ms in every run (two 17 s runs each way, `host --selftest`). Things that did not matter: App Nap, where the pointer is, capture format, colour conversion, frame timestamps. A higher expected frame rate only delays it. Extra encoding work made it worse.

**120 pictures a second and lost data** (same method, square drawing at 120, one run of 20 trials per row). The viewer throws packets away on arrival to stand in for a bad network; real loss comes in bursts and may behave differently.

| | Still screen | Moving screen | New pictures a second, of 120 sent |
|---|---|---|---|
| No loss | median 57 ms, p95 76 | median 51 ms, p95 63 | 114 |
| No loss, repeat | median 61 ms, p95 130 | median 47 ms, p95 56 | 116 |
| 5% loss, resends only | median 75 ms, p95 181 | median 84 ms, p95 132 | 51 |
| 5% loss, with spare packets | median 60 ms, p95 90 | median 49 ms, p95 62 | 110 |

`spare/` rebuilds lost packets from spares (Reed-Solomon, in Blood; `fast/spare.swift` hands it the packets); the sender adds them only when the viewer reports loss. 
**Apple's app on the same 120 test**, High Performance, two runs of 25 trials back to back: still screen median 48 then 64 ms, moving screen 52 then 61 ms, 60.0 and 59.7 new pictures a second of 120 sent. So on delay the two apps are level: Apple's own spread covers ours. The frame rate difference is real and repeated.

(The Apple comparisons in this section are from an earlier build. Newer ones: "Against Apple's app again".)

**Both apps with 5% of packets really dropped** (`bench/badnet.sh`, on the viewing Mac, random loss on everything arriving from the mini; ping confirmed 5.0% before and 4.5% after). Two runs of 20 trials each, square drawing at 120:

| | Delay, still screen | Delay, moving screen | New pictures a second |
|---|---|---|---|
| Apple, High Performance | median 88 and 105 ms | median 271 and 534 ms, 13 of 40 never seen within a second | 0.5 and 1.0 |
| Ours | median 60 and 54 ms | median 52 and 52 ms, none missed | 110 and 104 |

**The same with 1% dropped** (ping measured 0.7% before and 1.0% after), two runs of 20 trials each:

| | Delay, still screen | Delay, moving screen | New pictures a second | Longest freeze |
|---|---|---|---|---|
| Apple, High Performance | median 48 and 51 ms | median 52 and 53 ms, p95 122 and 128 | 56 and 45 | 158 and 942 ms |
| Ours | median 56 and 62 ms | median 52 and 52 ms, p95 61 and 60 | 112 and 114 | 53 and 54 ms |

So at 1% Apple's app mostly copes: typical delay is level (Apple's is lower on a still screen), and the difference is frame rate and stalls. The collapse is a 5% result; do not describe it as ordinary Wi-Fi.

**The same with 2% dropped** (500 pings each side lost 2.8% before and 1.0% after, sampling noise around 2%), two runs of 20 trials each:

| | Delay, still screen | Delay, moving screen | New pictures a second | Longest freeze |
|---|---|---|---|---|
| Apple, High Performance | median 50 and 75 ms | median 55 and 216 ms, p95 211 and 477 | 35 and 7 | 224 and 643 ms |
| Ours | median 57 and 55 ms | median 49 and 50 ms, p95 58 and 59 | 113 and 110 | 32 and 36 ms |

**Resend storms, fixed on a simulated link.** In the 1% run, between the two timed runs, our viewer asked for about 9,600 resends in 4 seconds. Cause, reproduced with `viewer --narrow` and `host --flash`: the sender always sent at up to 245 Mbps and answered resends in one burst, so on a link that could not keep up each repair caused more loss. Now everything big goes through one queue whose speed falls when over 12% is lost and climbs back after, repairs are not repeated within 15 ms, and pictures are skipped when over 20 ms is already waiting. Both ends on one Mac, noise flashing over the whole screen, 10 seconds each:

| | Resends asked for, before | after | Pictures shown a second, before | after |
|---|---|---|---|---|
| No loss | 0 | 0 | about 118 | about 110 |
| 5% loss | 280 | 580 | about 120 | about 111 |
| 1% loss, 150 Mbps link | 16,230 | 2,495 | about 95 | about 108 |
| 2% loss, 60 Mbps link | 45,811 | 4,860 | about 63 | about 72 |

On the real link, no loss, one run of 20 trials: still 51 ms, moving 48 ms, 115 pictures a second, no resends, none skipped. The Apple comparisons above were run before this change. It has not been retested with real packet loss.

At 5%, Apple's delays are if anything flattering: a change that arrived late was sometimes counted for the next trial (hence its "best" of 1 to 6 ms). Limits: one Mac pair, one network, random rather than bursty loss.

The still-screen delay is worse and more variable than the moving one, cause unknown. It is inside Apple's range.

First picture after connecting: 196 to 308 ms in seven tries, no resends, after spreading a full picture's packets out. Sent in one burst it overflowed the link and caused about 1,000 resends.

On a Mac with a 60 Hz monitor, `CADisplayLink` ticked at 60 even on a 120 Hz virtual display when that display sat beside the monitor, so the test square uses a timer. That isn't how Farside Host works now: it makes its display the main one and mirrors the monitor to it. Checked that way on 2026-12-29 with the 60 Hz monitor plugged in and a viewer connected: `CADisplayLink` ticked 119.8 and 119.9 times a second (`bench/ticks.swift`), and Chrome drew 120.0 frames a second (`requestAnimationFrame`, 3 seconds). So ordinary apps draw at 120, not only the test square.

Lessons: ask for a resend only when later packets have passed the hole (asking after 3 ms of silence resent 30,000 packets that were merely late). Give each virtual display a random serial number: one left by a killed process lingers, and macOS refuses a second with the same serial.

### The M4's encoder alone (`bench/encoder.swift`), 2026-12-28

At 3024x1964, HEVC 4:4:4, real-time, no frame reordering, synthetic scrolling text: median 8.2 ms at 60 fps (p95 16.8) and 8.0 ms at 120 fps (p95 21.5), nothing dropped. VideoToolbox's low-latency rate control was slower (17 ms at 60 fps) and could not keep up with 120. Capture, network, decode and display are not included.

### Scrolls shown before the picture arrives (`predict/`), mini to MacBook, 2026-12-28

The viewer moves the scrolling area itself the moment you scroll, then corrects it when the real picture comes. The decisions are in Blood (`predict/predict.blood`); `fast/ahead.swift` feeds it and `fast/player.swift` draws. The sender helps in two ways a viewer alone can't: it says which area scrolls under the pointer (Accessibility, `fast/scene.swift`, 10 times a second, 1 to 2 ms each) and when it carried out each scroll.

It works because scrolling is exact: in TextEdit and Chrome, 14 of 14 single steps and a 3,210-pixel smooth scroll moved exactly as far as asked.

From the scroll being sent to it being on screen here, median ms (95% within), two or three runs each. "Wrong" is a shown picture that was somewhere the page never was, judged by a separate brute-force comparison, not by the engine.

| | Off | On |
|---|---|---|
| TextEdit, single steps | 65, 74 | 16, 19 |
| TextEdit, smooth scroll | 88, 103 (165, 209) | 20, 22, 22 (27 to 32) |
| Website with fixed header and sidebar, smooth scroll | 73 (94) | 20, 21, 22 (30, 31) |
| Wrong pictures, final build, normal link | | 0 of 628 website, 0 of 576 TextEdit |

With 5% loss and 0.4 s of silence in every 1.5 s, TextEdit: 21 ms, 1 wrong picture of 544, by 2 pixels. The same test on the website doesn't count: the ruler lost track there even with prediction off.

- Before the sender reported when scrolls were carried out, one Wi-Fi stall gave 102 wrong pictures of 234. That version is gone, but it shows where the risk is.
- Newly revealed rows are a plain strip in the page's colours until the picture arrives. Brett found the first version glitchy in Linear. Recreated with a list inside a page (`bench/scroll-list.py`): a flick blanked up to 932 of the list's 1,526 rows of pixels. The page is now moved ahead by at most an eighth of the area, or 180 pixels if that's more, but never over a third; the same flicks blank 190.
- That limit costs delay in fast scrolls: up to 166 ms (95%) in a flick, and 29 ms instead of 22 (95% within 106) in TextEdit's smooth scroll. Then pictures land between two scroll positions, which `bench/scroll.swift` counts as wrong.
- In 5 flicks after the fix, 4 small backward jumps, at most 16 pixels. Cause not known; none in 5 earlier flicks.
- Pages with their own scrolling lists only say that the whole window scrolls, so the first scroll is never predicted: it shows which part moves. The same happens when the pointer moves over a part that stayed put.
- The table above is from before these changes. Later runs in the same evening showed 3 to 5 ms on both the old and new versions, so the screen timing varies between sessions; don't quote those.
- Chrome doesn't say how long a page is, so scrolling past the end can slide the page and snap it back, once, until a scroll that way works again. TextEdit does say, and doesn't do this.
- Asking about Chrome's page turns on its accessibility mode, which may slow it. No effect seen in four runs, but the Wi-Fi was noisy.
- Not tested: Safari, Electron apps, trackpad momentum by hand, zoomed pages, sideways scrolling (never predicted), windows overlapping the scrolling area, a really distant Mac.
- **Off by default since 2026-12-28.** Brett compared it with Apple's app in Linear and still saw blank flashes after the fix. Rows the viewer has never seen can only be blank, so this can be reduced but not removed. `SCREENSHARE_PREDICTION=1` turns it on. Measure with `bench/scroll.swift`, piping in `bench/scroll-page.sh text|web|site` run on the other Mac (`winat.swift` built there as `/tmp/screenshare-bench/winat`).
- Not a new idea: Mosh does it for text, a 2008 paper by Lange and Dinda for remote displays, and there are patents, including on scrolling (US 9558013). Get those looked at before selling anything.

### Jumpy flicks, prediction off, mini to MacBook, 2026-12-28

Brett saw big flicks jump in Linear. Both Macs were on Wi-Fi, on the same channel. The cause was the link pausing for up to about 0.15 s at a time, both ways: in good flicks scrolls reached the mini in 3 to 4 ms, in bad ones up to 160 ms. It wasn't bandwidth (a plain test on UDP 60001 carried 150 Mbps with no loss), refused packets, or the encoder. In one of Brett's own sessions the sender also cut itself from 240 to 18 Mbps and took about 12 s to recover; the next section fixes that.

The code made each pause worse by applying every late scroll at once and showing only the newest of the late pictures. Now the sender spreads late scrolls over a few steps and the viewer shows late pictures in a few steps. Nothing is added when nothing is late.

With the same artificial 120 ms pause every 450 ms, five flicks each: biggest jump 360 to 664 px before, 154 to 284 after; pictures shown per flick 58 to 88 before, 80 to 108 after. Jumps over 150 px were about as common (15 and 13 in all). `--leap` on the sender and `leap` in `bench/scroll.swift` bring back the old behaviour. The "longest wait" that `bench/scroll.swift` prints can include the still moment after a flick, so don't quote it.

Not known: what makes the Wi-Fi pause (the AirDrop radio is a suspect, untested), and whether Apple's app has the same pauses.

### Speed control (`pace/`), mini to MacBook, 2026-12-28

Five times a second the viewer reports what it lost, and the sender decides how fast it may send. The old rule cut the speed by 40% on every bad report and climbed back 8% at a time, so a few short Wi-Fi pauses looked like a link that was too slow. The new rule, in Blood (`pace/pace.blood`), remembers what the link carried a moment ago. Loss at a speed that just worked is a pause: ease off once, then go straight back. Loss above that, or four bad reports in a row, is a slow link: cut, and climb carefully.

`cd pace && blood test` runs both rules against simulated links. Share of pictures shown, old then new:

| Simulated link | Old | New |
| --- | --- | --- |
| Fast, 0.12 s pause about every 1.5 s | 60% | 100% |
| Fast, 5% loss and 0.4 s pause about every 1.1 s | 27% | 89% |
| 50 Mbps | 56% | 60% |
| 50 Mbps, 2% loss and 0.12 s pauses | 30% | 57% |

On slow links the new rule loses 1 to 3 points more packets than the old one.

On the real link, with 5% loss and 0.4 s of silence in every 1.5 s, five flicks showed 160 pictures with the old rule and 302 with the new one (lowest speed 15 and 27 Mbps). With 0.12 s blackouts (`drop` in `bench/scroll.swift`) the old rule ended at 48 Mbps after touching 35; the new one kept returning to 240. One run each, so treat the exact figures as rough. A link that really is slow was only simulated.

### Far away, simulated, mini to MacBook, 2026-12-28

`bench/far.c` is a relay on the viewing Mac that adds delay, jitter and loss in both directions; no admin password needed. `bench/far.swift` watches a page that never stops scrolling at 120. Runs of 8 to 9 seconds with a 240 ms round trip, over the real Wi-Fi, which sometimes lost packets of its own.

- 1.5% loss: 113 to 117 pictures a second. Longest gap 29, 38 and 258 ms.
- 2% loss and 12 ms jitter: 98 to 102 a second. Longest gap 40, 40 and 315 ms.
- 5% loss and 12 ms jitter: 99 to 119 a second in three runs, longest gap 36 to 64 ms. A fourth froze for 3.6 s while the Wi-Fi itself lost thousands of packets.
- Slow links: next section.

A picture takes about 140 to 150 ms to get here, and an answer to input 250 ms: distance can't be repaired.

What changed, nearly all in the viewer:
- It learns how late shuffled packets come before asking again. At 2% loss with jitter the old viewer asked for about 14,000 packets in a run, nearly all of them only late; the new one for 34 at most.
- Loss is counted 60 ms after the fact. Before, packets still on their way in a shuffled burst counted as lost, up to half of them.
- Past a 60 ms round trip it asks for more spare packets and waits longer before asking for a whole new picture.
- The first picture is sent with spares for 5% loss, before anything is known about the link.

With good Wi-Fi the old viewer also managed 119 a second at 5% in one run, so the gain is fewer bad runs and far fewer resends, not a higher best case.

### Slow links, simulated, mini to MacBook, 2026-12-28

The viewer times a round trip every 20 ms and reports how much longer than usual even the quickest took, and how much arrived. When the link backs up twice in a row the sender lowers the picture's bit rate to fit what gets through, then climbs back. The rule is `quality` in `pace/pace.blood`, tested there against simulated links. Same moving page and relay as above, one 9-second run each, pictures a second:

| Link | Before | After |
| --- | --- | --- |
| 30 Mbps, 240 ms, 2% loss, jitter | 78, longest gap 1.2 s | 111, longest gap 0.4 s |
| 15 Mbps, nearby | 12, 455 ms behind | 117, 37 ms behind |
| 8 Mbps, nearby | 1, longest gap 4.3 s | 117, 53 ms behind, longest gap 0.13 s |

The price is a softer picture while things move. macOS sends nothing while the screen is still, so the sender repeats a still picture up to ten times, a tenth of a second apart. `bench/still-page.swift`: 2.5 s after stopping, the average error at 15 Mbps was 1.9 (of 255) without that, 0.6 to 1.0 with it, against 0.3 to 0.5 at full quality.

- Never hold on to a captured picture in a timer: ScreenCaptureKit has four, and capture fell to 37 a second when they were all kept.
- The quality sometimes drops on the full-speed link too, when Wi-Fi backs up or just after connecting, and takes several seconds to return.

**Connecting keeps the controlled Mac busy for a few seconds, not fixed.** On the mini (M4, one 5K monitor) any change to the displays makes macOS's `AmbientDisplayAgent` use 5 to 8 cores for a few seconds, about 25 processor-seconds. Connecting costs about 35 and leaving about 44: some 6 s each. A MacBook (M5, built-in screen only) needed about 3 for the same step; why is not known. Leave a pause between test runs. Tried:

- Clearing 99 display records left by early test builds (`bench/tidy-displays.swift`, needs sudo). It took the colour services from about one core for 20 s to nothing, and the burst after leaving from about 20 s to 6. It did not change the cost of each display change.
- Giving the virtual display sRGB colours: no difference.
- Keeping one virtual display and only switching which screen leads: about 27 to connect and 28 to leave. Too small a gain for a display that never goes away.

Not checked: whether Apple's own High Performance mode, which also adds a display, costs the same.

### Lost-packet repair in Blood (`spare/`), 2026-12-28

Same packets as the Swift it replaced: 4,000 random blocks and losses gave identical results. Median time on the mini to make the spares for one picture at 5% loss, measured before it went into the app:

| Picture | First Swift version | Blood | Swift with the same method |
| --- | --- | --- | --- |
| 10 KB | about 0.05 ms | about 0.002 ms | about 0.002 ms |
| 35 KB | 0.12 ms | 0.005 ms | 0.005 ms |
| 400 KB | 2.3 ms | 0.09 ms | 0.09 ms |

The gain is the method (16 bytes at a time, from tables the compiler works out), not the language. It saves about 2 ms on a full-screen picture on a lossy link and next to nothing otherwise, so don't claim the app feels faster for it. Rebuilding 3 lost packets of 64 went from 0.10 to 0.012 ms (MacBook, copying included).

In the app, 9-second runs, simulated loss: 5% nearby 119.5 pictures a second, longest gap 72 ms; 2% at 240 ms with jitter 120, 27 ms; 5% at 240 ms with jitter 120, 24 ms.

### Against Apple's app again, final version, 2026-12-28

Use these numbers, not the earlier ones. `HZ=120 bench/run.sh`, 20 trials a run, `bench/badnet.sh` dropping random packets arriving at the viewing Mac, a ping alongside each run. Apple's app in High Performance mode. Three runs per row, two for Apple with no loss. Each cell lists every run.

| Loss added | App | New pictures a second, of 120 | Longest gap, ms | Delay while moving, median ms | Delay while still, median ms |
|---|---|---|---|---|---|
| None | Apple | 60, 60 | 35, 28 | 47, 52 | 47, 50 |
| None | Ours | 118, 119, 119 | 33, 28, 20 | 49, 47, 46 | 49, 49, 50 |
| 2% | Apple | 23, 14, 27 | 616, 1355, 284 | 75, 50, 130 (9 of 60 never seen within a second) | 66, 67, 62 |
| 2% | Ours | 119, 119, 119 | 20, 32, 30 | 49, 50, 48 | 52, 51, 49 |
| 5% | Apple | 4, 5, 6 | 1208, 916, 933 | 189, 244, 169 (1 of 60 not seen) | 70, 66, 82 |
| 5% | Ours | 119, 84, 119 | 26, 45, 42 | 50, 48, 48 | 51, 49, 51 |

- In Apple's second 5% run pings lost 9.6%, so the Wi-Fi was dropping packets as well. Its other two runs (3.8 and 3.6%) say the same.
- In our 84 run the sender itself only captured 83 to 91 pictures a second for a few seconds, and all of them arrived. Cause not known.
- With no loss the two apps are level on delay. The difference is 120 against 60 pictures a second.
- Limits: one pair of Macs, one Wi-Fi network, random loss in one direction, all of Apple's runs before ours. Apple sends 3840x2160, ours 3024x1964. The moving part is a small counter, not a full-screen video.

### Against Parsec, 2026-12-29

To repeat it: `bench/compare.sh APP SSH_HOST` on the viewing Mac, once per app. That is a tidied copy of the script these numbers came from, with the host as an argument. 20 trials a run, three runs per row, both apps full screen, random loss on everything arriving at the viewing Mac from any of the other Mac's addresses, because the two apps take different routes. The square is drawn 60 times a second here, not 120, because Parsec was showing the Mac mini's real monitor, which runs at 60 Hz. Don't set these beside the 120 numbers above. Each cell lists every run.

| Loss added | App | New pictures a second, of 60 | Longest gap, ms | Delay while moving, median ms | Delay while still, median ms |
|---|---|---|---|---|---|
| None | Parsec | 44, 44, 44 | 39, 50, 36 | 79, 77, 81 | 79, 81, 83 |
| None | Ours | 60, 60, 60 | 38, 28, 34 | 51, 47, 48 | 54, 56, 53 |
| 2% | Parsec | 44, 43, 44 | 62, 68, 79 | 77, 74, 73 | 82, 82, 84 |
| 2% | Ours | 60, 60, 60 | 33, 34, 40 | 48, 46, 49 | 55, 55, 53 (3 of 60 not seen within a second) |
| 5% | Parsec | 44, 43, 43 | 133, 144, 154 | 81, 86, 81 | 83, 87, 81 |
| 5% | Ours | 60, 60, 60 | 36, 37, 33 | 48, 48, 50 | 51, 52, 53 |

- Parsec holds up well when packets drop, far better than Apple's app. Its frame rate barely moves; its longest gaps grow.
- The two were not sending the same picture. Parsec sent 3840x2160 in hardware H.265 from the 60 Hz monitor. Ours sent 3024x1964 from its own 120 Hz display, about 30% fewer pixels. That may explain part of the difference in both frame rate and delay.
- Why Parsec stayed at 44 with no loss isn't known. Other settings, a smaller picture or a faster monitor might change it.
- Our 3 missed trials came while pings on the same Wi-Fi stalled for up to 3.6 seconds, so the network is the likely cause.
- Parsec 150.101.1 on both Macs with a 50 Mbps limit, and Farside 0.1.1. A counter in Parsec's own log rose only while loss was on, so the loss did reach it.
- Limits: one pair of Macs, one Wi-Fi network, random loss in one direction, all of Parsec's runs before ours. Not tested against Moonlight.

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

Not done without Farside Host on the other Mac: High Performance video, matching the display size to the laptop, reconnect, sound, clipboard. Not done at all: saved password, a list of Macs, pinch gestures.

## Setting up a Mac

Needs Apple silicon, macOS 15 or later, and Command Line Tools 16.3 or later. Blood is pinned to 0.0.26 because it has no backward compatibility yet.

```sh
curl -fsSL https://blood-lang.org/install.sh -o /tmp/blood-install.sh
shasum -a 256 /tmp/blood-install.sh
sh /tmp/blood-install.sh --version 0.0.26
```

The script read on 2026-12-28 had SHA-256 `274a4dcb8b763c0f565110f77aa764f26b1d46dd071cbed569ecf195ede8adb3`. It installs only into `~/.blood`, checks the download's checksum, uses no sudo and does not edit shell files. If the hash differs, read the script again before running it.

The language guide is `~/.blood/default/share/skill/SKILL.md`, plus `blood guide <topic>`.

**Always-on mode** (`host --serve`): the sender waits with no extra display. When a viewer connects it makes one the viewer's size, makes it the main display and mirrors the real monitors to it, then puts everything back when the viewer leaves. The display change is `forAppOnly`, so macOS undoes it if the sender dies (checked with `kill -9`). macOS refuses display changes while the last connection's display is still going away (error 1001), so the change is retried for 3 seconds. Six quick reconnections all worked, first picture in 0.7 to 1.6 s. The real monitor shows the shared screen while connected; it is not blanked.

**Sleep and lock.** The sender keeps the screen on only while a viewer is connected (`keepScreenOn`); while waiting it only asks macOS not to slow it down, which lets both the screen and the Mac sleep. Up to 0.1.1 it kept them on from the moment it opened, so the Mac never locked itself either. When a viewer connects to a sleeping screen, the sender wakes it before making its display, and goes on without it after 2 seconds, because the app gives up after 4 with no picture. Checked on the mini on 2026-12-30: locked, screen off for 39 seconds, then connected from the MacBook. The screen woke in 200 ms, the lock screen showed and took the password. Once, after a short sleep. Not tested: a Mac that is asleep itself, or the login window before anyone has logged in. `app/test.sh` checks what the sender holds before, during and after a connection.

## Next steps

Decided 2026-12-28: our own optional sender for the remote Mac (`fast/`), with Apple's server as the fallback for Macs without it.

**In the app now:** `fast/embed.swift` builds to `app/lib/libfast.dylib`, which `app/session.m` calls. The picture is a layer over Blood's view, so Blood's loop adds no delay. Pairing is one 20-character code (100 random bits, turned into the 32-byte key with HKDF), shown by the sender's menu bar item and saved per Mac in `~/.config/mac-screen-sharing/keys/`. The link reconnects by itself. The remote pointer's shape is sent separately and drawn locally. `app/bundle.sh` makes the double-clickable app; `app/test.sh` covers the fast link too.

The app over the real link, sharing the real desktop, three runs of 12 to 15 trials: still 53, 54 and 54 ms, moving 49, 50 and 47 ms, and 79, 118 and 118 pictures a second. A run with only the motion check read as 99. The low ones came with dips in what the sender itself sent; the cause on that side is not known.

Brett's first hands-on try was good, except that Dock clicks acted as command-clicks. Likely cause, not caught in the act: another app swallowed the release of Command. `let_go()` in `app/session.m` now releases anything the keyboard says isn't down, and `app/test.sh` covers it.

**Clipboard and sound** (`fast/share.swift`, tested by `fast/share_test.swift` with 20% loss, and by hand between the two Macs): text, rich text, HTML and pictures up to 8 MB, both ways. Copies marked private by a password manager and copied files are not sent. The viewer sends its clipboard only while its window is in front. Sound is uncompressed stereo with each packet carrying the one from 10 ms before; 699 blocks arrived with no gaps on the real link. The other Mac's own speakers keep playing. With both on, one run of 12 trials: still 51 ms, moving 53 ms, 119 pictures a second.

1. Use it for real work: pointer shapes, double-click, dragging, shortcuts, typing, reconnecting after sleep.
2. Find why a still screen is slower than a moving one.
3. Compare with Apple's app on a link like airplane Wi-Fi: long delay, loss and low speed together. `bench/compare.sh` only drops packets, so it needs delay and speed limits first.
4. Compare with Moonlight. Check first which sender it can use on a Mac, and its license.

## Security review, 2026-12-29

Covered every line that handles the network, login, clipboard, permissions and signing. Fixed:

- One forged packet, sent without the key, crashed either end during a session.
- After a dropped connection, replaying the sender's recorded answer made the viewer reuse packet numbers under the same key. It now makes a new key pair for every session and accepts each answer once.
- A viewer paired with the old code could get back in while a new pairing code was being made.
- "Disconnect" lasted only until the viewer tried again.
- A copied hello could end someone else's session. The sender now switches only when the new viewer proves it has the session's keys.
- A hostile sender could crash or freeze the viewer with extreme numbers, or reach image decoders other than PNG.
- Other programs could load their own code into either app and use its permissions. Both are now signed with the hardened runtime. For local builds only, `release/local.entitlements` turns off library validation because `libfast.dylib` is signed with a local key; injection through `DYLD_INSERT_LIBRARIES` is still blocked.

`fast/attack_test.swift` covers the network ones and prints its seed, so a failure can be repeated with `--seed`. The parser for Apple's server (`app/session.m`) read 2.5 million made-up messages under the address and undefined-behaviour sanitizers with no errors.

The signing key is made on each Mac and kept in `~/.config/mac-screen-sharing/`, so a program already running as that user could sign with it. An Apple Developer ID would close that.

## Releases and updates, 2026-12-29

`release/release.sh VERSION "what changed"` tests, builds, signs, has Apple check (notarize) and packs both apps, then makes a **draft** GitHub release. Nothing reaches anyone until the draft is published with the command it prints.

- It needs a "Developer ID Application" certificate in the keychain and Apple credentials saved once with `xcrun notarytool store-credentials farside`.
- Updates use Sparkle 2.11.1 (`release/sparkle.sh` fetches it and checks its hash). Its private signing key is in the login keychain of the Mac that makes releases, account `farside`; `release/public-key` is the public half. **If that key is lost, installed copies can never update again.**
- Each app has its own feed, `farside.xml` and `farside-host.xml`, attached to the latest GitHub release. Both the feed and the download must be signed.
- `fast/update.swift` has the update code. It compiles to nothing unless `FARSIDE_SPARKLE` is set, so a build from source needs no Sparkle.
- Farside Host waits until nobody is connected, and never updates after "Disconnect", because reopening would allow connections again.
- `VERSION` is the only place the version is written.
- The two scroll checks in `app/test.sh` fail on the mini (the made-up scroll never arrives, cause unknown; all 55 checks passed on the MacBook on 2026-12-29). Run the suite there by hand, and if only those two fail, release with `SKIP_TESTS=1`. The suite starts its senders with `--bind 127.0.0.1`, because a saved address from the installed Farside Host otherwise makes them unreachable and fails a dozen checks.
- The bundle identifiers changed to `io.github.br-schneider.farside` and `.farside-host` before the first release, so permissions given to earlier builds must be given again.
- Settings can be saved instead of passed: `defaults write io.github.br-schneider.farside-host mbps 25`, also `bind`, `port`, `key` and `log`. `log` is a full path that Host adds its output to. Without it, output is lost once Sparkle has reopened Host after an update. To check whether anyone is connected, look for "sending the screen" under the installed Host in `pmset -g assertions`.

Tested on the mini with copies signed by the local key and a feed on the same Mac: Host waited for a viewer to leave, updated and reopened; Farside updated on quit; a changed download and a changed feed were both refused. On 2026-12-29 the public 0.1.0, signed and checked by Apple, updated itself to 0.1.1 from GitHub on both Macs: Host in 12 seconds with nobody connected, Farside after it was quit. Each app checks once a day. To make a check due, quit the app and set its `SULastCheckTime` to an old date with `defaults write`. Apple's check took about 20 minutes per upload for 0.1.0 and over two hours in all for 0.1.1, but under two minutes in all for 0.1.5. Releases need the Mac unlocked: on 2026-12-31 notarytool could not find its saved login while the mini was locked, and could once it was unlocked. Signing over plain SSH fails too, because the keychain is locked there. Not tested yet: macOS 15 and 26, and Open at Login.

**For the next version:**

- Set `SURequireFeedBundleIdentifier`, which [Sparkle recommends for signed feeds](https://sparkle-project.org/documentation/customization/). Both apps' feeds are signed with the same key, and this ties each feed to its app. Every later feed must then carry `sparkle:bundleIdentifier`, or updates stop.
- Change the first line of `NOTICE` to Farside. The virtual display is still called "Fast Screen Sharing": before renaming it, check on one Mac that macOS doesn't save a new set of display records for it. Keep the `mac-screen-sharing` settings folder and pairing salt, because existing pairings depend on them.

**Found while testing:** without Screen Recording permission the sender took over the display again about every second for as long as a viewer waited (43 times in one test), which pushed the mini's load to 185. It now leaves the display alone without permission, and after any other failure waits 1, 2, 4 and up to 30 seconds. It also crashed if the display vanished while connecting. **Test display changes one at a time, with pauses, and only when nobody is using that Mac.**

**To ask Apple for:** `com.apple.developer.persistent-content-capture`, for remote control apps. macOS otherwise asks again from time to time whether the app may record the screen, and nobody may be there to answer.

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
