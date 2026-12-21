import AppKit
import ApplicationServices
import Security

// Independent read-only Glide entry point. Do not link the action engine or model clients.
private enum Stop: Error { case unavailable }

private func check(_ condition: Bool) throws {
    if !condition { throw Stop.unavailable }
}

private func attribute(_ node: AXUIElement, _ key: String) throws -> CFTypeRef? {
    var value: CFTypeRef?
    switch AXUIElementCopyAttributeValue(node, key as CFString, &value) {
    case .success: return value
    case .noValue, .attributeUnsupported: return nil
    default: throw Stop.unavailable
    }
}

private func location(_ node: AXUIElement, _ key: String) throws -> String {
    let value = try attribute(node, key)
    if let url = value as? URL { return url.absoluteString }
    if let text = value as? String { return text }
    throw Stop.unavailable
}

private func children(_ node: AXUIElement, _ key: String = "AXChildren") throws -> [AXUIElement] {
    var count = 0
    let status = AXUIElementGetAttributeValueCount(node, key as CFString, &count)
    if status == .attributeUnsupported || status == .noValue { return [] }
    try check(status == .success && count >= 0 && count <= 5000)
    if count == 0 { return [] }
    var list: CFArray?
    try check(AXUIElementCopyAttributeValues(node, key as CFString, 0, count, &list) == .success)
    guard let elements = list as? [AXUIElement], elements.count == count else { throw Stop.unavailable }
    return elements
}

private func safari() throws -> pid_t {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
    guard apps.count == 1, let app = apps.first, !app.isHidden, !app.isTerminated,
          app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier,
          let path = app.bundleURL?.resolvingSymlinksInPath().path,
          ["/Applications/Safari.app", "/System/Cryptexes/App/System/Applications/Safari.app",
           "/System/Cryptexes/App/Applications/Safari.app"].contains(path) else { throw Stop.unavailable }
    var code: SecCode?
    var requirement: SecRequirement?
    let flags = SecCSFlags()
    try check(SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: app.processIdentifier] as CFDictionary,
                                              flags, &code) == errSecSuccess)
    try check(SecRequirementCreateWithString("anchor apple and identifier \"com.apple.Safari\"" as CFString,
                                              flags, &requirement) == errSecSuccess)
    guard let code, let requirement else { throw Stop.unavailable }
    try check(SecCodeCheckValidity(code, flags, requirement) == errSecSuccess)
    return app.processIdentifier
}

private func checkCover(_ pid: pid_t, _ window: AXUIElement) throws {
    var point = CGPoint.zero
    var size = CGSize.zero
    guard let position = try attribute(window, "AXPosition"),
          let dimensions = try attribute(window, "AXSize"),
          CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID(),
          AXValueGetValue(position as! AXValue, .cgPoint, &point),
          AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { throw Stop.unavailable }
    let frame = CGRect(origin: point, size: size)
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] else { throw Stop.unavailable }
    var above = [CGRect]()
    for row in windows {
        guard let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds),
              let layer = row[kCGWindowLayer as String] as? Int,
              let owner = row[kCGWindowOwnerPID as String] as? pid_t else { throw Stop.unavailable }
        if layer == 0 && owner == pid {
            try check(unobstructed(frame, candidate: rect, above: above))
            return
        }
        if layer >= 0 && rect.width > 1 && rect.height > 1 { above.append(rect) }
    }
    throw Stop.unavailable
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
        guard let role = try attribute(node, "AXRole") as? String else { throw Stop.unavailable }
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
            if !items.isEmpty {
                guard items.count == 1, try attribute(items[0], "AXRole") as? String == "AXStaticText",
                      let text = try attribute(items[0], "AXValue") as? String else { throw Stop.unavailable }
                labels.insert(text)
            }
            result.heading(Array(labels))
        }
        try check(seen.count + stack.count + items.count <= 5000)
        stack.append(contentsOf: items.map { ($0, depth + 1, insidePage || role == "AXWebArea") })
    }
    guard let page else { throw Stop.unavailable }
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
            print("BLOCKED"); exit(2)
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
        } catch {
            print("BLOCKED"); exit(2)
        }
    }
}
