import AppKit
import ApplicationServices
import ServiceManagement

// MARK: - Private APIs (AltTab de aynılarını kullanır)

/// AXUIElement -> CGWindowID eşlemesi (pencereleri z-sırasına göre dizmek için).
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Sistemin kendi ⌘⇥ / ⌘⇧⇥ kısayollarını kapatıp açmak için.
@_silgen_name("CGSSetSymbolicHotKeyEnabled")
func CGSSetSymbolicHotKeyEnabled(_ hotKey: Int32, _ enabled: Bool) -> CGError

// MARK: - Ayarlar

enum Config {
    /// Tetikleyici modifier. Option+Tab istersen: .maskAlternate
    static let modifier: CGEventFlags = .maskCommand
    static let tabKey: Int64 = 48
    static let escKey: Int64 = 53
    static let leftKey: Int64 = 123
    static let rightKey: Int64 = 124
    static let downKey: Int64 = 125
    static let upKey: Int64 = 126
    /// Sistem sembolik kısayolları: 1 = ⌘⇥, 2 = ⌘⇧⇥
    static let nativeHotKeys: [Int32] = [1, 2]
}

// MARK: - Model

struct WindowItem {
    let element: AXUIElement
    let app: NSRunningApplication
    let title: String
    let minimized: Bool
}

enum WindowLister {
    static func axValue<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success else { return nil }
        return value as? T
    }

    static func list() -> [WindowItem] {
        // Ekrandaki pencerelerin önden arkaya sırası (≈ son kullanım sırası)
        var zOrder: [CGWindowID: Int] = [:]
        if let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for (i, w) in info.enumerated() {
                if let id = w[kCGWindowNumber as String] as? CGWindowID { zOrder[id] = i }
            }
        }

        let myPid = ProcessInfo.processInfo.processIdentifier
        var result: [(item: WindowItem, rank: Int)] = []

        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != myPid {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appEl, 0.15) // donmuş uygulamalar bizi bekletmesin
            guard let windows: [AXUIElement] = axValue(appEl, kAXWindowsAttribute) else { continue }

            for win in windows {
                let subrole: String? = axValue(win, kAXSubroleAttribute)
                guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { continue }

                let title: String = axValue(win, kAXTitleAttribute) ?? ""
                let minimized: Bool = axValue(win, kAXMinimizedAttribute) ?? false

                var wid: CGWindowID = 0
                _ = _AXUIElementGetWindow(win, &wid)
                // Görünenler z-sırasına göre, sonra gizli uygulamalar, en sonda küçültülmüşler
                let rank = zOrder[wid] ?? (minimized ? 200_000 : 100_000)

                let item = WindowItem(element: win, app: app,
                                      title: title.isEmpty ? (app.localizedName ?? "") : title,
                                      minimized: minimized)
                result.append((item, rank))
            }
        }
        return result.sorted { $0.rank < $1.rank }.map(\.item)
    }

    static func focus(_ item: WindowItem) {
        let win = item.element
        if item.app.isHidden { item.app.unhide() }
        if item.minimized {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        item.app.activate(options: [])
        // Uygulama aktive olurken kendi ön penceresini öne alabiliyor; tekrar yükselt.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        }
    }
}

// MARK: - UI

final class SwitcherView: NSView {
    var items: [WindowItem] = [] { didSet { icons = items.map { $0.app.icon } } }
    var selected = 0 { didSet { needsDisplay = true } }
    private var icons: [NSImage?] = []

    static let rowHeight: CGFloat = 40
    static let padding: CGFloat = 8
    static let width: CGFloat = 560

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.labelColor,
        ]
        let appAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let p = Self.padding, h = Self.rowHeight
        for (i, item) in items.enumerated() {
            let row = NSRect(x: p, y: p + CGFloat(i) * h, width: bounds.width - 2 * p, height: h)
            guard row.intersects(dirtyRect) else { continue }
            if i == selected {
                NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
                NSBezierPath(roundedRect: row, xRadius: 8, yRadius: 8).fill()
            }
            icons[i]?.draw(in: NSRect(x: row.minX + 8, y: row.minY + 4, width: 32, height: 32))

            let textX = row.minX + 50
            let maxW = row.width - 58
            var title = item.title
            if item.minimized { title = "◦ " + title }
            (title as NSString).draw(with: NSRect(x: textX, y: row.minY + 4, width: maxW, height: 18),
                                     options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin],
                                     attributes: titleAttrs)
            ((item.app.localizedName ?? "") as NSString).draw(
                with: NSRect(x: textX, y: row.minY + 22, width: maxW, height: 14),
                options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin],
                attributes: appAttrs)
        }
    }

    // Fareyle tıklayarak da seçilebilsin
    var onClick: ((Int) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let i = Int((pt.y - Self.padding) / Self.rowHeight)
        if items.indices.contains(i) { onClick?(i) }
    }
}

