import Cocoa
import IOKit
import ApplicationServices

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
let kM: Int64 = 46
let marker: Int64 = 0x4D4B   // kendi urettigimiz olaylari ayirt etmek icin
var mHeld = false, mUsed = false, mLast = Date.distantPast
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
func mActive() -> Bool { mHeld && Date().timeIntervalSince(mLast) < 8 }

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

// M, basildigi anda normal yazilir (gecikme yok). M basiliyken medya tusu gelirse
// yazilan "m" bir Backspace ile geri alinir ve komut monitore gider.
func claimM() {
    if false {
        mUsed = true
        for d in [true, false] {
            if let e = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: d) {
                e.setIntegerValueField(.eventSourceUserData, value: marker); e.post(tap: .cgSessionEventTap)
            }
        }
    }
}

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
    let repeatKey = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

    if key == kM {
        if isDown {
            if fl.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate]) {
                if repeatKey && mHeld { mLast = Date(); return nil }   // tekrarlari yut
                mHeld = true; mUsed = false; mLast = Date()
            }
        } else if type == .keyUp { mHeld = false }
        return Unmanaged.passUnretained(event)
    }

    // F tuslari / Apple parlaklik tuslari (klavye ayari "standart islev" ise) M basiliyken
    if isDown {
        if fl.contains(.maskCommand) && (key == 118 || key == 96) {
            note("cmd+F\(key == 118 ? 4 : 5)")
            if m { handleMedia(key == 96 ? 2 : 3); return nil }
        }
        // Ctrl+Option+Yukari/Asagi ok = parlaklik (parlaklik tusu olmayan klavyeler icin)
        if fl.contains(.maskControl) && fl.contains(.maskAlternate) && (key == 126 || key == 125) {
            note("ctrl+opt+ok \(key == 126 ? "yukari" : "asagi")")
            if m { handleMedia(key == 126 ? 2 : 3); return nil }
        }
        let map: [Int64: Int] = [122: 3, 120: 2, 144: 2, 145: 3, 109: 7, 103: 1, 111: 0]
        if let c = map[key] {
            note("klavye tusu \(key) monitor:\(m ? "evet" : "hayir")")
            if m { handleMedia(c); return nil }
        } else { note("tus \(key)") }
    }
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
        func add(_ t: String, _ a: Selector? = nil) { let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.isEnabled = a != nil; m.addItem(i) }
        add("MonitorKeys 1.1 (ses/parlaklik tuslari = monitor)")
        add(tap == nil ? "Tus izni YOK: Erisilebilirlik'e ekleyin" : "Tus izni: tamam", tap == nil ? #selector(openAX) : nil)
        add(ddc.info)
        add("Son tuslar:"); for l in log.suffix(14) { add("   " + l) }; if log.isEmpty { add("   henuz tus gelmedi") }
        m.addItem(.separator())
        add("Monitoru yeniden tara", #selector(rescan))
        add("Cikis", #selector(quit))
    }
    @objc func rescan() { ddc.scan() }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func openAX() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
