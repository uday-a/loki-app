import AppKit
import SwiftUI

/// The one "Keep awake for" menu (research §4.8). `make()` builds it for
/// the right-click menu and the menu bar cup; `CaffeinateDurationMenu` lists
/// the same items in SwiftUI. Rebuilt on every open, so the checkmarks and
/// the running apps are current.
@MainActor
final class KeepAwakeMenu: NSObject, NSMenuDelegate {
    static let shared = KeepAwakeMenu()

    func make() -> NSMenu {
        let menu = NSMenu(title: "Keep awake for")
        menu.delegate = self
        return menu
    }

    /// Regular apps you could wait on, by name (never Loki itself).
    static func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    /// Whether the running session is this length (`nil` = until turned off).
    nonisolated static func isRunning(_ seconds: TimeInterval?, in session: KeepAwakeSession?) -> Bool {
        switch session?.end {
        case .whenTurnedOff?: return seconds == nil
        case .at(let end, false)?:
            guard let seconds, let session else { return false }
            return abs(end.timeIntervalSince(session.startedAt) - seconds) < 1
        default: return false
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let service = CaffeinateService.shared
        menu.removeAllItems()
        for preset in CaffeinatePreset.all {
            let item = add(KeepAwakeText.lengthTitle(preset.seconds), #selector(pickLength(_:)), to: menu)
            item.representedObject = preset.id
            item.state = Self.isRunning(preset.seconds, in: service.session) ? .on : .off
        }
        let apps = NSMenu(title: "While an app runs")
        for app in Self.runningApps() {
            let item = add(app.localizedName ?? app.bundleIdentifier ?? "", #selector(pickApp(_:)), to: apps)
            item.representedObject = app.bundleIdentifier
            item.image = app.icon.map { icon in
                let small = icon.copy() as! NSImage
                small.size = NSSize(width: 16, height: 16)
                return small
            }
            if case .whenAppQuits(let id, _)? = service.session?.end, id == app.bundleIdentifier { item.state = .on }
        }
        add("While an app runs", nil, to: menu).submenu = apps
        add("Custom…", #selector(openPage), to: menu)
        menu.addItem(.separator())
        add("Keep display on", #selector(toggleDisplay), to: menu).state = service.preventDisplaySleep ? .on : .off
        add("Keep awake when lid is closed", #selector(toggleLidClosed), to: menu).state = service.preventLidCloseSleep ? .on : .off
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector?, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func pickLength(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let preset = CaffeinatePreset.all.first(where: { $0.id == id }) else { return }
        CaffeinateService.shared.selectPreset(preset.seconds, activateImmediately: true)
    }

    @objc private func pickApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        CaffeinateService.shared.start(.whenAppQuits(bundleID: id, name: sender.title))
    }

    @objc private func openPage() {
        AppDelegate.shared?.openMainWindow(section: .caffeinate)
    }

    @objc private func toggleDisplay() {
        CaffeinateService.shared.preventDisplaySleep.toggle()
    }

    @objc private func toggleLidClosed() {
        CaffeinateService.shared.preventLidCloseSleep.toggle()
    }
}

/// The optional cup in the menu bar (off by default; switched on from the
/// page). Click toggles Keep Awake; right-click or ⌃-click opens the length
/// menu. The image changes only in quarter steps, never every second.
@MainActor
final class KeepAwakeStatusItem: NSObject {
    static let shared = KeepAwakeStatusItem()

    private var item: NSStatusItem?
    private var step = -1
    private lazy var menu = KeepAwakeMenu.shared.make()

    /// 0 when off; while on, 1 to 4 quarters (never empty while on).
    nonisolated static func step(level: Double, isOn: Bool) -> Int {
        isOn ? min(4, max(1, Int((level * 4).rounded(.up)))) : 0
    }

    func sync() {
        let service = CaffeinateService.shared
        guard service.showsCupInMenuBar else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            step = -1
            return
        }
        let item = self.item ?? makeItem()
        let step = Self.step(level: CoffeeCup.level(for: service), isOn: service.isActive)
        if step != self.step {
            self.step = step
            let renderer = ImageRenderer(content: MenuBarCup(level: Double(step) / 4).frame(width: 18, height: 18))
            renderer.scale = 2
            let image = renderer.nsImage
            image?.isTemplate = true
            item.button?.image = image
        }
        item.button?.toolTip = service.menuTitle
        item.button?.setAccessibilityLabel(service.menuTitle)
    }

    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        self.item = item
        return item
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            item?.menu = menu
            item?.button?.performClick(nil)
            item?.menu = nil
        } else {
            CaffeinateService.shared.toggle()
        }
    }
}
