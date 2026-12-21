import AppKit
import ApplicationServices
import Security

// Independent read-only Glide entry point. Do not link the action engine or model clients.
private enum Interruption: Error { case alert }

private struct Stop: Error { let line: Int }

private func check(_ condition: Bool, line: Int = #line) throws {
    if !condition { throw Stop(line: line) }
}

private func attribute(_ node: AXUIElement, _ key: String) throws -> CFTypeRef? {
    var value: CFTypeRef?
    switch AXUIElementCopyAttributeValue(node, key as CFString, &value) {
    case .success: return value
    case .noValue, .attributeUnsupported: return nil
    default: throw Stop(line: #line)
    }
}

private func location(_ node: AXUIElement, _ key: String) throws -> String {
    let value = try attribute(node, key)
    if let url = value as? URL { return url.absoluteString }
    if let text = value as? String { return text }
    throw Stop(line: #line)
}

private func children(_ node: AXUIElement, _ key: String = "AXChildren") throws -> [AXUIElement] {
    var count = 0
    let status = AXUIElementGetAttributeValueCount(node, key as CFString, &count)
    if status == .attributeUnsupported || status == .noValue { return [] }
    try check(status == .success && count >= 0 && count <= 5000)
    if count == 0 { return [] }
    var list: CFArray?
    try check(AXUIElementCopyAttributeValues(node, key as CFString, 0, count, &list) == .success)
    guard let elements = list as? [AXUIElement], elements.count == count else { throw Stop(line: #line) }
    return elements
}

private func safari() throws -> pid_t {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
    guard apps.count == 1, let app = apps.first, !app.isHidden, !app.isTerminated,
          app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier,
          let path = app.bundleURL?.resolvingSymlinksInPath().path,
          isSafariPath(path) else { throw Stop(line: #line) }
    try verifyApple(app.processIdentifier, "com.apple.Safari")
    return app.processIdentifier
}

private func verifyApple(_ pid: pid_t, _ identifier: String) throws {
    var code: SecCode?
    var requirement: SecRequirement?
    let flags = SecCSFlags()
    try check(SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary,
                                              flags, &code) == errSecSuccess)
    try check(SecRequirementCreateWithString("anchor apple and identifier \"\(identifier)\"" as CFString,
                                              flags, &requirement) == errSecSuccess)
    guard let code, let requirement else { throw Stop(line: #line) }
    try check(SecCodeCheckValidity(code, flags, requirement) == errSecSuccess)
}

private func emptyAttributes(_ node: AXUIElement) throws {
    for key in ["AXTitle", "AXDescription", "AXValue"] {
        if let value = try attribute(node, key) { try check(value as? String == "") }
    }
}

private func checkSystemPlane(_ service: AXUIElement, _ identifier: String, _ background: [CGRect]) throws {
    try check(AXUIElementSetMessagingTimeout(service, 1) == .success)
    let windows = try children(service, "AXWindows")
    if identifier == "com.apple.dock" {
        try check(windows.isEmpty)
        return
    }
    // Notification Center also owns desktop widgets. Inspect the system dialog
    // for alerts before inspecting container emptiness. Never dismiss an alert.
    try check(windows.count <= 16)
    var budget = 100
    for window in windows {
        let subrole = try attribute(window, "AXSubrole") as? String
        if subrole == "AXNotificationCenterAlert" { throw Interruption.alert }
        if subrole == "AXUnknown" {
            try check(try isDesktopWidget(boundsOf(window), background))
            continue
        }
        try check(subrole == "AXSystemDialog")
        try emptyAttributes(window)
        var remaining = try children(window)
        while let item = remaining.popLast() {
            budget -= 1
            try check(budget >= 0)
            let role = try attribute(item, "AXRole") as? String
            let sub = try attribute(item, "AXSubrole") as? String
            if sub == "AXNotificationCenterAlert" { throw Interruption.alert }
            try check(isEmptyContainer(role, sub))
            try emptyAttributes(item)
            remaining += try children(item)
        }
    }
}

private func boundsOf(_ window: AXUIElement) throws -> CGRect {
    var point = CGPoint.zero
    var size = CGSize.zero
    guard let position = try attribute(window, "AXPosition"),
          let dimensions = try attribute(window, "AXSize"),
          CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID(),
          AXValueGetValue(position as! AXValue, .cgPoint, &point),
          AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { throw Stop(line: #line) }
    return CGRect(origin: point, size: size)
}

private func checkCover(_ pid: pid_t, _ window: AXUIElement) throws {
    let frame = try boundsOf(window)
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly],
                                                  kCGNullWindowID) as? [[String: Any]] else { throw Stop(line: #line) }
    var above = [CGRect]()
    for row in windows {
        guard let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds),
              let layer = row[kCGWindowLayer as String] as? Int,
              let owner = row[kCGWindowOwnerPID as String] as? pid_t else { throw Stop(line: #line) }
        if layer == 0 && owner == pid {
            try check(unobstructed(frame, candidate: rect, above: above))
            return
        }
        if let system = NSRunningApplication(processIdentifier: owner),
           let identifier = system.bundleIdentifier, !system.isTerminated,
           let path = system.bundleURL?.resolvingSymlinksInPath().path,
           isSystemPlane(identifier, layer, rect, CGDisplayBounds(CGMainDisplayID())) {
            let app = identifier == "com.apple.dock" ? "Dock" : "NotificationCenter"
            try check(path == "/System/Library/CoreServices/\(app).app")
            try verifyApple(owner, identifier)
            let background = windows.compactMap { info -> CGRect? in
                guard info[kCGWindowOwnerPID as String] as? pid_t == owner,
                      let level = info[kCGWindowLayer as String] as? Int, level < 0,
                      let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
                return CGRect(dictionaryRepresentation: bounds)
            }
            try checkSystemPlane(AXUIElementCreateApplication(owner), identifier, background)
            continue
        }
        if layer >= 0 && rect.width > 1 && rect.height > 1 { above.append(rect) }
    }
    throw Stop(line: #line)
}

private struct Snapshot {
    let window: AXUIElement
    let page: AXUIElement
    let evidence: Evidence
}

private func snapshot(_ pid: pid_t) throws -> Snapshot {
    try check(try safari() == pid)
    let app = AXUIElementCreateApplication(pid)
    try check(AXUIElementSetMessagingTimeout(app, 1) == .success)
    let windows = try children(app, "AXWindows")
    try check(windows.count == 1)
    let window = windows[0]
    try checkCover(pid, window)
    try check(try attribute(window, "AXMinimized") as? Bool == false)
    try check(try attribute(window, "AXModal") as? Bool == false)
    try check(try attribute(window, "AXMain") as? Bool == true)
    var result = Evidence()
    result.documents.append(try location(window, "AXDocument"))
    var page: AXUIElement?
    var stack = [(window, 0, false)]
    var seen = Set<AXUIElement>()
    while let (node, depth, insidePage) = stack.popLast() {
        try check(depth <= 80 && seen.count < 5000 && seen.insert(node).inserted)
        guard let role = try attribute(node, "AXRole") as? String else { throw Stop(line: #line) }
        let subrole = try attribute(node, "AXSubrole") as? String
        guard result.inspect(role, subrole, insidePage: insidePage) else {
            try check(!result.blocked)
            continue
        }
        let items = try children(node)
        if role == "AXWebArea" {
            try check(page == nil)
            page = node
            result.pages.append(try location(node, "AXURL"))
        } else if role == "AXHeading", insidePage {
            var labels = Set<String>()
            for key in ["AXTitle", "AXDescription"] {
                if let label = try attribute(node, key) as? String, !label.isEmpty { labels.insert(label) }
            }
            let child = items.first
            let childRole = try child.flatMap { try attribute($0, "AXRole") as? String }
            let text = childRole == "AXStaticText" ? try child.flatMap { try attribute($0, "AXValue") as? String } : nil
            try check(supportedHeadingChildren(count: items.count, role: childRole, text: text))
            if let text { labels.insert(text) }
            result.heading(Array(labels))
        }
        try check(seen.count + stack.count + items.count <= 5000)
        stack.append(contentsOf: items.map { ($0, depth + 1, insidePage || role == "AXWebArea") })
    }
    guard let page else { throw Stop(line: #line) }
    try check(try safari() == pid)
    try checkCover(pid, window)
    return Snapshot(window: window, page: page, evidence: result)
}

@main
enum Observe {
    static func main() {
        signal(SIGALRM) { _ in _exit(2) }
        alarm(30)
        var hardware = [CChar](repeating: 0, count: 256)
        var size = hardware.count - 1
        guard sysctlbyname("hw.model", &hardware, &size, nil, 0) == 0,
              String(cString: hardware).hasPrefix("VirtualMac"), AXIsProcessTrusted(),
              CommandLine.arguments.count == 3,
              let target = Target(CommandLine.arguments[1], CommandLine.arguments[2]) else {
            print("BLOCKED PREFLIGHT"); exit(2)
        }
        do {
            let pid = try safari()
            let first = try snapshot(pid)
            let second = try snapshot(pid)
            try check(CFEqual(first.window, second.window) && CFEqual(first.page, second.page))
            guard first.evidence.matches(target), second.evidence.matches(target) else {
                print("MISMATCH"); exit(1)
            }
            print("VIEWED")
        } catch Interruption.alert {
            print("BLOCKED ALERT"); exit(2)
        } catch let failure as Stop {
            print("BLOCKED L\(failure.line)"); exit(2)
        } catch {
            print("BLOCKED"); exit(2)
        }
    }
}
