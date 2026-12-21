import AppKit
import ApplicationServices
import Security

private typealias Node = AXUIElement

private func read(_ node: Node, _ key: String) throws -> CFTypeRef? {
    guard AXUIElementSetMessagingTimeout(node, 0.6) == .success else { throw Outcome.incomplete }
    var result: CFTypeRef?
    switch AXUIElementCopyAttributeValue(node, key as CFString, &result) {
    case .success: return result
    case .attributeUnsupported, .noValue: return nil
    default: throw Outcome.incomplete
    }
}

private func element(_ node: Node, _ key: String) throws -> Node {
    guard let value = try read(node, key), CFGetTypeID(value) == AXUIElementGetTypeID()
    else { throw Outcome.focus }
    return value as! Node
}

private func address(_ node: Node, _ key: String) throws -> String? {
    guard let value = try read(node, key) else { return nil }
    if let url = value as? URL { return url.absoluteString }
    if let string = value as? String { return string }
    throw Outcome.incomplete
}

private func children(_ node: Node) throws -> [Node] {
    var count = 0
    let key = kAXChildrenAttribute as CFString
    let status = AXUIElementGetAttributeValueCount(node, key, &count)
    if status == .attributeUnsupported || status == .noValue { return [] }
    guard status == .success, (0...1024).contains(count) else { throw Outcome.incomplete }
    if count == 0 {
        var confirmed = 0
        let confirmStatus = AXUIElementGetAttributeValueCount(node, key, &confirmed)
        try requireStillEmpty(confirmStatus, confirmed)
        return []
    }
    var list: CFArray?
    guard AXUIElementCopyAttributeValues(node, key, 0, count + 1, &list) == .success,
          let list else { throw Outcome.incomplete }
    return try checkedChildren(list, expected: count)
}

private struct Chrome {
    let application: NSRunningApplication
    let pid: pid_t
    let launch: Date
    let bundle: URL

    static func running() throws -> Chrome {
        guard AXIsProcessTrusted() else { throw Outcome.permission }
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
        guard candidates.count == 1, let app = candidates.first, !app.isTerminated,
              let launch = app.launchDate, let bundle = app.bundleURL?.resolvingSymlinksInPath(),
              bundle.path == "/Applications/Google Chrome.app" else { throw Outcome.identity }
        let flags = SecCSFlags()
        var code: SecCode?
        var rule: SecRequirement?
        let requirement = #"anchor apple generic and identifier "com.google.Chrome" and certificate leaf[subject.OU] = "EQHXZ8M8AV""#
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: app.processIdentifier] as CFDictionary,
                                              flags, &code) == errSecSuccess,
              SecRequirementCreateWithString(requirement as CFString, flags, &rule) == errSecSuccess,
              let code, let rule else { throw Outcome.identity }
        try requireSignature(SecCodeCheckValidity(code, flags, rule))
        return Chrome(application: app, pid: app.processIdentifier, launch: launch, bundle: bundle)
    }

    func matches(_ app: NSRunningApplication?) -> Bool {
        guard let app, let date = app.launchDate,
              let path = app.bundleURL?.resolvingSymlinksInPath() else { return false }
        let expected = ProcessIdentity(pid: pid, launch: launch, bundle: bundle)
        let candidate = ProcessIdentity(pid: app.processIdentifier, launch: date, bundle: path)
        return expected.accepts(candidate, sameInstance: app == application, terminated: app.isTerminated)
    }

    func validate(front: Bool = true) throws {
        let now = try Chrome.running()
        guard matches(now.application) else { throw Outcome.identity }
        if front {
            guard matches(NSWorkspace.shared.frontmostApplication) else { throw Outcome.focus }
        }
    }

    @MainActor
    func open(_ url: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = false
        config.promptsUserIfNeeded = false
        try validate(front: false)
        let app = try await NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: config)
        guard matches(app) else { throw Outcome.opened }
        try validate(front: false)
    }

    func verifyOwner(_ node: Node) throws {
        var owner: pid_t = 0
        let status = AXUIElementGetPid(node, &owner)
        try requireOwner(status, owner: owner, expected: pid)
    }

    func ownedFocus(_ app: Node) throws -> Node {
        let focused = try element(app, "AXFocusedWindow")
        try verifyOwner(focused)
        return focused
    }

    // Top-level window metadata only. No activation or descendant traversal.
    func locate(front: NSRunningApplication, until deadline: TimeInterval) throws -> WindowMatch<Node> {
        try validate(front: false)
        guard NSWorkspace.shared.frontmostApplication == front, !front.isTerminated,
              front.processIdentifier != pid || matches(front) else { throw Outcome.focus }
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, 0.6) == .success else { throw Outcome.incomplete }
        var result = WindowMatch<Node>(front: front.processIdentifier, chrome: pid)
        if result.front == pid { result.focused = try ownedFocus(app) }
        let key = kAXWindowsAttribute as CFString
        var count = 0
        guard AXUIElementGetAttributeValueCount(app, key, &count) == .success, (0...32).contains(count)
        else { throw Outcome.incomplete }
        if count > 0 {
            var list: CFArray?
            guard AXUIElementCopyAttributeValues(app, key, 0, count + 1, &list) == .success,
                  let list else { throw Outcome.incomplete }
            for window in try checkedChildren(list, expected: count) {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Outcome.incomplete }
                try verifyOwner(window)
                guard try read(window, "AXRole") as? String == "AXWindow",
                      try read(window, "AXSubrole") as? String == "AXStandardWindow" else {
                    try result.record(window, matches: nil)
                    continue
                }
                try result.record(window, matches: WindowURL.matches(read(window, "AXDocument")))
            }
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw Outcome.incomplete }
        var after = 0
        guard AXUIElementGetAttributeValueCount(app, key, &after) == .success, count == after,
              NSWorkspace.shared.frontmostApplication == front, !front.isTerminated else { throw Outcome.focus }
        if let focused = result.focused {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Outcome.incomplete }
            guard try CFEqual(ownedFocus(app), focused) else { throw Outcome.focus }
        }
        try validate(front: false)
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw Outcome.incomplete }
        return result
    }

    func snapshot(_ request: Request) throws -> (Node, Node) {
        try validate()
        let app = AXUIElementCreateApplication(pid)
        let window = try ownedFocus(app)
        guard try read(window, "AXRole") as? String == "AXWindow",
              try read(window, "AXSubrole") as? String == "AXStandardWindow",
              try read(window, "AXMinimized") as? Bool == false,
              try read(window, "AXModal") as? Bool != true else { throw Outcome.interrupted }
        let document = try address(window, "AXDocument")
        if let document, !request.accepts(document) { throw Outcome.url }
        var stack = [(window, 0)]
        var seen = Set<Node>()
        var area: Node?
        while let (node, depth) = stack.popLast() {
            guard depth <= 64, seen.count < 2048, seen.insert(node).inserted,
                  let role = try read(node, "AXRole") as? String else { throw Outcome.incomplete }
            if try !inspectChildren(role: role, subrole: read(node, "AXSubrole") as? String) {
                guard area == nil else { throw Outcome.ambiguous }
                area = node
                continue
            }
            let items = try children(node)
            guard stack.count + seen.count + items.count <= 2048 else { throw Outcome.incomplete }
            stack += items.map { ($0, depth + 1) }
        }
        guard let area else { throw Outcome.web }
        let page = try address(area, "AXURL")
        guard request.accepts(page) else { throw Outcome.url }
        let current = try address(window, "AXDocument")
        try request.checkDocument(document, current)
        try request.verify(areas: 1, page: page, document: current,
                           landmark: read(area, "AXTitle") as? String, window: read(window, "AXTitle") as? String)
        try validate()
        guard try CFEqual(ownedFocus(app), window) else { throw Outcome.focus }
        return (window, area)
    }
}

