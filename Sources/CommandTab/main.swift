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

/// Desktop geçiş kısayollarının (79 = sola, 81 = sağa) tuşunu ve açık olup olmadığını okumak için.
@_silgen_name("CGSGetSymbolicHotKeyValue")
func CGSGetSymbolicHotKeyValue(_ hotKey: Int32, _ keyEquivalent: UnsafeMutablePointer<UniChar>,
                               _ keyCode: UnsafeMutablePointer<UInt16>, _ modifiers: UnsafeMutablePointer<UInt32>) -> CGError
@_silgen_name("CGSIsSymbolicHotKeyEnabled")
func CGSIsSymbolicHotKeyEnabled(_ hotKey: Int32) -> Bool

/// Element kimliğinden AXUIElement üretir; başka Space'lerdeki (ör. tam ekran) pencereleri
/// bulmak için gerekli, çünkü kAXWindows yalnızca etkin Space'teki pencereleri döndürür.
@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

/// Belirli bir pencereyi, bulunduğu Space'e geçerek öne getirir (SkyLight, runtime'da çözülür).
enum WindowFronter {
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32

    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let getPSN: GetPSN? = dlsym(rtldDefault, "GetProcessForPID")
        .map { unsafeBitCast($0, to: GetPSN.self) }
    private static let setFront: SetFront? = dlsym(rtldDefault, "_SLPSSetFrontProcessWithOptions")
        .map { unsafeBitCast($0, to: SetFront.self) }

    /// Başarılıysa true; değilse çağıran NSRunningApplication.activate'e düşer.
    static func bringToFront(pid: pid_t, window: CGWindowID) -> Bool {
        guard window != 0, let getPSN, let setFront else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }
        return setFront(&psn, window, 0x200 /* userGenerated */) == 0
    }
}

// MARK: - Diğer Space'lerdeki pencereler

/// Tüm Space'lerdeki pencereleri arka planda tarayıp saklar. Tarama uygulama başına ~1000 AX
/// çağrısı gerektirdiği için ⌘⇥ anında değil; Space/uygulama değişimlerinde yapılır.
enum SpaceWindowCache {
    private static let queue = DispatchQueue(label: "local.commandtab.scan", qos: .userInitiated)
    // Aşağıdakilere yalnızca main thread'den erişilir
    private static var byPid: [pid_t: [AXUIElement]] = [:]
    private static var scanning = false
    private static var dirty = false

    static func windows(for pid: pid_t) -> [AXUIElement] { byPid[pid] ?? [] }

    static func refresh() {
        if scanning { dirty = true; return }
        scanning = true
        let myPid = ProcessInfo.processInfo.processIdentifier
        let pids = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != myPid }
            .map(\.processIdentifier)
        queue.async {
            var found: [pid_t: [AXUIElement]] = [:]
            for pid in pids { found[pid] = scan(pid) }
            DispatchQueue.main.async {
                byPid = found
                scanning = false
                if dirty { dirty = false; refresh() }
            }
        }
    }

    private static func scan(_ pid: pid_t) -> [AXUIElement] {
        // Token düzeni (20 bayt): pid, 0, 'coco', element kimliği
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) })
        var result: [AXUIElement] = []
        for id: UInt64 in 0..<1000 {
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: id) { Data($0) })
            guard let el = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(el, 0.15)
            var value: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &value)
            if err == .cannotComplete { break } // uygulama yanıt vermiyor; 1000 kez bekleme
            if let subrole = value as? String,
               subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole {
                result.append(el)
            }
        }
        return result
    }
}

// MARK: - Desktop (Space) geçişi

enum SpaceSwitcher {
    static func missionControl() {
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        DispatchQueue.main.async {
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
                if let error { NSLog("CommandTab Mission Control: \(error)") }
            }
        }
    }

    /// Sistemin "Bir alan sola/sağa git" kısayolunu (varsayılan ⌃← / ⌃→) tetikler.
    /// Kısayol değiştirilmişse yenisini kullanır; kapatılmışsa geçici olarak açar.
    static func move(right: Bool) {
        let hotKey: Int32 = right ? 81 : 79
        var keyCode = CGKeyCode(right ? Config.rightKey : Config.leftKey)
        var flags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
        var ch: UniChar = 0, code: UInt16 = 0, mods: UInt32 = 0
        if CGSGetSymbolicHotKeyValue(hotKey, &ch, &code, &mods) == .success, code < 0x80, mods != 0 {
            keyCode = code
            flags = CGEventFlags(rawValue: UInt64(mods))
        }

        let wasEnabled = CGSIsSymbolicHotKeyEnabled(hotKey)
        if !wasEnabled { _ = CGSSetSymbolicHotKeyEnabled(hotKey, true) }
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: Config.syntheticMarker)
            e.post(tap: .cghidEventTap)
        }
        if !wasEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { _ = CGSSetSymbolicHotKeyEnabled(hotKey, false) }
        }
    }
}