final class Switcher {
    private let panel: NSPanel
    private let view = SwitcherView()
    private(set) var isVisible = false
    private var items: [WindowItem] = []

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.state = .active
        fx.blendingMode = .behindWindow
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 14
        fx.layer?.masksToBounds = true
        fx.autoresizingMask = [.width, .height]
        view.autoresizingMask = [.width, .height]
        fx.addSubview(view)
        panel.contentView = fx

        view.onClick = { [weak self] i in
            self?.view.selected = i
            self?.commit()
        }
    }

    func show(reverse: Bool) {
        items = WindowLister.list()
        guard !items.isEmpty else { return }
        isVisible = true
        view.items = items
        // Bir sonraki pencereyi seç (ilk eleman zaten şu an öndeki pencere)
        view.selected = items.count > 1 ? (reverse ? items.count - 1 : 1) : 0

        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let maxRows = max(1, Int((vf.height * 0.8 - 2 * SwitcherView.padding) / SwitcherView.rowHeight))
        let rows = min(items.count, maxRows)
        let size = NSSize(width: SwitcherView.width,
                          height: CGFloat(rows) * SwitcherView.rowHeight + 2 * SwitcherView.padding)
        panel.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2,
                              width: size.width, height: size.height), display: false)
        view.frame = NSRect(origin: .zero, size: size)
        panel.orderFrontRegardless()
    }

    func move(_ delta: Int) {
        guard isVisible, !items.isEmpty else { return }
        view.selected = (view.selected + delta + items.count) % items.count
    }

    func commit() {
        guard isVisible else { return }
        let item = items.indices.contains(view.selected) ? items[view.selected] : nil
        hide()
        if let item { WindowLister.focus(item) }
    }

    func hide() {
        isVisible = false
        panel.orderOut(nil)
        items = []
        view.items = []
    }
}

// MARK: - Klavye (CGEventTap)

final class HotKeyTap {
    private var tap: CFMachPort?
    private let switcher: Switcher

    init(switcher: Switcher) { self.switcher = switcher }

    func start() -> Bool {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                let me = Unmanaged<HotKeyTap>.fromOpaque(refcon!).takeUnretainedValue()
                return me.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }

        self.tap = tap
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        for k in Config.nativeHotKeys { _ = CGSSetSymbolicHotKeyEnabled(k, false) }
        return true
    }

    static func restoreNative() {
        for k in Config.nativeHotKeys { _ = CGSSetSymbolicHotKeyEnabled(k, true) }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)

        case .flagsChanged:
            if switcher.isVisible && !event.flags.contains(Config.modifier) {
                switcher.commit()
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            let shift = flags.contains(.maskShift)

            if key == Config.tabKey && flags.contains(Config.modifier) {
                if switcher.isVisible { switcher.move(shift ? -1 : 1) }
                else { switcher.show(reverse: shift) }
                return nil
            }
            guard switcher.isVisible else { return Unmanaged.passUnretained(event) }
            switch key {
            case Config.escKey: switcher.hide()
            case Config.upKey, Config.leftKey: switcher.move(-1)
            case Config.downKey, Config.rightKey: switcher.move(1)
            default: return Unmanaged.passUnretained(event)
            }
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let switcher = Switcher()
    private lazy var tap = HotKeyTap(switcher: switcher)
    private var statusItem: NSStatusItem!
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "⌘⇥"

        let menu = NSMenu()
        loginItem = NSMenuItem(title: "Girişte Başlat", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Çıkış", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // Çökme/kill durumunda sistemin ⌘⇥'ını geri aç
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig) { _ in HotKeyTap.restoreNative(); exit(0) }
        }

        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(opts) {
            startTap()
        } else {
            // İzin verilene kadar bekle
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() { t.invalidate(); self?.startTap() }
            }
        }
    }

    private func startTap() {
        if !tap.start() { NSLog("CommandTab: event tap oluşturulamadı") }
    }

    func applicationWillTerminate(_ note: Notification) {
        HotKeyTap.restoreNative()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("CommandTab login item: \(error)") }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
