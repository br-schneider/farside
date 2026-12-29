// Clears out the display records that early test builds left in macOS, one per connection. macOS goes through all of them at
// every display change, which kept a Mac with about 100 of them busy for many seconds. Without sudo it only counts them.
// swiftc -O bench/tidy-displays.swift -o tidy-displays && sudo ./tidy-displays
// Only touches displays with exactly these names. Files are moved to a backup folder, not deleted.
import ColorSync
import Foundation
setvbuf(stdout, nil, _IOLBF, 0)
let mine = ["Fast Screen Sharing", "Probe"], folder = "/Library/ColorSync/Profiles/Displays", backup = "/Library/ColorSync/old-test-display-profiles", fm = FileManager.default
final class Box { var v: [String: (String, CFUUID)] = [:] }
func displays() -> [(String, CFUUID)] {
    let b = Box()
    ColorSyncIterateDeviceProfiles({ i, p in
        let d = i! as NSDictionary
        if "\(d["DeviceClass"] ?? "")" == "mntr", let n = d["DeviceDescription"] as? String, let id = d["DeviceID"], CFGetTypeID(id as CFTypeRef) == CFUUIDGetTypeID() { Unmanaged<Box>.fromOpaque(p!).takeUnretainedValue().v["\(id)"] = (n, id as! CFUUID) }
        return true
    }, Unmanaged.passUnretained(b).toOpaque())
    return Array(b.v.values)
}
/// "Name-8-4-4-4-12.icc", with one of our names and nothing else.
func files() -> [String] { ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { f in mine.contains { f.range(of: "^\($0)-[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}\\.icc$", options: .regularExpression) != nil } } }
func count(_ when: String) { let d = displays(); print("\(when): \(d.filter { mine.contains($0.0) }.count) test displays of \(d.count) registered, \(files().count) test profiles of \(((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".icc") }.count) files") }
count("before")
guard geteuid() == 0 else { print("run with sudo to clear them"); exit(0) }
var cleared = 0, refused = 0
DispatchQueue.global().async { sleep(45); print("macOS stopped answering, so I stopped; \(cleared) unregistered"); exit(1) }
for (_, id) in displays().filter({ mine.contains($0.0) }) { if ColorSyncUnregisterDevice(kColorSyncDisplayDeviceClass.takeUnretainedValue(), id) { cleared += 1 } else { refused += 1 } }
try? fm.createDirectory(atPath: backup, withIntermediateDirectories: true)
var moved = 0; for f in files() { do { try fm.moveItem(atPath: folder + "/" + f, toPath: backup + "/" + f); moved += 1 } catch { print("couldn't move \(f): \(error.localizedDescription)") } }
print("unregistered \(cleared), refused \(refused), moved \(moved) files to \(backup)"); sleep(2); count("after"); exit(0)
