// SPDX-License-Identifier: GPL-3.0-or-later
// PakeFill: global hotkeys that fill a login from the Bitwarden vault (via rbw)
// into the frontmost Pake app.  ⌃⌥L = username + password,  ⌃⌥T = one-time code.
// Secrets are never logged. A password is pasted only into a field the system
// reports as a secure text field; otherwise it is left on the clipboard for 30 s.
import Cocoa
import Carbon.HIToolbox
import ApplicationServices

// PAKEFILL_HOME holds apps.tsv (name<TAB>url per line) and logs/. Default: ~/pake-apps
let base = ProcessInfo.processInfo.environment["PAKEFILL_HOME"] ?? (NSHomeDirectory() + "/pake-apps")
let rbwPath = ["/opt/homebrew/bin/rbw", "/usr/local/bin/rbw", NSHomeDirectory() + "/.cargo/bin/rbw"]
    .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/opt/homebrew/bin/rbw"
let logPath = base + "/logs/pakefill.log"
try? FileManager.default.createDirectory(atPath: base + "/logs", withIntermediateDirectories: true)

func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = "\(f.string(from: Date())) \(s)\n"
    if let h = FileHandle(forWritingAtPath: logPath) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
    else { try? line.write(toFile: logPath, atomically: true, encoding: .utf8) }
}

func rbw(_ args: [String]) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: rbwPath); p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"; p.environment = env
    let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "") }
    let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

func notify(_ msg: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "display notification \"\(msg)\" with title \"Pake 密码填充\""]
    try? p.run()
}

// ---------- vault ----------
struct Entry { let id: String; let name: String; let user: String; let hosts: [String] }

func hostOf(_ s: String) -> String? {
    if let h = URL(string: s)?.host { return h.lowercased() }
    if let h = URL(string: "https://" + s)?.host { return h.lowercased() }
    return nil
}
let twoPartSuffixes: Set<String> = ["co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au", "co.nz", "co.jp", "com.cn", "net.cn", "org.cn", "com.hk", "com.tw", "com.sg", "com.br", "co.in", "co.kr", "com.mx", "co.za"]
func baseDomain(_ h: String) -> String {
    let p = h.split(separator: ".").map(String.init)
    if p.count >= 3, twoPartSuffixes.contains(p.suffix(2).joined(separator: ".")) { return p.suffix(3).joined(separator: ".") }
    return p.suffix(2).joined(separator: ".")
}

func loadEntries() -> [Entry] {
    let (rc, out) = rbw(["list", "--raw"])
    guard rc == 0, let data = out.data(using: .utf8),
          let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
    var res: [Entry] = []
    for d in arr {
        guard (d["type"] as? String) == "Login", let id = d["id"] as? String else { continue }
        var hosts: [String] = []
        for u in (d["uris"] as? [Any]) ?? [] {
            if let s = u as? String, let h = hostOf(s) { hosts.append(h) }
            else if let m = u as? [String: Any], let s = m["uri"] as? String, let h = hostOf(s) { hosts.append(h) }
        }
        res.append(Entry(id: id, name: (d["name"] as? String) ?? "", user: (d["user"] as? String) ?? "", hosts: hosts))
    }
    return res
}

func candidates(_ all: [Entry], host: String) -> [Entry] {
    let exact = all.filter { $0.hosts.contains(host) }
    if !exact.isEmpty { return exact }
    let b = baseDomain(host)
    return all.filter { $0.hosts.contains { baseDomain($0) == b } }
}

// ---------- accessibility ----------
func axAttr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}