@main
enum GlideChrome {
    @MainActor
    static func main() async {
        signal(SIGALRM) { _ in _exit(2) }
        alarm(25)
        do {
            let command = try Command(Array(CommandLine.arguments.dropFirst()))
            let deadline = ProcessInfo.processInfo.systemUptime + 18
            let chrome = try Chrome.running()
            guard case let .observe(request) = command else {
                guard let front = NSWorkspace.shared.frontmostApplication else { throw Outcome.focus }
                let first = try chrome.locate(front: front, until: deadline)
                try await Task.sleep(nanoseconds: 350_000_000)
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Outcome.incomplete }
                let second = try chrome.locate(front: front, until: deadline)
                if case .pickTwetris = command {
                    let target = try second.pick(after: first)
                    try chrome.verifyOwner(target)
                    guard try read(target, "AXRole") as? String == "AXWindow",
                          try read(target, "AXSubrole") as? String == "AXStandardWindow" else { throw Outcome.incomplete }
                    guard try WindowURL.matches(read(target, "AXDocument")) == true else { throw Outcome.url }
                    try chrome.validate(front: second.front == chrome.pid)
                    if second.front == chrome.pid {
                        let focus = try chrome.ownedFocus(AXUIElementCreateApplication(chrome.pid))
                        guard let expected = second.focused, CFEqual(focus, expected),
                              !CFEqual(focus, target) else { throw Outcome.focus }
                    }
                    guard NSWorkspace.shared.frontmostApplication == front, !front.isTerminated,
                          !chrome.application.isTerminated else { throw Outcome.focus }
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw Outcome.incomplete }
                    print(second.partial ? "PICKED_BACKGROUND PARTIAL" : "PICKED_BACKGROUND")
                    return
                }
                if let counts = second.multipleSummary(after: first) { print(counts) }
                print(try second.result(after: first))
                return
            }
            if request.activate {
                try chrome.validate(front: false)
                try activateOnce(terminated: chrome.application.isTerminated) {
                    chrome.application.activate(options: [])
                }
                try await Task.sleep(nanoseconds: 700_000_000)
            }
            if request.open {
                try await chrome.open(request.url)
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
            let first = try chrome.snapshot(request)
            try await Task.sleep(nanoseconds: 350_000_000)
            let second = try chrome.snapshot(request)
            guard CFEqual(first.0, second.0), CFEqual(first.1, second.1) else { throw Outcome.focus }
            print("VIEWED")
        } catch let reason as Outcome {
            print(reason.rawValue)
            exit(2)
        } catch {
            print("BLOCKED")
            exit(2)
        }
    }
}