/// Orta tuş basılıyken yatay sürükleme = trackpad'deki desktop kaydırma hareketi.
/// Aşağı sürükleme Mission Control'ü açar. Sürüklenmeden bırakılan orta tık ve yukarı
/// sürükleme uygulamaya aynen iletilir.
final class MiddleSwipe {
    private enum State { case idle, pending, swiping, passthrough }
    private var state = State.idle
    private var start = CGPoint.zero

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "middleSwipe") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "middleSwipe") }
    }

    /// nil dönerse olay yutulur.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        guard event.getIntegerValueField(.mouseEventButtonNumber) == Config.swipeButton,
              event.getIntegerValueField(.eventSourceUserData) != Config.syntheticMarker
        else { return pass }

        let loc = event.location
        switch type {
        case .otherMouseDown:
            guard Self.isEnabled else { state = .passthrough; return pass }
            state = .pending
            start = loc
            return nil

        case .otherMouseDragged:
            switch state {
            case .pending:
                let dx = loc.x - start.x, dy = loc.y - start.y
                if abs(dx) >= Config.swipeThreshold && abs(dx) > abs(dy) {
                    state = .swiping
                    SpaceSwitcher.move(right: (dx > 0) != Config.swipeInverted)
                } else if dy >= Config.swipeThreshold {
                    // Aşağı çekiş: Mission Control (CGEvent koordinatlarında y aşağı doğru artar)
                    state = .swiping
                    SpaceSwitcher.missionControl()
                } else if -dy >= Config.swipeThreshold {
                    // Yukarı sürükleme: uygulamaya ait (ör. otomatik kaydırma); basmayı geri ver
                    state = .passthrough
                    post(.otherMouseDown, at: start)
                    return pass
                }
                return nil
            case .swiping:
                return nil // bir çekişte tek desktop; devamı yutulur
            default:
                return pass
            }

        case .otherMouseUp:
            let old = state
            state = .idle
            switch old {
            case .pending:
                // Sürüklenmedi: normal orta tık
                post(.otherMouseDown, at: start)
                post(.otherMouseUp, at: start)
                return nil
            case .swiping:
                return nil
            default:
                return pass
            }

        default:
            return pass
        }
    }

    private func post(_ type: CGEventType, at point: CGPoint) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                              mouseButton: .center) else { return }
        e.setIntegerValueField(.mouseEventButtonNumber, value: Config.swipeButton)
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        e.setIntegerValueField(.eventSourceUserData, value: Config.syntheticMarker)
        e.post(tap: .cghidEventTap)
    }
}

// MARK: - Natural Scroll

/// Sistem Ayarları'ndaki "Doğal kaydırma" ayarı. Değişikliği anında uygulamak için
/// PreferencePanesSupport içindeki private fonksiyonlar runtime'da yüklenir.
enum NaturalScroll {
    private typealias Getter = @convention(c) () -> Bool
    private typealias Setter = @convention(c) (Bool) -> Void

    private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/PreferencePanesSupport.framework/PreferencePanesSupport", RTLD_LAZY)
    private static let getter: Getter? = handle.flatMap { dlsym($0, "swipeScrollDirection") }
        .map { unsafeBitCast($0, to: Getter.self) }
    private static let setter: Setter? = handle.flatMap { dlsym($0, "setSwipeScrollDirection") }
        .map { unsafeBitCast($0, to: Setter.self) }

    static var isAvailable: Bool { setter != nil }

    static var isEnabled: Bool {
        if let getter { return getter() }
        return UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?[
            "com.apple.swipescrolldirection"] as? Bool ?? true
    }