// Page address of the app's front window. Searches windows only: the menu bar is large.
func findWebURL(_ app: AXUIElement) -> URL? {
    var roots: [AXUIElement] = []
    if let w = axAttr(app, kAXFocusedWindowAttribute) { roots.append(w as! AXUIElement) }
    if let w = axAttr(app, kAXMainWindowAttribute) { roots.append(w as! AXUIElement) }
    roots += (axAttr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    for root in roots {
        var queue: [(AXUIElement, Int)] = [(root, 0)]; var seen = 0
        while !queue.isEmpty && seen < 400 {
            let (el, depth) = queue.removeFirst(); seen += 1
            if (axAttr(el, kAXRoleAttribute) as? String) == "AXWebArea", let u = axAttr(el, "AXURL") {
                if let url = u as? URL { return url }
                if let url = URL(string: "\(u)") { return url }
            }
            if depth < 8, let kids = axAttr(el, kAXChildrenAttribute) as? [AXUIElement] {
                for k in kids { queue.append((k, depth + 1)) }
            }
        }
    }
    return nil
}

enum Focus {
    case secure, other, unknown
    case text(code: Bool)  // a plain text field; code is true when it asks for a one-time code
}
func focusKind(_ app: AXUIElement) -> Focus {
    guard let f = axAttr(app, kAXFocusedUIElementAttribute) else { return .unknown }
    let el = f as! AXUIElement
    guard let role = axAttr(el, kAXRoleAttribute) as? String else { return .unknown }
    if (axAttr(el, kAXSubroleAttribute) as? String) == "AXSecureTextField" { return .secure }
    if ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) { return .text(code: isCodeField(el)) }
    return .other
}

// A one-time-code field, judged by the words the page puts on it (placeholder,
// label, id). WebKit does not expose autocomplete="one-time-code" to AX.
let codeWords = ["one-time", "onetime", "otp", "totp", "2fa", "two-factor", "two factor", "mfa",
                 "verification code", "authentication code", "security code", "auth code",
                 "6-digit", "6 digit", "authenticator", "验证码", "动态码", "校验码", "認証コード"]
func isCodeField(_ el: AXUIElement) -> Bool {
    var parts: [String] = []
    for a in ["AXPlaceholderValue", kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute, "AXDOMIdentifier"] {
        if let s = axAttr(el, a) as? String { parts.append(s) }
    }
    if let t = axAttr(el, kAXTitleUIElementAttribute), let s = axAttr(t as! AXUIElement, kAXValueAttribute) as? String {
        parts.append(s)
    }
    let text = parts.joined(separator: " ").lowercased()
    return codeWords.contains { text.contains($0) }
}

func packagedHost(appName: String) -> String? {
    guard let txt = try? String(contentsOfFile: base + "/apps.tsv", encoding: .utf8) else { return nil }
    for line in txt.split(separator: "\n") {
        let c = line.split(separator: "\t", omittingEmptySubsequences: false)
        if c.count >= 2, String(c[0]) == appName { return hostOf(String(c[1])) }
    }
    return nil
}

// ---------- typing ----------
func waitModifiersUp() {
    for _ in 0..<40 {
        let f = CGEventSource.flagsState(.combinedSessionState)
        if !f.contains(.maskControl) && !f.contains(.maskAlternate) && !f.contains(.maskCommand) && !f.contains(.maskShift) { return }
        usleep(50_000)
    }
}
func key(_ code: Int, cmd: Bool = false) {
    let src = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down)
        e?.flags = cmd ? .maskCommand : []
        e?.post(tap: .cghidEventTap)
        usleep(20_000)
    }
    usleep(120_000)
}
let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
func paste(_ s: String) {
    let pb = NSPasteboard.general; let old = pb.string(forType: .string)
    pb.clearContents(); pb.setString(s, forType: .string); pb.setString("", forType: concealed)
    key(kVK_ANSI_V, cmd: true); usleep(250_000)
    pb.clearContents(); if let o = old { pb.setString(o, forType: .string) }
}
func copyBriefly(_ s: String) {
    let pb = NSPasteboard.general
    pb.clearContents(); pb.setString(s, forType: .string); pb.setString("", forType: concealed)
    let count = pb.changeCount
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { if pb.changeCount == count { pb.clearContents() } }
}

