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
// A small panel with a search field over a list. Typing filters by name, username and
// host (every word must match, case-insensitive). Up/Down move, Return fills, Esc cancels,
// double-click fills.
final class Chooser: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    let all: [Entry]
    var shown: [Entry]
    var result: Entry?
    let panel: NSPanel
    let search = NSSearchField()
    let table = NSTableView()
    let countLabel = NSTextField(labelWithString: "")

    init(_ list: [Entry], title: String, subtitle: String, remembered: String?) {
        // Remembered choice first, the rest keep their order.
        var ordered = list
        if let r = remembered, let i = ordered.firstIndex(where: { $0.id == r }) { ordered.insert(ordered.remove(at: i), at: 0) }
        all = ordered; shown = ordered
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.title = title
        panel.level = .floating
        panel.delegate = self

        let content = panel.contentView!
        let sub = NSTextField(labelWithString: subtitle)
        sub.textColor = .secondaryLabelColor; sub.lineBreakMode = .byTruncatingMiddle
        search.placeholderString = "搜索名称、用户名或网址"
        search.delegate = self
        search.sendsSearchStringImmediately = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.width = 420
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 34
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(confirm)
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder

        countLabel.textColor = .secondaryLabelColor
        let ok = NSButton(title: "填入", target: self, action: #selector(confirm)); ok.keyEquivalent = "\r"
        let cancel = NSButton(title: "取消", target: self, action: #selector(dismiss)); cancel.keyEquivalent = "\u{1b}"

        for v in [sub, search, scroll, countLabel, ok, cancel] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            sub.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            sub.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            sub.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            search.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: sub.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: sub.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: sub.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sub.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: ok.topAnchor, constant: -12),
            ok.trailingAnchor.constraint(equalTo: sub.trailingAnchor),
            ok.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            cancel.trailingAnchor.constraint(equalTo: ok.leadingAnchor, constant: -8),
            cancel.centerYAnchor.constraint(equalTo: ok.centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: sub.leadingAnchor),
            countLabel.centerYAnchor.constraint(equalTo: ok.centerYAnchor),
        ])
        refresh()
    }

    func run() -> Entry? {
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
        NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return result
    }

    func haystack(_ e: Entry) -> String { ([e.name, e.user] + e.hosts).joined(separator: " ").lowercased() }

    func refresh() {
        let words = search.stringValue.lowercased().split(separator: " ").map(String.init)
        shown = words.isEmpty ? all : all.filter { e in let h = haystack(e); return words.allSatisfy { h.contains($0) } }
        table.reloadData()
        if !shown.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false); table.scrollRowToVisible(0) }
        countLabel.stringValue = "\(shown.count) / \(all.count)"
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    // Arrow keys and Return work while the cursor stays in the search field.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let row = table.selectedRow
        switch sel {
        case #selector(NSResponder.moveDown(_:)):
            if row + 1 < shown.count { table.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false); table.scrollRowToVisible(row + 1) }
            return true
        case #selector(NSResponder.moveUp(_:)):
            if row > 0 { table.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false); table.scrollRowToVisible(row - 1) }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            confirm(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss(); return true
        default:
            return false
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = shown[row]
        let cell = NSTableCellView()
        let name = NSTextField(labelWithString: e.name.isEmpty ? (e.hosts.first ?? "?") : e.name)
        name.font = .systemFont(ofSize: 13, weight: .medium); name.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: [e.user, e.hosts.first ?? ""].filter { !$0.isEmpty }.joined(separator: "  ·  "))
        detail.font = .systemFont(ofSize: 11); detail.textColor = .secondaryLabelColor; detail.lineBreakMode = .byTruncatingTail
        for v in [name, detail] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        NSLayoutConstraint.activate([
            name.topAnchor.constraint(equalTo: cell.topAnchor, constant: 2),
            name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            name.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            detail.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 1),
            detail.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: name.trailingAnchor),
        ])
        return cell
    }

    @objc func confirm() {
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { NSSound.beep(); return }
        result = shown[row]
        NSApp.stopModal()
    }

    @objc func dismiss() { result = nil; NSApp.stopModal() }

    func windowWillClose(_ notification: Notification) { if result == nil { NSApp.stopModal() } }
}

func choose(_ list: [Entry], host: String, title: String, force: Bool) -> Entry? {
    if list.count == 1 && !force { return list[0] }
    let remembered = UserDefaults.standard.string(forKey: "choice." + host)
    let chooser = Chooser(list, title: title, subtitle: host, remembered: remembered)
    guard let e = chooser.run() else { return nil }
    UserDefaults.standard.set(e.id, forKey: "choice." + host)
    return e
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
    let force = pageHost == nil || !matched
    let title = !matched ? "没有匹配的账号，手动选一个" : (pageHost == nil ? "读不到当前页面地址，确认要填的账号" : "选择账号")
    let asked = force || list.count > 1
    guard let entry = choose(list, host: host, title: title, force: force) else { log("cancelled host=\(host)"); return }
    if asked { front.activate(options: []); usleep(500_000) }
    waitModifiersUp()
    let tag = "app=\(appName) host=\(host) pageHostRead=\(pageHost != nil) matched=\(matched)"

    // The current one-time code of the entry, or nil when the entry stores none.
    func totp() -> String? {
        let (rc, out) = rbw(["code", entry.id])
        let c = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return rc == 0 && !c.isEmpty ? c : nil
    }

    if hotkey == 2 {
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
    for (id, code) in [(1, kVK_ANSI_L), (2, kVK_ANSI_T)] {
        var ref: EventHotKeyRef?
        let st = RegisterEventHotKey(UInt32(code), UInt32(controlKey | optionKey),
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
