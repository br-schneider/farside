<img src="icon/farside.png" width="128" alt="Farside icon: the dark side of the moon, lit from behind">

# Farside

> [!WARNING]
> **Early prototype. Nobody outside the project has checked its security.** It shows and controls a whole Mac, so a flaw could let someone else do that too.
> - Try it only on Macs you own, on a network you trust or over a VPN. Never open its port to the internet.
> - Anyone with the pairing code can see and control that Mac. If it gets out, choose "New pairing code" in Farside Host's menu.
> - When you're done testing, quit Farside Host on the other Mac.

A small, fast alternative to Apple's Screen Sharing app, for controlling one Mac from another. The window, the speed control, the repair of lost packets and the scroll prediction (off by default) are written in [Blood](https://blood-lang.org); the rest is Objective-C and Swift. It connects to the screen sharing server already built into macOS, so it works with nothing installed on the Mac you are controlling. The speeds below need its own sender there, Farside Host.

It connects, shows the screen, and sends keyboard, mouse and scroll. It has been used against one Mac mini running macOS 27.3.1.

## What works

- Logging in with the Mac's normal account, and an encrypted connection
- Your whole keyboard goes to the remote Mac, including ⌘Q, ⌘Tab and ⌘Space
- Pressing both ⌘ keys together gives your keyboard back; clicking the picture sends it to the remote Mac again

## What doesn't yet

- Without the faster link below: it uses the slower Standard mode, with no sound, clipboard or automatic reconnect
- Copying files, saved passwords, resizing the remote display

## The faster link (`fast/`)

An optional sender, Farside Host, for the Mac you are controlling. It has its own capture, encoding, encrypted link and repair of lost data, and the app uses it when it's there. Build it with `./fast/build.sh`, copy `fast/build/Farside Host.app` to the other Mac, start it with `--serve --bind ADDRESS`, allow Screen Recording and full control when asked, and type the pairing code from its menu bar item into the app.

`AGENTS.md` has all the measurements and their limits. In short, between one M4 Mac mini and one M5 MacBook: about 119 new pictures a second against 60 for Apple's High Performance mode, at about the same delay. With 2% of packets dropped, 119 against 14 to 27; with 5%, 119 (84 in one run of three) against 4 to 6. One network, two or three short runs each, random loss.

**An experiment, off by default:** showing a scroll before its picture arrives. It cuts the delay to about 21 ms, but new rows flash blank until the real picture comes, which looks worse than the delay. `SCREENSHARE_PREDICTION=1` turns it on.

`bench/` holds the tools that time any screen sharing app from the outside.

## Build and run

You need Apple silicon, macOS 15 or later, Command Line Tools 16.3 or later, and Blood 0.0.26. `AGENTS.md` has the Blood install steps.

```sh
cd app
export PATH="$HOME/.blood/bin:$PATH"
blood build app.main -o ./app
./app
```

Turn on Screen Sharing or Remote Management on the other Mac, then enter its address, your account name and password. macOS will ask for Accessibility permission, which is needed to send shortcuts like ⌘Tab.

`./app/test.sh` checks the login code against published test vectors and runs the app against a stand-in server on your own Mac.

## Security

- The app only uses the login method (SRP) that never sends the password and makes the other Mac prove it knows it. It refuses the older one.
- The password is kept in memory while the app is open, and never saved or logged. The address and account name are saved.
- The login and encryption code has not been independently audited. Use it over a network you trust or a VPN, not the open internet.

## Credits

Apple doesn't document this protocol. This project relies on the work of [Marionette](https://github.com/TuringSoftware/Marionette), [remotex](https://github.com/andrewtheguy/remotex) and [rootshell-vnc](https://github.com/kitknox/rootshell-vnc). See `NOTICE`.

Not affiliated with or endorsed by Apple.

## License

Apache License 2.0. See `LICENSE`.