// ---------- chooser ----------
// Returns the account and whether a dialog was shown. Without `force`, a single
// match or the account last chosen for this host is used without asking.
func choose(_ list: [Entry], host: String, title: String, force: Bool) -> (Entry, Bool)? {
    if list.count == 1 && !force { return (list[0], false) }
    let remembered = UserDefaults.standard.string(forKey: "choice." + host)
    if !force, let id = remembered, let e = list.first(where: { $0.id == id }) { return (e, false) }
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert(); a.messageText = title; a.informativeText = host
    let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 26))
    for (i, e) in list.enumerated() {
        let item = NSMenuItem(title: e.user.isEmpty ? e.name : "\(e.name) — \(e.user)", action: nil, keyEquivalent: "")
        item.tag = i; pop.menu?.addItem(item)
        if e.id == remembered { pop.select(item) }
    }
    a.accessoryView = pop; a.addButton(withTitle: "填入"); a.addButton(withTitle: "取消")
    a.window.level = .floating
    guard a.runModal() == .alertFirstButtonReturn, let sel = pop.selectedItem else { return nil }
    let e = list[sel.tag]; UserDefaults.standard.set(e.id, forKey: "choice." + host)
    return (e, true)
}

// ---------- main action ----------
func handle(_ hotkey: UInt32) {
    guard let front = NSWorkspace.shared.frontmostApplication,
          let exe = front.executableURL?.lastPathComponent, exe.hasPrefix("pake-") else {
        notify("当前窗口不是 Pake 应用"); return
    }
    guard AXIsProcessTrusted() else {
        notify("需要先在系统设置里给 PakeFill 辅助功能权限")
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        return
    }
    let appName = front.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
    let axApp = AXUIElementCreateApplication(front.processIdentifier)
    let pageHost = findWebURL(axApp)?.host?.lowercased()
    let pkgHost = packagedHost(appName: appName)
    guard let host = pageHost ?? pkgHost else { notify("认不出当前网站"); log("no host app=\(appName)"); return }

    if rbw(["unlocked"]).0 != 0 { _ = rbw(["unlock"]) }
    let all = loadEntries()
    if all.isEmpty { notify("读不到密码库，请先解锁 rbw"); log("vault empty/locked"); return }
    var list = candidates(all, host: host)
    let matched = !list.isEmpty
    if list.isEmpty { list = all.sorted { $0.name.lowercased() < $1.name.lowercased() } }
    // Ask before filling whenever the page address could not be read, or nothing matched.
    // ⌃⌥⇧L / ⌃⌥⇧T (ids 3, 4) always show the chooser, to switch accounts.
    let pick = hotkey >= 3
    let force = pageHost == nil || !matched || pick
    let title = !matched ? "没有匹配的账号，手动选一个" : (pageHost == nil ? "读不到当前页面地址，确认要填的账号" : "选择账号")
    guard let (entry, asked) = choose(list, host: host, title: title, force: force) else { log("cancelled host=\(host)"); return }
    if asked { front.activate(options: []); usleep(500_000) }
    waitModifiersUp()
    let tag = "app=\(appName) host=\(host) pageHostRead=\(pageHost != nil) matched=\(matched)"

    // The current one-time code of the entry, or nil when the entry stores none.
    func totp() -> String? {
        let (rc, out) = rbw(["code", entry.id])
        let c = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return rc == 0 && !c.isEmpty ? c : nil
    }

    if hotkey == 2 || hotkey == 4 {
        guard let c = totp() else { notify("这个账号在 Bitwarden 里没有存验证码"); log("no totp \(tag)"); return }
        if case .other = focusKind(axApp) { copyBriefly(c); notify("验证码已复制，30 秒内按 ⌘V 粘贴"); log("totp copied \(tag)"); return }
        paste(c); log("totp filled \(tag)"); return
    }

    // ⌃⌥L on a one-time-code field (a two-step login's second page): fill the code.
    if case .text(code: true) = focusKind(axApp) {
        guard let c = totp() else { notify("这个账号在 Bitwarden 里没有存验证码"); log("no totp \(tag)"); return }
        paste(c); log("login filled fields=totp \(tag)"); return
    }

    let (rc, raw) = rbw(["get", "--raw", entry.id])
    guard rc == 0, let d = raw.data(using: .utf8),
          let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let data = obj["data"] as? [String: Any] else { notify("读取账号失败"); log("get failed \(tag)"); return }
    let user = (data["username"] as? String) ?? "", pass = (data["password"] as? String) ?? ""

    // After the password: when the next field asks for a one-time code, fill it too.
    // Only moves focus when the entry has a code, so other logins behave as before.
    func codeAfterPassword() -> String {
        guard let c = totp() else { return "" }
        key(kVK_Tab); usleep(200_000)
        guard case .text(code: true) = focusKind(axApp) else { return "" }
        paste(c); return "+totp"
    }

    switch focusKind(axApp) {
    case .secure:
        paste(pass); log("login filled fields=password\(codeAfterPassword()) \(tag)")
    case .other:
        notify("先点一下用户名或密码输入框，再按 ⌃⌥L"); log("focus not a text field \(tag)")
    case .text, .unknown:
        if !user.isEmpty { paste(user) }
        key(kVK_Tab); usleep(200_000)
        switch focusKind(axApp) {
        case .secure:
            paste(pass); log("login filled fields=username+password\(codeAfterPassword()) \(tag)")
        case .unknown:
            copyBriefly(pass); notify("已填用户名。密码已复制，30 秒内在密码框按 ⌘V"); log("login username filled, password copied \(tag)")
        default:
            notify("已填用户名。到密码页后再按一次 ⌃⌥L"); log("login filled fields=username \(tag)")
        }
    }
}

