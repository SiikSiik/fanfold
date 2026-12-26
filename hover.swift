// Fanfold 도우미: 독의 폴더 아이콘에 마우스를 잠깐 올리면 폴더를 펼친다.
// 독이 어느 아이콘을 가리키는지만 읽는다(손쉬운 사용 권한). 폴더를 여는 일은 각 폴더 앱이 한다.
import AppKit
import ServiceManagement

/// 머물러야 열리는 시간과, 다른 아이콘에서 머물면 닫히는 시간.
/// `defaults write local.dockfolderhover openDelay -float 0.1`로 바꾸면 바로 적용된다(다시 빌드하면 권한을 또 켜야 하므로).
func setting(_ key: String, _ standard: Double) -> Double { UserDefaults.standard.object(forKey: key) == nil ? standard : UserDefaults.standard.double(forKey: key) }
var openDelay: Double { setting("openDelay", 0.1) }
var switchDelay: Double { setting("switchDelay", 0.05) } // 폴더가 열려 있을 때 옆 폴더로 바꾸는 시간
var leaveDelay: Double { setting("leaveDelay", 0.25) }
let signalName = Notification.Name("local.dockfolder.hover")
let debug = UserDefaults.standard.bool(forKey: "debug")
func log(_ s: String) { if debug { NSLog("%{public}@", s) } }

struct Tile { let url: URL?, frame: CGRect
    var id: String? {                                    // 우리 폴더 앱이면 식별자
        guard let url, let p = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")), let i = p["CFBundleIdentifier"] as? String, i.hasPrefix("local.dockfolder.") else { return nil }
        return i
    }
}

func attr<T>(_ e: AXUIElement, _ k: String) -> T? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v as? T : nil }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero, v: CFTypeRef?
    if AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &v) == .success, let v { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &v) == .success, let v { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}

final class Helper: NSObject, NSApplicationDelegate {
    var list: AXUIElement?, observer: AXObserver?, exit: DispatchSourceProcess?
    var pending: Timer?, retry: Timer?, clicks: Any?
    var current: URL?, blocked: URL?, opened: String?

