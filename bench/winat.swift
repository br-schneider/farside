import CoreGraphics
import Foundation
let pid = Int(CommandLine.arguments[1])!, d = CGDisplayBounds(CGMainDisplayID())
let l = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { $0[kCGWindowOwnerPID as String] as? Int == pid && $0[kCGWindowLayer as String] as? Int == 0 }
let r = l.compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }.max { $0.width * $0.height < $1.width * $1.height }
if let r { print(Int(r.midX), Int(r.midY), Int(d.width), Int(d.height)); FileHandle.standardError.write("window \(r) on \(d.size)\n".data(using: .utf8)!) }
