// ax.swift: a small accessibility-API helper for the UI smoke check (see run.sh).
//
// Usage (every command takes the target process id first):
//   ax trusted                                   exit 0 when this process may use the accessibility API, else 1
//   ax <pid> windows                             one line per window: title <TAB> x,y,w,h <TAB> main|-
//   ax <pid> tree [win]                          indented dump of the windows whose title contains `win`
//   ax <pid> list <win|-> <role|-> [label]       matching elements: role <TAB> title <TAB> value <TAB> desc <TAB> enabled <TAB> x,y,w,h
//   ax <pid> press <win|-> <role> <label>        AXPress the first match; prints "pressed" or exits 1
//   ax <pid> pressenabled <win|-> <role> <label> AXPress the first ENABLED match (e.g. the first live "Review..." of a list)
//   ax <pid> value <win|-> <role> <label>        prints the AXValue of the first match
//   ax <pid> set <win|-> <role> <label> <text>   sets the AXValue of the first match (a text field); no key event is posted
//   ax <pid> shot <win> <png>                    PNG of the window (a sheet drawn over it included) by its CGWindowID, never
//                                                the screen: prints "shot <w>x<h>" or "no window"
//   ax <pid> texts <win|->                       every static text / text area value, one per line
//   ax <pid> menu <win|-> <role> <label> [item]  AXPress a menu button / AXShowMenu and print its items (and press `item`)
//   ax <pid> context <win|-> <role> <label>      AXShowMenu on the first match and print the items it shows
//   ax <pid> escape                              dismiss an open menu (AXCancel on the app's open menus)
// `win` is a substring of the window title ("-" = any window). A `label` matches when it is a substring of the
// element's title, description, value, help or identifier ("=Save" = equal to one of them, not a substring). Everything goes through the accessibility API by pid: no
// mouse or keyboard event is posted, so a check never moves the owner's pointer.
import Cocoa
import ApplicationServices