    func applicationDidFinishLaunching(_ n: Notification) {
        if SMAppService.mainApp.status != .enabled { do { try SMAppService.mainApp.register() } catch { NSLog("로그인 항목 등록 실패: %@", "\(error)") } }
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            self.clicked()
        }
        attach()
        // 손쉬운 사용 스위치를 껐다 켜면 독과의 연결이 말없이 끊긴다. 가끔 확인해서 다시 붙는다.
        let t = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, let l = self.list, (attr(l, kAXRoleAttribute) as String?) == nil else { return }
            self.attach()
        }
        t.tolerance = 1
    }

    /// 누른 아이콘은 벗어났다 돌아올 때까지 다시 펼치지 않는다. 다른 곳을 누른 것은 상관없다.
    func clicked() {
        pending?.invalidate()
        if let t = selected(), over(t.frame) { blocked = t.url }
    }

    /// 마우스가 정말 이 아이콘 위에 있는지. 독은 마우스가 떠나도 알려 주지 않고 마지막 아이콘을 계속 가리킨다고 답할 때가 있다(실측).
    func over(_ f: CGRect) -> Bool {
        guard let c = CGEvent(source: nil)?.location else { return false }
        let s = NSScreen.screens.first?.frame ?? .zero, reach = max(f.width, f.height) + 40   // 독이 올라오는 중일 수 있어 화면 끝에서부터 잰다
        let alongX = abs(c.x - f.midX) <= f.width / 2 + 4, alongY = abs(c.y - f.midY) <= f.height / 2 + 4
        return (alongX && c.y >= s.height - reach) || (alongY && (c.x <= reach || c.x >= s.width - reach))
    }

    /// 독에 붙는다. 권한이 아직 없거나 독이 다시 시작되는 중이면 1초마다 다시 해 본다.
    func attach() {
        retry?.invalidate(); observer = nil; list = nil; current = nil; opened = nil
        let ok: Bool = {
            guard AXIsProcessTrusted(), let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return false }
            let dock = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(dock, 0.5)
            guard let kids: [AXUIElement] = attr(dock, kAXChildrenAttribute), let l = kids.first(where: { (attr($0, kAXRoleAttribute) as String?) == kAXListRole }) else { return false }
            var o: AXObserver?
            guard AXObserverCreate(pid, { _, _, _, me in Unmanaged<Helper>.fromOpaque(me!).takeUnretainedValue().changed() }, &o) == .success, let o else { return false }
            guard AXObserverAddNotification(o, l, kAXSelectedChildrenChangedNotification as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success else { return false }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            list = l; observer = o
            warmUp(l)
            exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            exit?.setEventHandler { [weak self] in self?.exit?.cancel(); self?.attach() }
            exit?.resume()
            return true
        }()
        log(ok ? "독에 연결됨" : "대기 중 (권한 \(AXIsProcessTrusted()))")
        if !ok { retry = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.attach() } }
    }

    /// 독에 있는 폴더 앱을 창 없이 미리 켜 둔다. 꺼져 있으면 처음 펼칠 때 0.7초쯤 걸린다.
    func warmUp(_ l: AXUIElement) {
        for e in (attr(l, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
            let t = Tile(url: attr(e, kAXURLAttribute), frame: .zero)
            guard let url = t.url, let id = t.id, !NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { !$0.isTerminated }) else { continue }
            let c = NSWorkspace.OpenConfiguration()
            c.activates = false; c.addsToRecentItems = false; c.arguments = ["--idle"]
            NSWorkspace.shared.openApplication(at: url, configuration: c)
        }
    }

    func selected() -> Tile? {
        guard let list, let s: [AXUIElement] = attr(list, kAXSelectedChildrenAttribute), let e = s.first else { return nil }
        return Tile(url: attr(e, kAXURLAttribute), frame: frame(e))
    }

    func changed() {
        pending?.invalidate()
        let found = selected()
        guard let t = found, over(t.frame) else {         // 독을 떠났다
            current = nil
            pending = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in self?.blocked = nil; self?.opened = nil }
            return
        }
        current = t.url
        if blocked != nil, blocked != t.url { blocked = nil }
        let id = t.id
        log("가리킴: \(t.url?.lastPathComponent ?? "-") \(t.frame)")
        if let id {
            guard blocked == nil else { return }
            pending = Timer.scheduledTimer(withTimeInterval: opened == nil ? openDelay : switchDelay, repeats: false) { [weak self] _ in self?.open(id, t) }
        } else if opened != nil {
            pending = Timer.scheduledTimer(withTimeInterval: leaveDelay, repeats: false) { [weak self] _ in
                guard let self, self.selected()?.url == t.url else { return }
                self.opened = nil; self.post("-", nil)
            }
        }
    }

    func open(_ id: String, _ t: Tile) {
        guard let url = t.url, NSEvent.pressedMouseButtons == 0, let now = selected(), now.url == url, over(now.frame) else { return }
        let f = now.frame, h = NSScreen.screens.first?.frame.height ?? 0
        let at = "\(f.midX),\(h - f.midY)"                // 화면 아래가 0인 좌표로
        opened = id
        log("펼침: \(id) \(at)")
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { !$0.isTerminated }) { post(id, at); return }
        post(id, at)                                     // 열려 있던 다른 폴더를 닫는다
        let c = NSWorkspace.OpenConfiguration()
        c.activates = false; c.addsToRecentItems = false; c.arguments = ["--hover=\(at)"]
        NSWorkspace.shared.openApplication(at: url, configuration: c)
    }
    func post(_ object: String, _ at: String?) {
        DistributedNotificationCenter.default().postNotificationName(signalName, object: object, userInfo: at.map { ["at": $0] }, deliverImmediately: true)
    }

    /// 이미 켜진 도우미를 다시 열면 상태를 보여 주고 끌 수 있게 한다.
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool {
        let a = NSAlert()
        a.messageText = list != nil ? "마우스를 올리면 폴더가 펼쳐져요" : "손쉬운 사용 권한이 필요해요"
        a.informativeText = list != nil ? "끄면 전처럼 눌렀을 때만 열려요." : "시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 'Fanfold 도우미'를 켜 주세요."
        a.addButton(withTitle: list != nil ? "닫기" : "설정 열기"); a.addButton(withTitle: "도우미 끄기")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertSecondButtonReturn { try? SMAppService.mainApp.unregister(); NSApp.terminate(nil) }
        else if list == nil { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
        return false
    }
}

if CommandLine.arguments.contains("--unregister") { try? SMAppService.mainApp.unregister(); exit(0) }   // 삭제용: 로그인할 때 켜지지 않게
let app = NSApplication.shared, helper = Helper()
app.delegate = helper
app.setActivationPolicy(.accessory)
app.run()
