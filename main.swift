import Cocoa
import IOKit
import ApplicationServices
import Carbon

typealias AVS = CFTypeRef
@_silgen_name("IOAVServiceCreateWithService") func IOAVServiceCreateWithService(_ a: CFAllocator?, _ s: io_service_t) -> Unmanaged<AVS>?
@_silgen_name("IOAVServiceReadI2C") func IOAVServiceReadI2C(_ s: AVS, _ chip: UInt32, _ off: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn
@_silgen_name("IOAVServiceWriteI2C") func IOAVServiceWriteI2C(_ s: AVS, _ chip: UInt32, _ off: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn

// MARK: - DDC
final class DDC {
    let queue = DispatchQueue(label: "ddc")
    var services: [AVS] = []      // yanit veren harici baglantilar
    var info = "Henuz taranmadi"
    var brightness = 50, volume = 20
    var muted = false

    static func cksum(_ b: [UInt8]) -> UInt8 { var c: UInt8 = 0x6E ^ 0x51; for x in b { c ^= x }; return c }

    func write(_ s: AVS, _ code: UInt8, _ v: Int) -> IOReturn {
        let p: [UInt8] = [0x84, 0x03, code, UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        var pkt = p + [DDC.cksum(p)]
        var rc: IOReturn = -1
        for _ in 0..<2 { rc = IOAVServiceWriteI2C(s, 0x37, 0x51, &pkt, UInt32(pkt.count)); usleep(20000) }
        return rc
    }
    func read(_ s: AVS, _ code: UInt8) -> (cur: Int, max: Int)? {
        let p: [UInt8] = [0x82, 0x01, code]
        var pkt = p + [DDC.cksum(p)]
        var wrc: IOReturn = -1
        for _ in 0..<2 { wrc = IOAVServiceWriteI2C(s, 0x37, 0x51, &pkt, UInt32(pkt.count)); usleep(20000) }
        guard wrc == 0 else { return nil }
        usleep(60000)
        var b = [UInt8](repeating: 0, count: 12)
        guard IOAVServiceReadI2C(s, 0x37, 0, &b, 12) == 0, b[2] == 0x02, b[3] == 0, b[4] == code else { return nil }
        return (Int(b[8]) << 8 | Int(b[9]), Int(b[6]) << 8 | Int(b[7]))
    }

    func scan() {
        queue.async {
            var found: [AVS] = [], total = 0
            var it: io_iterator_t = 0
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it)
            while case let s = IOIteratorNext(it), s != 0 {
                let loc = IORegistryEntryCreateCFProperty(s, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String
                guard loc == "External" else { continue }
                total += 1
                guard let svc = IOAVServiceCreateWithService(kCFAllocatorDefault, s)?.takeRetainedValue() else { continue }
                if let b = self.read(svc, 0x10) {   // her baglantiyi dene, yanit vereni al
                    found.append(svc); self.brightness = b.cur
                    if let v = self.read(svc, 0x62) { self.volume = v.cur }
                    if let m = self.read(svc, 0x8D) { self.muted = (m.cur == 1) }
                }
            }
            self.services = found
            self.info = found.isEmpty ? "Harici baglanti: \(total), yanit veren: 0" : "Harici baglanti: \(total), yanit veren: \(found.count) | Parlaklik \(self.brightness), Ses \(self.volume)\(self.muted ? " (sessiz)" : "")"
        }
    }

    func setAll(_ code: UInt8, _ v: Int) { for s in services { _ = write(s, code, v) } }

    func adjustBrightness(_ d: Int) { queue.async {
        guard !self.services.isEmpty else { return }
        self.brightness = max(0, min(100, self.brightness + d)); self.setAll(0x10, self.brightness)
        self.info = "Parlaklik \(self.brightness), Ses \(self.volume)" } }
    func adjustVolume(_ d: Int) { queue.async {
        guard !self.services.isEmpty else { return }
        if self.muted { self.muted = false; self.setAll(0x8D, 2) }
        self.volume = max(0, min(100, self.volume + d)); self.setAll(0x62, self.volume)
        self.info = "Parlaklik \(self.brightness), Ses \(self.volume)" } }
    func toggleMute() { queue.async {
        guard !self.services.isEmpty else { return }
        self.muted.toggle(); self.setAll(0x8D, self.muted ? 1 : 2)
        self.info = "Ses \(self.muted ? "kapali" : "acik (\(self.volume))")" } }
}

let ddc = DDC()

// MARK: - Tus yakalama
let marker: Int64 = 0x4D4B   // kendi urettigimiz olaylari ayirt etmek icin
var log: [String] = []
var tap: CFMachPort?
var swallowedSys = Set<Int>()   // basmasi yutulan sistem tuslari; birakmalari da yutulur

func note(_ s: String) { log.append(s); if log.count > 14 { log.removeFirst() } }
// Imlec Evrensel Denetim ile baska bir Mac'e gectiyse bu Mac'teki imlec ekran kenarinda takili kalir.
func cursorOnThisMac() -> Bool {
    let p = CGEvent(source: nil)?.location ?? .zero
    var ids = [CGDirectDisplayID](repeating: 0, count: 8); var n: UInt32 = 0
    CGGetActiveDisplayList(8, &ids, &n)
    for i in 0..<Int(n) {
        let b = CGDisplayBounds(ids[i]).insetBy(dx: 3, dy: 3)
        if b.contains(p) { return true }
    }
    note("imlec ekranda degil (\(Int(p.x)),\(Int(p.y))) -> dokunmadim")
    return false
}

func handleMedia(_ code: Int) {
    switch code {
    case 0: ddc.adjustVolume(+5)
    case 1: ddc.adjustVolume(-5)
    case 2: ddc.adjustBrightness(+6)
    case 3: ddc.adjustBrightness(-6)
    case 7: ddc.toggleMute()
    default: break
    }
}


// MARK: - Kisayollar (menuden degistirilebilir, UserDefaults'ta saklanir)
struct Shortcut: Equatable {
    var key: Int64; var mods: UInt64
    static let modMask: UInt64 = CGEventFlags.maskCommand.rawValue | CGEventFlags.maskControl.rawValue
        | CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskShift.rawValue
    func matches(_ k: Int64, _ f: CGEventFlags) -> Bool { k == key && (f.rawValue & Shortcut.modMask) == mods }
    var text: String {
        var t = ""
        let f = CGEventFlags(rawValue: mods)
        if f.contains(.maskControl) { t += "\u{2303}" }
        if f.contains(.maskAlternate) { t += "\u{2325}" }
        if f.contains(.maskShift) { t += "\u{21E7}" }
        if f.contains(.maskCommand) { t += "\u{2318}" }
        return t + Shortcut.keyName(key)
    }
    static func keyName(_ k: Int64) -> String {
        let special: [Int64: String] = [126: "\u{2191}", 125: "\u{2193}", 123: "\u{2190}", 124: "\u{2192}",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
            109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19",
            49: "Bosluk", 36: "Return", 48: "Tab", 51: "Sil", 117: "Ileri sil", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down"]
        if let s = special[k] { return s }
        // Klavye duzenine gore harf
        if let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
            var dead: UInt32 = 0; var len = 0; var chars = [UniChar](repeating: 0, count: 4)
            let r = data.withUnsafeBytes { b in
                UCKeyTranslate(b.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(k), UInt16(kUCKeyActionDisplay), 0,
                               UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars) }
            if r == noErr, len > 0 { return String(utf16CodeUnits: chars, count: len).uppercased() }
        }
        return "Tus \(k)"
    }
}
enum Action: String, CaseIterable {
    case brightUp, brightDown
    var title: String { self == .brightUp ? "Parlaklik artir" : "Parlaklik azalt" }
    var media: Int { self == .brightUp ? 2 : 3 }
    var defaultShortcut: Shortcut {
        let co = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        return self == .brightUp ? Shortcut(key: 126, mods: co) : Shortcut(key: 125, mods: co)
    }
}
var shortcuts: [Action: Shortcut] = {
    var d: [Action: Shortcut] = [:]
    for a in Action.allCases {
        if let v = UserDefaults.standard.array(forKey: a.rawValue) as? [Int], v.count == 2 { d[a] = Shortcut(key: Int64(v[0]), mods: UInt64(v[1])) }
        else { d[a] = a.defaultShortcut }
    }
    return d
}()
func saveShortcut(_ a: Action, _ s: Shortcut?) {
    if let s = s { shortcuts[a] = s; UserDefaults.standard.set([Int(s.key), Int(s.mods)], forKey: a.rawValue) }
    else { shortcuts[a] = a.defaultShortcut; UserDefaults.standard.removeObject(forKey: a.rawValue) }
}
var recording: Action?            // menude "Degistir" secildiyse siradaki tus kombinasyonu buna kaydedilir
var recordingEnded: (() -> Void)?
var swallowedKeys = Set<Int64>()  // basmasi yutulan normal tuslar; birakmalari da yutulur

let callback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    if event.getIntegerValueField(.eventSourceUserData) == marker { return Unmanaged.passUnretained(event) }
    let m = !ddc.services.isEmpty && cursorOnThisMac()   // imlec bu Mac'in ekranlarinda degilse dokunma

    if type.rawValue == 14 {   // sistem tuslari
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return Unmanaged.passUnretained(event) }
        let code = (ns.data1 & 0xFFFF0000) >> 16
        let down = ((ns.data1 & 0xFF00) >> 8) == 0xA
        let isRepeat = (ns.data1 & 0x1) != 0
        note("sistem tusu \(code) \(down ? "asagi" : "yukari") monitor:\(m ? "evet" : "hayir")")
        // Hangi monitor komutu? (Cmd + klavye isigi tuslari 21/22 = parlaklik azalt/art)
        let action: Int?
        if code == 21 || code == 22 { action = event.flags.contains(.maskCommand) ? (code == 22 ? 2 : 3) : nil }
        else if [0, 1, 2, 3, 7].contains(code) { action = code }
        else { action = nil }
        guard let a = action else { return Unmanaged.passUnretained(event) }
        // Basma, tekrar ve birakma ayni yere gitmeli. Basma macOS'a gidip birakma yutulursa
        // macOS tusu basili sanar ve ses gostergesi ekranda takili kalir.
        if down {
            if isRepeat {
                if swallowedSys.contains(code) { handleMedia(a); return nil }
                return Unmanaged.passUnretained(event)
            }
            if m { swallowedSys.insert(code); handleMedia(a); return nil }
            swallowedSys.remove(code)
            return Unmanaged.passUnretained(event)
        }
        if swallowedSys.remove(code) != nil { return nil }
        return Unmanaged.passUnretained(event)
    }

    let key = event.getIntegerValueField(.keyboardEventKeycode)
    let fl = event.flags
    let isDown = type == .keyDown

    if !isDown {   // birakma, basmanin gittigi yere gider
        if swallowedKeys.remove(key) != nil { return nil }
        return Unmanaged.passUnretained(event)
    }
    if let a = recording {   // yeni kisayol kaydi
        swallowedKeys.insert(key)
        if key == 53 { note("kisayol kaydi iptal") }   // Esc
        else {
            let sc = Shortcut(key: key, mods: fl.rawValue & Shortcut.modMask)
            let fKeys: Set<Int64> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80]
            if sc.mods == 0 && !fKeys.contains(key) { note("tek tus olmaz: Ctrl/Option/Cmd ile ya da F tusu secin") }
            else { saveShortcut(a, sc); note("\(a.title) = \(sc.text)") }
        }
        recording = nil
        DispatchQueue.main.async { recordingEnded?() }
        return nil
    }
    let repeatKey = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    if repeatKey && swallowedKeys.contains(key) {   // basili tutulan kisayol tekrarlari
        for (a, sc) in shortcuts where sc.key == key { handleMedia(a.media) }
        return nil
    }
    for (a, sc) in shortcuts where sc.matches(key, fl) {
        note("\(a.title) \(sc.text) monitor:\(m ? "evet" : "hayir")")
        if m { swallowedKeys.insert(key); handleMedia(a.media); return nil }
    }
    // Bazi klavyelerin parlaklik tuslari (normal tus olarak gelir)
    if key == 144 || key == 145, m { swallowedKeys.insert(key); handleMedia(key == 144 ? 2 : 3); return nil }
    swallowedKeys.remove(key)
    return Unmanaged.passUnretained(event)
}