func attr(_ e: AXUIElement, _ a: String) -> Any? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
}
func str(_ e: AXUIElement, _ a: String) -> String {
    if let s = attr(e, a) as? String { return s }
    if let n = attr(e, a) as? NSNumber { return n.stringValue }
    return ""
}
func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func frame(_ e: AXUIElement) -> String {
    var p = CGPoint.zero, s = CGSize.zero
    if let pv = attr(e, kAXPositionAttribute), CFGetTypeID(pv as CFTypeRef) == AXValueGetTypeID() { AXValueGetValue(pv as! AXValue, .cgPoint, &p) }
    if let sv = attr(e, kAXSizeAttribute), CFGetTypeID(sv as CFTypeRef) == AXValueGetTypeID() { AXValueGetValue(sv as! AXValue, .cgSize, &s) }
    return "\(Int(p.x)),\(Int(p.y)),\(Int(s.width)),\(Int(s.height))"
}
func clean(_ s: String) -> String {
    s.replacingOccurrences(of: "\n", with: "\u{23CE}").replacingOccurrences(of: "\t", with: " ")
}
func labels(_ e: AXUIElement) -> [String] {
    var out = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute, kAXIdentifierAttribute].map { str(e, $0 as String) }
    // A SwiftUI Form row draws a switch's name as a sibling text and links it through AXTitleUIElement; a screen reader
    // reads that name, so a check may find the switch by it.
    var t: CFTypeRef?
    if AXUIElementCopyAttributeValue(e, "AXTitleUIElement" as CFString, &t) == .success, let t, CFGetTypeID(t) == AXUIElementGetTypeID() {
        let te = t as! AXUIElement
        out.append(str(te, kAXValueAttribute)); out.append(str(te, kAXTitleAttribute))
    }
    return out
}
func matches(_ e: AXUIElement, role: String, label: String) -> Bool {
    if role != "-", str(e, kAXRoleAttribute) != role { return false }
    if label.isEmpty { return true }
    if label.hasPrefix("=") { let want = String(label.dropFirst()); return labels(e).contains { $0 == want } }   // "=Save": exactly
    return labels(e).contains { $0.contains(label) }
}
func walk(_ e: AXUIElement, depth: Int = 0, _ visit: (AXUIElement, Int) -> Bool) {
    if depth > 40 { return }
    if !visit(e, depth) { return }
    for c in children(e) { walk(c, depth: depth + 1, visit) }
}
func windows(_ app: AXUIElement, _ want: String) -> [AXUIElement] {
    let all = (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    return want == "-" || want.isEmpty ? all : all.filter { str($0, kAXTitleAttribute).contains(want) }
}
func find(_ app: AXUIElement, win: String, role: String, label: String) -> [AXUIElement] {
    var out: [AXUIElement] = []
    for w in windows(app, win) { walk(w) { e, _ in if matches(e, role: role, label: label) { out.append(e) }; return true } }
    return out
}
func row(_ e: AXUIElement) -> String {
    [str(e, kAXRoleAttribute), clean(str(e, kAXTitleAttribute)), clean(str(e, kAXValueAttribute)), clean(str(e, kAXDescriptionAttribute)),
     (attr(e, kAXEnabledAttribute) as? Bool).map { $0 ? "enabled" : "disabled" } ?? "-", frame(e)].joined(separator: "\t")
}
/// The items of whatever menu is open under `e` (or under the app), one title per line.
func menuItems(_ root: AXUIElement) -> [AXUIElement] {
    var items: [AXUIElement] = []
    walk(root) { e, _ in
        if str(e, kAXRoleAttribute) == kAXMenuItemRole as String { items.append(e) }
        return true
    }
    return items
}

let args = CommandLine.arguments
if args.count >= 2, args[1] == "trusted" { exit(AXIsProcessTrusted() ? 0 : 1) }
guard args.count >= 3, let pid = pid_t(args[1]) else { FileHandle.standardError.write(Data("usage: see the header of ax.swift\n".utf8)); exit(2) }
guard AXIsProcessTrusted() else { print("NO-AX-TRUST"); exit(3) }
let app = AXUIElementCreateApplication(pid)
let cmd = args[2]
func arg(_ i: Int, _ d: String = "") -> String { args.count > i ? args[i] : d }

switch cmd {
case "windows":
    for w in (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        print("\(clean(str(w, kAXTitleAttribute)))\t\(frame(w))\t\((attr(w, kAXMainAttribute) as? Bool) == true ? "main" : "-")")
    }
case "tree":
    for w in windows(app, arg(3, "-")) {
        print("WINDOW \(str(w, kAXTitleAttribute)) \(frame(w))")
        walk(w) { e, d in
            var text = clean(str(e, kAXValueAttribute))
            if text.isEmpty { text = clean(str(e, kAXTitleAttribute)) }
            if text.isEmpty { text = clean(str(e, kAXDescriptionAttribute)) }
            if text.count > 120 { text = String(text.prefix(120)) + "..." }
            print(String(repeating: " ", count: d + 1) + str(e, kAXRoleAttribute) + " | " + text + " | " + frame(e))
            return true
        }
    }
case "list":
    for e in find(app, win: arg(3, "-"), role: arg(4, "-"), label: arg(5)) { print(row(e)) }
case "press":
    guard let e = find(app, win: arg(3, "-"), role: arg(4, "-"), label: arg(5)).first else { print("no match"); exit(1) }
    if AXUIElementPerformAction(e, kAXPressAction as CFString) == .success { print("pressed") } else { print("press failed"); exit(1) }
case "pressenabled":
    let all = find(app, win: arg(3, "-"), role: arg(4, "-"), label: arg(5))
    guard let e = all.first(where: { (attr($0, kAXEnabledAttribute) as? Bool) != false }) else { print("no enabled match"); exit(1) }
    if AXUIElementPerformAction(e, kAXPressAction as CFString) == .success { print("pressed") } else { print("press failed"); exit(1) }
case "set":
    guard let e = find(app, win: arg(3, "-"), role: arg(4, "-"), label: arg(5)).first else { print("no match"); exit(1) }
    if AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, arg(6) as CFString) == .success { print("set") } else { print("set failed"); exit(1) }
case "shot":
    // The window's CGWindowID is found by owner pid and the bounds the accessibility API reports; `screencapture -l` then
    // writes only that window (with its shadow off), so the owner's desktop and other windows are never in the picture.
    guard let w = windows(app, arg(3, "-")).first else { print("no window"); exit(1) }
    var p = CGPoint.zero, s = CGSize.zero
    if let pv = attr(w, kAXPositionAttribute), CFGetTypeID(pv as CFTypeRef) == AXValueGetTypeID() { AXValueGetValue(pv as! AXValue, .cgPoint, &p) }
    if let sv = attr(w, kAXSizeAttribute), CFGetTypeID(sv as CFTypeRef) == AXValueGetTypeID() { AXValueGetValue(sv as! AXValue, .cgSize, &s) }
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    var wid: Int? = nil
    for info in list where (info[kCGWindowOwnerPID as String] as? Int32) == pid {
        guard let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
        if abs((b["X"] ?? 0) - p.x) < 2, abs((b["Y"] ?? 0) - p.y) < 2, abs((b["Width"] ?? 0) - s.width) < 2, abs((b["Height"] ?? 0) - s.height) < 2 {
            wid = info[kCGWindowNumber as String] as? Int; break
        }
    }
    guard let id = wid else { print("no window"); exit(1) }
    let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    t.arguments = ["-x", "-o", "-l", String(id), arg(4)]
    try? t.run(); t.waitUntilExit()
    print(t.terminationStatus == 0 ? "shot \(Int(s.width))x\(Int(s.height))" : "capture failed"); exit(t.terminationStatus == 0 ? 0 : 1)
case "value":
    guard let e = find(app, win: arg(3, "-"), role: arg(4, "-"), label: arg(5)).first else { print("no match"); exit(1) }
    print(str(e, kAXValueAttribute))
case "texts":
    for w in windows(app, arg(3, "-")) {
        walk(w) { e, _ in
            let role = str(e, kAXRoleAttribute)
            if role == kAXStaticTextRole as String || role == kAXTextAreaRole as String || role == kAXTextFieldRole as String {
                let v = str(e, kAXValueAttribute)
                print(v.isEmpty ? str(e, kAXTitleAttribute) : v)
            }
            return true
        }
    }
case "menu", "context":
    guard let e = find(app, win: arg(3, "-"), role: arg(4, "-"), label: arg(5)).first else { print("no match"); exit(1) }
    let showResult = AXUIElementPerformAction(e, (cmd == "menu" ? kAXPressAction : "AXShowMenu") as CFString)
    if showResult != .success { print("show failed \(showResult.rawValue)"); exit(1) }
    Thread.sleep(forTimeInterval: 0.6)
    // The open menu hangs off the element (a SwiftUI Menu) or off the application (a context menu).
    var titles: [String] = []
    for root in [e, app] {
        let found = menuItems(root)
        if !found.isEmpty { titles = found.map { clean(str($0, kAXTitleAttribute)) }; break }
    }
    for t in titles { print("ITEM\t\(t)") }
    if args.count > 6 {
        for root in [e, app] {
            if let item = menuItems(root).first(where: { str($0, kAXTitleAttribute) == arg(6) }) {
                _ = AXUIElementPerformAction(item, kAXPressAction as CFString); print("item pressed"); break
            }
        }
    }
case "escape":
    var n = 0
    walk(app) { e, _ in
        if str(e, kAXRoleAttribute) == kAXMenuRole as String { _ = AXUIElementPerformAction(e, kAXCancelAction as CFString); n += 1 }
        return true
    }
    print("cancelled \(n)")
default:
    FileHandle.standardError.write(Data("unknown command \(cmd)\n".utf8)); exit(2)
}
