// What scrolls under the pointer, read from the Accessibility tree, so a viewer can move it before the picture arrives.
import ApplicationServices
import Foundation

final class Scene {
    struct Area { var frame: CGRect, offset: Double, most: Double, exact: Bool, app: pid_t }
    private let all = AXUIElementCreateSystemWide()
    init() { AXUIElementSetMessagingTimeout(all, 0.1) } // a hung app must not hold this up
    private func get(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
    private func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = get(e, kAXPositionAttribute), let s = get(e, kAXSizeAttribute), CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var o = CGPoint.zero, z = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &o), AXValueGetValue(s as! AXValue, .cgSize, &z) else { return nil }
        return CGRect(origin: o, size: z)
    }
    /// The innermost scrolling area at a point, how far down it is and how far it can go. Also says what it passed, for testing.
    func area(at p: CGPoint) -> (Area?, String) {
        var hit: AXUIElement?, path: [String] = []
        let r = AXUIElementCopyElementAtPosition(all, Float(p.x), Float(p.y), &hit)
        guard r == .success, var e = hit else { return (nil, "nothing there (\(r.rawValue))") }
        var pid: pid_t = 0; AXUIElementGetPid(e, &pid)
        for _ in 0..<40 {
            let role = get(e, kAXRoleAttribute) as? String ?? "?"; path.append(role)
            if role == kAXScrollAreaRole as String, let f = frame(e) {
                if let c = (get(e, kAXContentsAttribute) as? [AXUIElement])?.first, let cf = frame(c), cf.height > 0 {
                    return (Area(frame: f, offset: f.minY - cf.minY, most: max(0, cf.height - f.height), exact: true, app: pid), path.joined(separator: " < "))
                }
                return (Area(frame: f, offset: 0, most: 0, exact: false, app: pid), path.joined(separator: " < "))
            }
            guard let up = get(e, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { break }
            e = up as! AXUIElement
        }
        return (nil, path.joined(separator: " < "))
    }
}
