import AppKit
#if canImport(Sparkle)
import Sparkle

final class Updates: NSObject, SPUUpdaterDelegate {
    private let whenIdle: (() -> Bool)?
    private var controller: SPUStandardUpdaterController!, install: (() -> Void)?
    init(installWhen whenIdle: (() -> Bool)? = nil) {
        self.whenIdle = whenIdle
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        if whenIdle != nil { Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.installIfIdle() } }
    }
    private func installIfIdle() {
        guard let go = install, whenIdle?() == true else { return }
        install = nil; print("installing an update"); go()
    }
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock go: @escaping () -> Void) -> Bool {
        print("update \(item.displayVersionString) is ready")
        guard whenIdle != nil else { return false }
        install = go; return true
    }
    func menuItem() -> NSMenuItem? {
        let i = NSMenuItem(title: "Check for Updates\u{2026}", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        i.target = controller; return i
    }
}
#else
final class Updates: NSObject {
    init(installWhen: (() -> Bool)? = nil) {}
    func menuItem() -> NSMenuItem? { nil }
}
#endif

enum Installed {
    static var isRelease: Bool { Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil }
    static var needsMoving: Bool { let p = Bundle.main.bundlePath; return p.hasPrefix("/Volumes/") || p.contains("/AppTranslocation/") }
    static func askToMove() {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "this app", a = NSAlert()
        a.messageText = "Move \(name) to your Applications folder"; a.informativeText = "Then open it from there. It can't update itself from here."
        a.addButton(withTitle: "Quit"); NSApplication.shared.activate(ignoringOtherApps: true); a.runModal()
    }
}
