import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let big = list.contains { w in
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    return w[kCGWindowOwnerPID as String] as? Int == pid && w[kCGWindowLayer as String] as? Int == 0 && (b["Width"] ?? 0) > 600
}
print(big ? "yes" : "no")