// MARK: - Menu cubugu
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var trusted = false

    func applicationDidFinishLaunching(_ n: Notification) {
        if let b = item.button {
            if let img = NSImage(systemSymbolName: "display", accessibilityDescription: "MonitorKeys") { img.isTemplate = true; b.image = img }
            else { b.title = "MK" }
        }
        menu.delegate = self
        item.menu = menu
        trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        startTap()
        ddc.scan()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in ddc.scan() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { ddc.scan() } }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            if tap == nil, AXIsProcessTrusted() { self?.startTap() } }
    }

    func startTap() {
        guard tap == nil else { return }
        let mask: CGEventMask = (1 << 14) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: callback, userInfo: nil) else { return }
        tap = t
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ a: Selector? = nil, tag: Int = 0) {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.isEnabled = a != nil; i.tag = tag; m.addItem(i) }
        add("MonitorKeys 1.2")
        add(tap == nil ? "Tus izni YOK: Erisilebilirlik'e ekleyin" : "Tus izni: tamam", tap == nil ? #selector(openAX) : nil)
        add(ddc.info)
        m.addItem(.separator())
        add("Kisayollar (imlec bu Mac'in ekranindayken):")
        add("   Ses: klavyenin ses artir / azalt / sessiz tuslari")
        add("   Parlaklik: klavyenin parlaklik tuslari (varsa)")
        for (n, a) in Action.allCases.enumerated() {
            let sc = shortcuts[a]!
            add("   \(a.title): \(sc.text)" + (recording == a ? "  <- yeni kisayola basin (Esc: iptal)" : ""))
            add("      Degistir...", #selector(record(_:)), tag: n)
        }
        if Action.allCases.contains(where: { shortcuts[$0] != $0.defaultShortcut }) { add("   Varsayilan kisayollara don", #selector(resetShortcuts)) }
        m.addItem(.separator())
        add("Son tuslar:"); for l in log.suffix(8) { add("   " + l) }; if log.isEmpty { add("   henuz tus gelmedi") }
        m.addItem(.separator())
        add("Monitoru yeniden tara", #selector(rescan))
        add("Cikis", #selector(quit))
    }
    @objc func record(_ s: NSMenuItem) {
        recording = Action.allCases[s.tag]
        item.button?.title = " kisayola basin"
        recordingEnded = { [weak self] in self?.item.button?.title = "" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in   // basilmazsa iptal
            if recording != nil { recording = nil; note("kisayol kaydi zaman asimi"); self?.item.button?.title = "" } }
    }
    @objc func resetShortcuts() { for a in Action.allCases { saveShortcut(a, nil) } }
    @objc func rescan() { ddc.scan() }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func openAX() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
