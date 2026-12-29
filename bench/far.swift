// Watches a moving page through a link and says how smoothly pictures came. Args: host port seconds. Counts decoded pictures, so the screen may be off.
import AppKit
setvbuf(stdout, nil, _IOLBF, 0)
let a = CommandLine.arguments, app = NSApplication.shared; app.setActivationPolicy(.accessory)
let v = Viewer(key: sharedKey(), to: UDP.address(a[1], UInt16(a[2])!)); v.talk = false; v.predict = false
let win = NSWindow(contentRect: NSRect(x: 20, y: 60, width: 480, height: 312), styleMask: [.borderless], backing: .buffered, defer: false)
win.level = .floating; win.ignoresMouseEvents = true; let host = NSView(frame: win.contentView!.bounds); host.wantsLayer = true; host.layer = v.layer; win.contentView!.addSubview(host); win.orderFrontRegardless()
v.layer.drawableSize = CGSize(width: 1512, height: 982)
let mu = NSLock(); var t: [Double] = [], ids = Set<Int>(), sentAt: [(UInt32, Double)] = [], lag: [Double] = []
v.onFrame = { _ in mu.lock(); t.append(nowMS()); mu.unlock() }
v.onApplied = { n, _ in mu.lock(); let now = nowMS(); while let s = sentAt.first, s.0 <= n { lag.append(now - s.1); sentAt.removeFirst() }; mu.unlock() }
v.start()
Thread {
  let began = nowMS(); while !v.pictured && nowMS() - began < 8000 { usleep(5000) }
  let first = nowMS() - began; sleep(3); mu.lock(); t = []; mu.unlock(); let s = nowMS(), n0 = v.nacks, m0 = v.mended; v.whole = Stage()
  while nowMS() - s < Double(a[3])! * 1000 { mu.lock(); sentAt.append((v.seq + 1, nowMS())); mu.unlock(); v.input(0, 0.5 + Double.random(in: 0...0.01), 0.5, 0); usleep(50_000) }
  mu.lock(); let x = [s] + t.sorted().filter { $0 > s } + [nowMS()]; mu.unlock()
  let g = zip(x.dropFirst(), x).map { $0 - $1 }.sorted(), l = lag.sorted()
  print(String(format: "first picture %.0f ms | %.1f decoded/s | freezes over 200 ms: %d, over 50 ms: %d, longest %.0f ms | captured to here %@ ms | input answered %.0f ms | rebuilt %d, asked again %d, loss seen %.1f%%", first, Double(x.count - 2) / (nowMS() - s) * 1000, g.filter { $0 > 200 }.count, g.filter { $0 > 50 }.count, g.last ?? 0, v.whole.text, l.isEmpty ? -1 : l[l.count / 2], v.mended - m0, v.nacks - n0, v.loss * 100))
  v.close(); exit(0)
}.start()
app.run()
