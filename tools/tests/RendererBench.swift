import AppKit
import Darwin
import SwiftUI

@MainActor var probe = MainActor.assumeIsolated { TranscriptLayout() }
func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
func usage() -> rusage_info_v6 {
  var v = rusage_info_v6()
  let code = withUnsafeMutablePointer(to: &v) { p in
    p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
    }
  }
  precondition(code == 0)
  return v
}
func mb(_ v: rusage_info_v6) -> Double { Double(v.ri_phys_footprint) / 1_048_576 }
func num(_ x: Double) -> String { String(format: "%.2f", x) }
struct Phase {
  var start = now(), u = usage(), peak = 0.0, times = [Double]()
  mutating func frame(_ t: Double) {
    times.append(now() - t)
    peak = max(peak, mb(usage()))
  }
  func end(_ name: String) {
    let v = usage()
    let a = times.sorted()
    let cpu =
      Double(v.ri_user_time + v.ri_system_time - u.ri_user_time - u.ri_system_time)
      * Double(tb.numer) / Double(tb.denom) / 1e6
    print(
      "METRIC", name, num(now() - start), num(cpu),
      num(Double(v.ri_energy_nj - u.ri_energy_nj) / 1e6), v.ri_pkg_idle_wkups - u.ri_pkg_idle_wkups,
      num(max(peak, mb(v))), num(mb(v)), a.count, num(a.isEmpty ? 0 : a[a.count * 95 / 100]),
      a.filter { $0 > 16.67 }.count, num(a.last ?? 0))
    fflush(stdout)
  }
}
var tb = mach_timebase_info_data_t()
mach_timebase_info(&tb)
@MainActor func view(_ s: String, _ live: Bool = false) -> AnyView {
  AnyView(
    RicherMarkdown(s, size: 16, streaming: live).environment(\.transcriptLayout, live ? nil : probe)
      .font(.system(size: 16)))
}
typealias Host = NSHostingView<AnyView>
@MainActor func tick(_ ms: Double) {
  let end = now() + ms
  while end - now() > 0.05 {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: max(0, end - now()) / 1000))
  }
}
class Flipped: NSView { override var isFlipped: Bool { true } }
@MainActor func check(_ root: NSView) -> Int {
  guard let bmp = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return -1 }
  root.cacheDisplay(in: root.bounds, to: bmp)
  guard let data = bmp.bitmapData else { return -1 }
  var count = 0
  for i in stride(from: 0, to: bmp.bytesPerRow * bmp.pixelsHigh, by: 32) {
    if data[i] < 170 && data[i + 3] > 50 { count += 1 }
  }
  return count
}
@MainActor func run(_ data: [String]) {
  let win = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: .borderless,
    backing: .buffered, defer: false)
  win.isReleasedWhenClosed = false
  let root = Flipped(frame: NSRect(x: 0, y: 0, width: 700, height: 600))
  win.contentView = root
  root.wantsLayer = true
  root.layer?.backgroundColor = NSColor.white.cgColor
  root.layer?.masksToBounds = true
  func add(_ item: AnyView) -> Host {
    let h = Host(rootView: item)
    h.sizingOptions = []
    h.frame = root.bounds
    root.addSubview(h)
    return h
  }
  func layout() {
    root.layoutSubtreeIfNeeded()
    root.displayIfNeeded()
    CATransaction.flush()
    precondition(!win.isVisible)
  }
  tick(100)
  print("METRIC idle", num(mb(usage())))
  do {
    var p = Phase()
    let host = add(view("Hello, **Richer**."))
    layout()
    p.frame(p.start)
    p.end("first")
    tick(160)
    layout()
    print("METRIC coldPixels", check(root))
    host.removeFromSuperview()
  }
  tick(100)
  do {
    var p = Phase()
    let h = add(view(data[0]))
    var good = 0
    for s in data {
      let t = now()
      h.rootView = view(s)
      layout()
      p.frame(t)
      tick(115)
      layout()
      if autoreleasepool(invoking: { check(root) }) > 0 { good += 1 }
    }
    precondition(good == data.count)
    p.end("real")
    print("METRIC realCount", good)
    h.removeFromSuperview()
  }
  tick(100)
  do {

    let host = add(view("", true))
    layout()
    tick(60)
    let full = String(data.max(by: { $0.count < $1.count })!.prefix(3200)) + "\n\n**End**"
    let chars = Array(full)
    var s = ""
    var p = Phase()
    var counts = [Int]()
    var misses = 0
    for i in 1...80 {
      let t = now()
      autoreleasepool {
        s = String(chars.prefix(chars.count * i / 80))
        host.rootView = view(s, true)
        layout()
      }
      p.frame(t)
      tick(max(0, 40 - (now() - t)))
      if now() - t > 45 { misses += 1 }
      if i % 16 == 0 {
        layout()
        counts.append(autoreleasepool { check(root) })
      }
    }
    host.rootView = view(s)
    tick(500)
    layout()
    p.end("stream")
    print("METRIC missed", misses)
    print("METRIC streamPixels", counts.map(String.init).joined(separator: ","), check(root))
    host.removeFromSuperview()
  }
  tick(150)
  do {
    var p = Phase()
    let hosts = (0..<4).map { _ in add(view("")) }
    var gaps = [Double]()
    var last = now()
    for frame in 0..<720 {
      let t = now()
      autoreleasepool {
        if frame > 0 { gaps.append(t - last) }
        last = t
        let row = frame / 4
        for j in row..<(row + 4) {
          let host = hosts[j % 4]
          if frame == 0 || (frame % 4 == 0 && j == row + 3) {
            let n = j % 180
            host.rootView = view(data[n % data.count]).id(n).erase()
          }
          host.frame = NSRect(x: 0, y: (j - row) * 200 - (frame % 4) * 50, width: 700, height: 200)
        }
        layout()
      }
      tick(0.25)
      p.frame(t)
      tick(max(0, 16.67 - (now() - t)))
    }
    tick(150)
    layout()
    p.end("scroll")
    print("METRIC cadence", num(gaps.sorted()[683]), gaps.filter { $0 > 25 }.count)
    for h in hosts { h.removeFromSuperview() }
  }
  probe = TranscriptLayout()
  win.contentView = nil
  win.close()
}
extension View { func erase() -> AnyView { AnyView(self) } }
MainActor.assumeIsolated {
  let app = NSApplication.shared
  app.setActivationPolicy(.prohibited)
  app.appearance = NSAppearance(named: .aqua)
  app.finishLaunching()
  let data = try! JSONDecoder().decode(
    [String].self, from: FileHandle.standardInput.readDataToEndOfFile())
  precondition(!data.isEmpty)
  autoreleasepool { run(data) }
  tick(1000)
  print("METRIC closed", num(mb(usage())))
}