// ---------- hotkeys ----------
var handlerRef: EventHandlerRef?
func registerHotkeys() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, ev, _ in
        var hk = EventHotKeyID()
        GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                          MemoryLayout<EventHotKeyID>.size, nil, &hk)
        let id = hk.id
        DispatchQueue.main.async { handle(id) }
        return noErr
    }, 1, &spec, nil, &handlerRef)
    let plain = controlKey | optionKey, shifted = controlKey | optionKey | shiftKey
    for (id, code, mods) in [(1, kVK_ANSI_L, plain), (2, kVK_ANSI_T, plain), (3, kVK_ANSI_L, shifted), (4, kVK_ANSI_T, shifted)] {
        var ref: EventHotKeyRef?
        let st = RegisterEventHotKey(UInt32(code), UInt32(mods),
                                     EventHotKeyID(signature: OSType(0x50414B46), id: UInt32(id)),
                                     GetApplicationEventTarget(), 0, &ref)
        log("hotkey \(id) register status=\(st)")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.contains("--check") {
    // Counts only, never names or secrets.
    print("accessibility=\(AXIsProcessTrusted()) rbwUnlocked=\(rbw(["unlocked"]).0 == 0)")
    let all = loadEntries(); print("logins=\(all.count) withUri=\(all.filter { !$0.hosts.isEmpty }.count)")
    if let txt = try? String(contentsOfFile: base + "/apps.tsv", encoding: .utf8) {
        for line in txt.split(separator: "\n") where !line.hasPrefix("#") {
            let c = line.split(separator: "\t", omittingEmptySubsequences: false)
            if c.count >= 2, let h = hostOf(String(c[1])) { print("\(c[0])\t\(h)\tmatches=\(candidates(all, host: h).count)") }
        }
    }
    exit(0)
}
if CommandLine.arguments.contains("--probe") {
    // Read-only: which host each running Pake app shows. Types nothing.
    for r in NSWorkspace.shared.runningApplications {
        guard let exe = r.executableURL?.lastPathComponent, exe.hasPrefix("pake-") else { continue }
        let name = r.bundleURL?.deletingPathExtension().lastPathComponent ?? exe
        let ax = AXUIElementCreateApplication(r.processIdentifier)
        let wins = (axAttr(ax, kAXWindowsAttribute) as? [AXUIElement])?.count ?? 0
        print("\(name)\twindows=\(wins)\tpageHost=\(findWebURL(ax)?.host ?? "-")\tpkgHost=\(packagedHost(appName: name) ?? "-")")
    }
    exit(0)
}
log("PakeFill start trusted=\(AXIsProcessTrusted())")
if !AXIsProcessTrusted() {
    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
}
registerHotkeys()
app.run()
