// Scrolls the thing at X Y (read from stdin, in points) and measures when, and how correctly, the scroll is on screen here.
// What each picture really shows is worked out separately, by brute force, not taken from the prediction engine.
import AppKit
setvbuf(stdout, nil, _IOLBF, 0)
let on = CommandLine.arguments[2] == "on", blind = CommandLine.arguments[2] == "blind" // blind: never ask the other Mac what is on its screen
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let v = Viewer(key: sharedKey(), to: UDP.address(CommandLine.arguments[1], 60003), lose: CommandLine.arguments.contains("bad") ? 5 : 0); v.talk = false; v.predict = on
let bad = CommandLine.arguments.contains("bad") // goes completely quiet for 0.4 s in every 1.5
let win = NSWindow(contentRect: NSRect(x: 20, y: 60, width: 480, height: 312), styleMask: [.borderless], backing: .buffered, defer: false)
win.level = .floating; win.ignoresMouseEvents = true; let host = NSView(frame: win.contentView!.bounds); host.wantsLayer = true; host.layer = v.layer; win.contentView!.addSubview(host); win.orderFrontRegardless()
v.layer.drawableSize = CGSize(width: 1512, height: 982)
let mu = NSLock(), bq = DispatchQueue(label: "brute", qos: .utility); var area: [Double] = [], kind: UInt8 = 0, old: [Float] = []
var frame = 0, place: [Int] = [0], shows: [(Double, Int, Int)] = [], asks: [(Double, Double)] = []
v.onScene = { k, a in mu.lock(); if k != kind || area.isEmpty || a[0..<4] != area[0..<4] { bq.async { old = [] } }; kind = k; area = a; mu.unlock() }
v.onFrame = { px in frame += 1; let id = frame; mu.lock(); let a = area; mu.unlock(); bq.async { let d = moved(px, a); mu.lock(); while place.count <= id { place.append(place.last!) }; place[id] = place[id - 1] + d; mu.unlock() } }
func moved(_ px: CVPixelBuffer, _ area: [Double]) -> Int {
  guard area.count == 8, area[2] > 0 else { return 0 }
  let site = CommandLine.arguments.contains("site"), lin = CommandLine.arguments.contains("lin"), area = lin ? [area[0] + 260.0 / 1512, area[1] + 100.0 / 982, area[2] - 280.0 / 1512, area[3] - 120.0 / 982] : site ? [area[0] + 330.0 / 1512, area[1] + 100.0 / 982, area[2] - 400.0 / 1512, area[3] - 100.0 / 982] : area // only the part that moves
  let W = Double(CVPixelBufferGetWidth(px)), H = Double(CVPixelBufferGetHeight(px))
  let x0 = Int(max(0, area[0]) * W) + 8, x1 = Int(min(1, area[0] + area[2]) * W) - 48, y0 = Int(max(0, area[1]) * H) + 8, y1 = Int(min(1, area[1] + area[3]) * H) - 8
  guard x1 - x0 > 200, y1 - y0 > 300 else { return 0 }
  CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
  let base = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(px), n = y1 - y0, bins = 24, bw = (x1 - x0) / bins
  var now = [Float](repeating: 0, count: n * bins), best = 0
  now.withUnsafeMutableBufferPointer { o in for y in 0..<n { let p = base + (y + y0) * row + x0 * 4; for b in 0..<bins { var s = 0; var x = b * bw; let e = x + bw; while x < e { s += Int(p[x * 4 + 1]); x += 3 }; o[y * bins + b] = Float(s) / Float(bw / 3) } } }
  if old.count == now.count {
    func cost(_ d: Int) -> Float { var s: Float = 0, c = 0; var y = max(0, d); let e = min(n, n + d); while y < e { let i = y * bins, j = (y - d) * bins; for b in 0..<bins { s += abs(now[i + b] - old[j + b]) }; c += 1; y += 5 }; return c > 0 ? s / Float(c) : 1e9 }
    var bc = cost(0); if bc > 0.8 { for d in -700...700 where d != 0 { let c = cost(d); if c < bc * 0.98 { bc = c; best = d } } }
  }
  old = now; return best
}
var sentAt: [(UInt32, Double)] = [], doneAt: [(UInt32, Double, Double)] = [], takenAt: [(Double, Double)] = []
v.onApplied = { n, t in mu.lock(); if doneAt.last.map({ $0.0 < n }) ?? true { doneAt.append((n, t, nowMS())) }; mu.unlock() }
v.onTaken = { t, here in mu.lock(); takenAt.append((t, here)); mu.unlock() }
func ask(_ d: Double) { mu.lock(); asks.append((nowMS(), d * 2)); mu.unlock(); v.input(5, 0, d, 0); mu.lock(); sentAt.append((v.seq, nowMS())); mu.unlock() }
func wait() { usleep(500_000); v.drawQ.sync {}; bq.sync {} }
func part() -> ([(Double, Int)], [(Double, Double)]) { mu.lock(); defer { mu.unlock(); shows = []; asks = [] }; return (shows.map { ($0.0, place[min($0.1, place.count - 1)] + $0.2) }.sorted { $0.0 < $1.0 }, asks) }
func pct(_ x: [Double], _ p: Double) -> String { let s = x.sorted(); return s.isEmpty ? "-" : String(format: "%.0f", s[min(s.count - 1, Int(Double(s.count) * p))]) }
/// For every scroll: when a picture first showed at least that much. And how many shown pictures were somewhere the page never was.
func judge(_ name: String, _ from: Int) -> Int {
  let (sh, a) = part(); var sum = Double(from), ok = Set([from]), late: [Double] = [], missed = 0
  var goal: [(Double, Double, Double)] = []; for x in a { sum += x.1; ok.insert(Int(sum)); goal.append((x.0, sum, x.1)) }
  for g in goal { if let s = sh.first(where: { $0.0 >= g.0 && (g.2 < 0 ? Double($0.1) <= g.1 : Double($0.1) >= g.1) }) { late.append(s.0 - g.0) } else { missed += 1 } }
  let bad = sh.filter { !ok.contains($0.1) }
  print("  \(name): on screen after \(pct(late, 0.5)) ms (95% within \(pct(late, 0.95))), \(missed) of \(a.count) never shown, \(bad.count) of \(sh.count) shown pictures were wrong\(bad.isEmpty ? "" : " by \(bad.prefix(6).map { b in ok.map { abs($0 - b.1) }.min()! })"), ended \(sh.last.map { $0.1 - Int(sum) } ?? 0) px off")
  return sh.last?.1 ?? from
}
v.onShownFrame = { id, s, t in mu.lock(); shows.append((t, id, s)); mu.unlock() }
v.start()
Thread {
  let xy = (readLine() ?? "").split(separator: " ").compactMap { Double($0) }; guard xy.count == 4 else { print("no window"); exit(1) }
  if blind { area = [0.066, 0.150, 0.794, 0.777, 0, 0, 0, 2] }
  v.input(0, xy[0] / xy[2], xy[1] / xy[3], 0); if !blind { v.send(Data([34])) }; sleep(1); wait(); _ = part()
  mu.lock(); print("prediction \(on ? "on" : blind ? "off, and no lookups on the mini" : "off"): area kind \(kind), \(area.map { String(format: "%.3f", $0) }.joined(separator: " "))"); var at = place.last!; mu.unlock()
  if bad { Thread { while true { usleep(1_100_000); v.deaf = nowMS() + 400; usleep(400_000) } }.start() }
  v.leap = CommandLine.arguments.contains("leap")
  if CommandLine.arguments.contains("drop") { Thread { while true { usleep(1_100_000); v.deaf = nowMS() + 120; usleep(120_000) } }.start() } // loses everything for 0.12 s
  if CommandLine.arguments.contains("stall") { Thread { while true { usleep(330_000); v.held = nowMS() + 120; usleep(120_000) } }.start() }
  if CommandLine.arguments.contains("lin") { // flicks, as a trackpad makes them
    for f in 0..<5 {
      let way = f < 3 ? -1.0 : 1.0; usleep(300_000); v.drawQ.sync {}; bq.sync {}; mu.lock(); shows = []; asks = []; sentAt = []; doneAt = []; takenAt = []; mu.unlock()
      for i in 0..<110 { let d = (way * 60 * min(1, Double(i + 1) / 6) * exp(-Double(i) / 22)).rounded(); if d != 0 { ask(d) }; usleep(8_333) }
      wait(); mu.lock(); let s = shows.sorted { $0.0 < $1.0 }; mu.unlock()
      let pos = s.map { place[min($0.1, place.count - 1)] + $0.2 }; var back = 0, worst = 0
      for i in 1..<max(2, pos.count) where i < pos.count { let step = Double(pos[i] - pos[i - 1]) * way; if step < -1 { back += 1; worst = max(worst, Int(-step)) } }
      at = judge("flick \(way < 0 ? "down" : "up")", at)
      let ts = s.map { $0.0 }.sorted(), gaps = zip(ts.dropFirst(), ts).map { $0 - $1 }.sorted(), moves = zip(pos.dropFirst(), pos).map { abs($0 - $1) }
      print("      \(ts.count) pictures, longest wait \(Int(gaps.last ?? 0)) ms, waits over 30 ms: \(gaps.filter { $0 > 30 }.count), jumps: biggest \(moves.max() ?? 0) px, over 150 px: \(moves.filter { $0 > 150 }.count), asked again \(v.nacks), late to decode \(v.decode.text), loss now \(String(format: "%.3f", v.loss))")
      mu.lock(); let done = doneAt, tk = takenAt, st = sentAt; mu.unlock()
      let inLate = st.compactMap { a in done.first { $0.0 >= a.0 }.map { $0.1 - a.1 } }.sorted()
      let from = st.first?.1 ?? 0, to = (st.last?.1 ?? 0) + 60, during = tk.filter { $0.0 > from && $0.0 < to }, tg = zip(during.dropFirst(), during).map { $0.0 - $1.0 }.sorted(), way2 = during.map { $0.1 - $0.0 }.sorted(), ig = zip(st.dropFirst(), st).map { $0.1 - $1.1 }.max() ?? 0
      func q(_ x: [Double], _ p: Double) -> Int { x.isEmpty ? -1 : Int(x[min(x.count - 1, Int(Double(x.count) * p))]) }
      print("      scroll reached the mini after \(q(inLate, 0.5)) ms, worst \(q(inLate, 1)); mini took pictures every \(q(tg, 0.5)) ms, longest gap \(q(tg, 1)); picture arrived after \(q(way2, 0.5)) ms, worst \(q(way2, 1)); my own input gap \(Int(ig))")
      print("      jumped backwards \(back) times (worst \(worst) px), biggest blank strip \(s.map { abs($0.2) }.max() ?? 0) px of \(Int(area[3] * 1964)), edges: \(v.guess.fixed), wrong guesses \(v.guess.wrong)")
    }
    v.close(); exit(0)
  }
  for i in 0..<24 { ask([-10.0, -23, -40, -7, 15][i % 5]); usleep(150_000 + UInt32(i * 1700)) }; wait(); at = judge("single steps", at)
  for i in 0..<240 { ask(-(1 + (bad ? 3 : 11) * sin(Double(i) / 240 * .pi)).rounded()); usleep(8_333) }; wait(); at = judge("smooth scroll", at)
  for i in 0..<240 { ask(((bad ? 4 : 10) * sin(Double(i) / 30 * .pi)).rounded()); usleep(8_333) }; wait(); at = judge("back and forth", at)
  for _ in 0..<150 { ask(60); usleep(8_333) }; wait(); _ = part(); let w0 = v.guess.wrong; bq.sync { place = [0]; frame = 0 }
  if on { for i in 0..<6 { ask(20); usleep(250_000); if i == 5 { print("  scrolling up at the very top, six times: \(v.guess.wrong - w0) wrong guesses") } } }
  print("  engine: stays put: \(v.guess.fixed); right \(v.guess.right), wrong \(v.guess.wrong), time per picture \(v.guess.took.text) ms, usual delay \(String(format: "%.0f", v.guess.lag)) ms, pictures \(v.shown)")
  v.close(); exit(0)
}.start()
app.run()