    static func set(_ enabled: Bool) {
        // Kalıcı olması için global domain'e de yaz; setter yalnızca anında uygular
        let key = "com.apple.swipescrolldirection" as CFString
        CFPreferencesSetValue(key, enabled as CFBoolean, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        setter?(enabled)
        // Sistem Ayarları açıksa güncellensin
        DistributedNotificationCenter.default().postNotificationName(
            .init("SwipeScrollDirectionDidChangeNotification"), object: nil, deliverImmediately: true)
    }
}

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
    /// Orta tuş (tekerlek tıklaması) ile desktop geçişi
    static let swipeButton: Int64 = 2
    /// Bir desktop geçmek için gereken yatay sürükleme (nokta)
    static let swipeThreshold: CGFloat = 100
    /// false: sağa çekmek sağdaki desktop'a götürür. true: trackpad gibi ters yön
    static let swipeInverted = false
    /// Kendi ürettiğimiz olayları tanımak için
    static let syntheticMarker: Int64 = 0x436D_6454
}

// MARK: - Model

struct WindowItem {
    let element: AXUIElement
    let windowID: CGWindowID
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
            // kAXWindows yalnızca etkin Space'i verir; diğer Space'lerdekileri önbellekten ekle
            var windows: [AXUIElement] = axValue(appEl, kAXWindowsAttribute) ?? []
            for cached in SpaceWindowCache.windows(for: app.processIdentifier)
            where !windows.contains(where: { CFEqual($0, cached) }) {
                windows.append(cached)
            }

            for win in windows {
                let subrole: String? = axValue(win, kAXSubroleAttribute)
                guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { continue }

                let title: String = axValue(win, kAXTitleAttribute) ?? ""
                let minimized: Bool = axValue(win, kAXMinimizedAttribute) ?? false

                var wid: CGWindowID = 0
                _ = _AXUIElementGetWindow(win, &wid)
                // Görünenler z-sırasına göre, sonra gizli uygulamalar, en sonda küçültülmüşler
                let rank = zOrder[wid] ?? (minimized ? 200_000 : 100_000)

                let item = WindowItem(element: win, windowID: wid, app: app,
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
        // Pencere başka bir Space'teyse (ör. tam ekran) o Space'e geçilmesini sağlar
        if !WindowFronter.bringToFront(pid: item.app.processIdentifier, window: item.windowID) {
            item.app.activate(options: [])
        }
        AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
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
    private let swipe = MiddleSwipe()

    init(switcher: Switcher) { self.switcher = switcher }

    func start() -> Bool {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
            | (1 << CGEventType.otherMouseDragged.rawValue)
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

        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            return swipe.handle(type: type, event: event)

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
    private var scrollItem: NSMenuItem!
    private var swipeItem: NSMenuItem!

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "⌘⇥"

        let menu = NSMenu()
        menu.autoenablesItems = false  // scrollItem.isEnabled'ın geçerli olması için
        loginItem = NSMenuItem(title: "Girişte Başlat", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        scrollItem = NSMenuItem(title: "Doğal Kaydırma", action: #selector(toggleNaturalScroll), keyEquivalent: "")
        scrollItem.target = self
        scrollItem.isEnabled = NaturalScroll.isAvailable
        menu.addItem(scrollItem)
        swipeItem = NSMenuItem(title: "Orta Tuşla Desktop Geçişi", action: #selector(toggleSwipe), keyEquivalent: "")
        swipeItem.target = self
        swipeItem.state = MiddleSwipe.isEnabled ? .on : .off
        menu.addItem(swipeItem)
        menu.delegate = self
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

        // Diğer Space'lerdeki pencereleri güncel tut
        SpaceWindowCache.refresh()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in SpaceWindowCache.refresh() }
        }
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

    @objc private func toggleSwipe() {
        MiddleSwipe.isEnabled.toggle()
        swipeItem.state = MiddleSwipe.isEnabled ? .on : .off
    }

    @objc private func toggleNaturalScroll() {
        NaturalScroll.set(!NaturalScroll.isEnabled)
        scrollItem.state = NaturalScroll.isEnabled ? .on : .off
    }
}

extension AppDelegate: NSMenuDelegate {
    /// Ayar Sistem Ayarları'ndan da değişebileceği için menü her açıldığında tazele.
    func menuWillOpen(_ menu: NSMenu) {
        scrollItem.state = NaturalScroll.isEnabled ? .on : .off
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
