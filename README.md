<img src="icon/farside.png" width="128" alt="Farside icon: the dark side of the moon, lit from behind">

# Farside

A small, fast alternative to Apple's Screen Sharing app, for controlling one Mac from another. The window, the speed control, the repair of lost packets and the scroll prediction (off by default) are written in [Blood](https://blood-lang.org); the rest is Objective-C and Swift. It connects to the screen sharing server already built into macOS, so it works with nothing installed on the Mac you are controlling. The speeds below need its own sender there, Farside Host.

It connects, shows the screen, and sends keyboard, mouse and scroll. It is an early prototype, used so far against one Mac mini running macOS 27.3.1.

## Install

You need Apple silicon and macOS 15 or later. It has only been tested on macOS 27.3.

1. Download `Farside.dmg` from the [latest release](https://github.com/br-schneider/farside/releases/latest).
2. On the Mac you sit at, drag **Farside** to Applications and open it. It asks for the permission that lets shortcuts like ⌘Tab and F3 reach the other Mac, and opens the right page in System Settings. macOS 27 calls it System & App Protection Override; older versions call it Accessibility.
3. On the Mac you want to control, drag **Farside Host** to Applications and open it. Allow screen recording and control of the Mac (the same permission as above) when macOS asks. Its window shows the pairing code and address to type into Farside. To have it start by itself, choose "Open at Login" in its menu bar item.

Farside Host keeps the other Mac's screen on only while someone is connected, and wakes it when you connect. The rest of the time that Mac follows its own sleep settings. If the whole Mac goes to sleep, Farside may not reach it, so to connect at any time, turn on "Prevent automatic sleeping when the display is off" in System Settings.

Away from home, the two Macs need to reach each other privately, for example with [Tailscale](https://tailscale.com). Farside Host ignores connections from public internet addresses.

macOS asks again from time to time whether Farside Host may record the screen, so on a Mac nobody sits at, keep another way in, such as Apple's own Screen Sharing.

**Updates:** both apps check GitHub once a day and install new versions by themselves. Farside updates when you quit it. Farside Host updates when nobody is connected. An update is only installed if it carries this project's signature. To turn this off, run `defaults write io.github.br-schneider.farside SUEnableAutomaticChecks -bool false`, and the same for `io.github.br-schneider.farside-host`. Copies you build yourself don't update.

## What works

- Logging in with the Mac's normal account, and an encrypted connection
- Your whole keyboard goes to the remote Mac, including ⌘Q, ⌘Tab, ⌘Space and the Mission Control key, once you allow Farside in System Settings
- Pressing both ⌘ keys together gives your keyboard back; clicking the picture sends it to the remote Mac again

## What doesn't yet

- Without the faster link below: it uses the slower Standard mode, with no sound, clipboard or automatic reconnect
- Copying files, saved passwords, resizing the remote display

## The faster link (`fast/`)

An optional sender, Farside Host, for the Mac you are controlling. It has its own capture, encoding, encrypted link and repair of lost data, and the app uses it when it's there. To build it yourself, run `./fast/build.sh` and copy `fast/build/Farside Host.app` to the other Mac.

While you are connected, the other Mac shows a display the size of yours. Changing displays keeps macOS itself busy: on an M4 Mac mini, about 6 seconds of heavy processor use each time you connect or leave.

`AGENTS.md` has all the measurements and their limits. In short, between one M4 Mac mini and one M5 MacBook: about 119 new pictures a second against 60 for Apple's High Performance mode, at about the same delay. With 2% of packets dropped, 119 against 14 to 27; with 5%, 119 (84 in one run of three) against 4 to 6. One network, two or three short runs each, random loss.

Against Parsec on the same Macs, in a test limited to 60 pictures a second because Parsec shows the real monitor: 60 against 44, with about 48 ms of delay against 79. With 5% of packets dropped, 60 against 43 to 44, and the longest pause was 37 ms against 154. Parsec was sending about 40% more pixels, which may explain part of it.

**An experiment, off by default:** showing a scroll before its picture arrives. It cuts the delay to about 21 ms, but new rows flash blank until the real picture comes, which looks worse than the delay. `SCREENSHARE_PREDICTION=1` turns it on.

The 120 Hz display is a virtual one that Farside Host makes, so it doesn't depend on the monitor plugged into that Mac. It uses a macOS feature Apple hasn't documented (`CGVirtualDisplay`), so a macOS update could break it.

**Measure it yourself:** `bench/` holds the tools that time any screen sharing app from the outside. With the app open and connected, run this on the Mac you view from, with the name you use for the other Mac in `ssh`:

```sh
LOSS=0 bench/compare.sh Farside my-mac
```

Leave out `LOSS=0` to also drop 2% and 5% of packets, which needs an admin password. Run `bench/compare.sh` alone to see the options.

## Build and run

You need Apple silicon, macOS 15 or later, Command Line Tools 16.3 or later, and Blood 0.0.26. `AGENTS.md` has the Blood install steps.

```sh
cd app
export PATH="$HOME/.blood/bin:$PATH"
blood build app.main -o ./app
./app
```

Turn on Screen Sharing or Remote Management on the other Mac, then enter its address, your account name and password. Farside will ask for the permission it needs to send shortcuts like ⌘Tab.

`./app/test.sh` checks the login code against published test vectors and runs the app against a stand-in server on your own Mac.

## Security

- The app only uses the login method (SRP) that never sends the password and makes the other Mac prove it knows it. It refuses the older one.
- The password is kept in memory while the app is open, and never saved or logged. The address and account name are saved.
- The faster link has its own encryption, with new keys for every session. The pairing code is 100 random bits, and Farside Host ignores connections from public internet addresses. `--bind ADDRESS` makes it listen on one address only.
- Anyone with the pairing code can see and control that Mac. If it gets out, choose "New pairing code" in Farside Host's menu. "Disconnect" there also stops new connections until you allow them again.
- While connected by the faster link, the two Macs share a clipboard. Copies a password manager marks private are never sent.
- We reviewed the login, encryption, network and signing code in December 2026 and fixed what we found. `fast/attack_test.swift` attacks both ends with forged packets, replays and hostile messages, and runs as part of `./app/test.sh`.

## Credits

Apple doesn't document this protocol. This project relies on the work of [Marionette](https://github.com/TuringSoftware/Marionette), [remotex](https://github.com/andrewtheguy/remotex) and [rootshell-vnc](https://github.com/kitknox/rootshell-vnc). See `NOTICE`.

Not affiliated with or endorsed by Apple.

## License

Apache License 2.0. See `LICENSE`.
