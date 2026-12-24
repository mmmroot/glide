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

    static func running(accessibility: Bool = true) throws -> Chrome {
        guard !accessibility || AXIsProcessTrusted() else { throw Outcome.permission }
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
        guard candidates.count == 1, let app = candidates.first else { throw Outcome.identity }
        return try genuine(app)
    }

    // The session's re-check: the instance validated at the start must still be running, at the same path and with
    // the same signature. Other processes with Chrome's bundle id are not looked at.
    func stillRunning() throws { _ = try Chrome.genuine(instance()) }

    // The same instance among the running applications. Its signature is still to be checked (`genuine`).
    func instance() throws -> NSRunningApplication {
        try validatedInstance(among: NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome"), matches)
    }

    static func genuine(_ app: NSRunningApplication) throws -> Chrome {
        guard !app.isTerminated, let launch = app.launchDate, let bundle = app.bundleURL?.resolvingSymlinksInPath(),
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

    // The tabs route's identity stamp: the validated instance, plus consent that is checked and never requested.
    static func scriptable() throws -> ProcessIdentity {
        let chrome = try running(accessibility: false)
        let target = NSAppleEventDescriptor(processIdentifier: chrome.pid)
        try requireAutomation(withExtendedLifetime(target) {
            guard let address = target.aeDesc else { return OSStatus(errAEEventNotPermitted) }
            return AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, false)
        })
        return ProcessIdentity(pid: chrome.pid, launch: chrome.launch, bundle: chrome.bundle)
    }

    static func get(_ object: NSAppleEventDescriptor, from identity: ProcessIdentity,
                    until deadline: TimeInterval) throws -> NSAppleEventDescriptor {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw Outcome.incomplete }
        do {
            return try ChromeEvent.get(object, pid: identity.pid)
                .sendEvent(options: ChromeEvent.options, timeout: min(2, remaining))
        } catch { throw sendFailure((error as NSError).code) }
    }

    static func tabs(at url: URL, until deadline: TimeInterval) throws -> (ProcessIdentity, [TabState]) {
        try stableTabs(
            stamp: scriptable,
            windows: { try ChromeEvent.ids(get(ChromeEvent.windows(), from: $0, until: deadline)) },
            matches: { chrome, window in
                let found = try ChromeEvent.ids(get(ChromeEvent.candidates(window: window, url: url),
                                                    from: chrome, until: deadline))
                return try exactMatches(found, url: url) {
                    try ChromeEvent.text(get(ChromeEvent.address(tab: $0, window: window), from: chrome, until: deadline))
                }
            },
            selected: { try ChromeEvent.id(get(ChromeEvent.selected(window: $1), from: $0, until: deadline)) },
            pause: {
                guard ProcessInfo.processInfo.systemUptime + 0.35 < deadline else { throw Outcome.incomplete }
                Thread.sleep(forTimeInterval: 0.35)
            })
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

    func snapshot(_ request: Request) throws -> (Node, Node) {
        try validate()
        let app = AXUIElementCreateApplication(pid)
        let window = try element(app, "AXFocusedWindow")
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
        guard try CFEqual(element(app, "AXFocusedWindow"), window) else { throw Outcome.focus }
        return (window, area)
    }
}

// The session route's connection: loopback only, no proxy, replies queued by one reader.
private final class Socket: Wire {
    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private let arrived = DispatchSemaphore(value: 0)
    private var inbox = [String?]()
    private let onClose: (() -> Void)?

    init(port: Int, path: String, onClose: (() -> Void)? = nil) throws {
        self.onClose = onClose
        guard let url = URL(string: "ws://127.0.0.1:\(port)\(path)") else { throw Outcome.debugging }
        let settings = URLSessionConfiguration.ephemeral
        settings.connectionProxyDictionary = [:]
        settings.timeoutIntervalForRequest = 900
        task = URLSession(configuration: settings).webSocketTask(with: url)
        // A picture may be 16 MiB, 22 MB as text; a longer answer is refused whole, and only one past this limit
        // costs the connection.
        task.maximumMessageSize = 64 << 20
        task.resume()
        listen()
    }

    private func listen() {
        task.receive { [weak self] result in
            guard let self else { return }
            var text: String?
            if case let .success(.string(value)) = result { text = value }
            self.lock.lock()
            self.inbox.append(text)
            self.lock.unlock()
            self.arrived.signal()
            if text != nil { self.listen() } else { self.onClose?() }
        }
    }

    // The first send completes only when Chrome accepts the connection, which waits for the owner's Allow.
    func send(_ text: String, until deadline: TimeInterval) throws {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw Outcome.incomplete }
        let sent = DispatchSemaphore(value: 0), result = Asked<Bool>()
        task.send(.string(text)) { error in
            result.lock.lock()
            result.value = error != nil
            result.lock.unlock()
            sent.signal()
        }
        let completed = sent.wait(timeout: .now() + remaining) == .success
        result.lock.lock()
        let failed = result.value ?? false
        result.lock.unlock()
        if let outcome = sendOutcome(completed: completed, failed: failed) { throw outcome }
    }

    func receive(until deadline: TimeInterval) throws -> String {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0, arrived.wait(timeout: .now() + remaining) == .success else { throw Outcome.incomplete }
        lock.lock()
        defer { lock.unlock() }
        guard let text = inbox.removeFirst() else {
            inbox.append(nil)
            arrived.signal()
            throw Outcome.identity
        }
        return text
    }

    // A WebSocket ping, no protocol method: it shows the connection alive and keeps it from idling out.
    func ping(within limit: TimeInterval) -> Bool {
        let done = DispatchSemaphore(value: 0), result = Asked<Bool>()
        task.sendPing { error in
            result.lock.lock()
            result.value = error == nil
            result.lock.unlock()
            done.signal()
        }
        _ = done.wait(timeout: .now() + limit)
        result.lock.lock()
        defer { result.lock.unlock() }
        return result.value == true
    }

    func stop() { task.cancel(with: .goingAway, reason: nil) }
}

private func say(_ lines: [String]) -> Bool {
    (try? FileHandle.standardOutput.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))) != nil
}

// A lookup of a running application, tried again for a quarter of a second when macOS answers that there is none.
private func briefly<T>(_ check: () throws -> T) throws -> T {
    try retrying(until: ProcessInfo.processInfo.systemUptime + 0.25, now: { ProcessInfo.processInfo.systemUptime },
                 turn: { Thread.sleep(forTimeInterval: 0.002) }, check)
}

// AppKit's answers about other applications are current only on the main thread while its run loop runs. Measured:
// read from the session's thread, the frontmost application never changed for the life of the process. So every
// such question is put on the main run loop, which runs for the whole session (see `sessionBesideRunLoop`).
private func onMainLoop<T>(_ ask: @escaping () -> T) -> T? {
    asked(on: CFRunLoopGetMain(), within: 1, ask)
}

// `kept` is nil for `session`, which reads its commands from standard input and ends after ten idle minutes. With
// it this is `serve`: commands come from the socket, there is no idle limit, and `stop` carries SIGTERM and SIGINT.
private func runSession(kept: Kept?, inbox: Inbox, stop: Stop) throws {
    guard let found = onMainLoop({ Result { try Chrome.running(accessibility: false) } }) else { throw Outcome.identity }
    let chrome = try found.get()
    let identity = ProcessIdentity(pid: chrome.pid, launch: chrome.launch, bundle: chrome.bundle)
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let endpoint = try debugEndpoint(ownedSmallFile(home + "/Library/Application Support/Google/Chrome/DevToolsActivePort"))
    guard listens(chrome.pid, on: endpoint.port) else { throw Outcome.debugging }
    let socket = try Socket(port: endpoint.port, path: endpoint.path, onClose: kept == nil ? nil : { inbox.put(.lost) })
    defer { socket.stop() }
    // A stop that comes while Chrome still waits for the owner's Allow ends that wait.
    stop.cancels { socket.stop() }
    let pictures = Pictures(parent: home + "/Library/Application Support")
    // The lookup is the main loop's. The signature, which takes longer, is checked on the thread that asks, so that other
    // questions to the main loop need not wait for it.
    let check: () throws -> ProcessIdentity = {
        try briefly {
            guard let still = onMainLoop({ Result { try chrome.instance() } }) else { throw Outcome.identity }
            _ = try Chrome.genuine(still.get())
        }
        return identity
    }
    let desk = Desk(
        identity: check,
        start: {
            let done = DispatchSemaphore(value: 0), found = Asked<ProcessIdentity>()
            DispatchQueue.global(qos: .userInitiated).async {
                let same = try? check()
                found.lock.lock()
                found.value = same
                found.lock.unlock()
                done.signal()
            }
            return {
                done.wait()
                found.lock.lock()
                defer { found.lock.unlock() }
                guard let same = found.value else { throw Outcome.identity }
                return same
            }
        },
        front: {
            onMainLoop { () -> pid_t? in
                guard let app = NSWorkspace.shared.frontmostApplication, handsBackTo(bundle: app.bundleIdentifier)
                else { return nil }
                return app.processIdentifier
            } ?? nil
        },
        activate: { pid in
            (try? briefly { () throws -> Bool in
                // Every try, also a repeated one: the validated Chrome is still running, then it is still the one
                // in front, and only then is the application looked up and activated.
                guard let tried = onMainLoop({ Result { () throws -> Bool in
                    try chrome.stillRunning()
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == chrome.pid else { return false }
                    guard let app = NSRunningApplication(processIdentifier: pid) else { throw Outcome.identity }
                    guard handsBackTo(bundle: app.bundleIdentifier) else { return false }
                    return app.activate()
                } }) else { throw Outcome.identity }
                return try tried.get()
            }) ?? false
        },
        now: { ProcessInfo.processInfo.systemUptime },
        pause: { Thread.sleep(forTimeInterval: $0) },
        keep: { try pictures.save($0) },
        drop: { pictures.remove($0) })
    let session = Session(link: Link(socket), desk: desk, chrome: identity, debugPort: endpoint.port)
    do { try session.ready(within: 120) } catch {
        if stop.isRequested { return }
        throw error
    }
    // From here a stop is an ordinary end: the tabs are released over the connection, which therefore stays.
    stop.cancels(nil)
    guard !stop.isRequested else { return }
    if let kept {
        try kept.listen()
        guard !stop.isRequested, say(["READY"]) else { return }
        Thread.detachNewThread { kept.accept { relay($0, to: inbox) } }
    } else {
        guard say(["READY"]) else { return }
        Thread.detachNewThread {
            while let line = readLine(strippingNewline: true) { inbox.put(.line(line, answer: say)) }
            inbox.put(.end)
        }
    }
    let well = pump(session, idleLimit: kept == nil ? 600 : nil, now: { ProcessInfo.processInfo.systemUptime },
                    alive: { kept == nil || ((try? desk.identity()) == identity && socket.ping(within: 5)) },
                    next: inbox.next(within:))
    if kept != nil, !well { throw Outcome.identity }
}

private final class Finish: @unchecked Sendable { var result: Result<Void, Error> = .success(()) }

// AppKit keeps the frontmost app and the list of running apps current only while the main run loop runs. For a
// session it therefore runs on the main thread the whole time; the session works on a thread of its own and asks
// its questions about applications through `onMainLoop`.
private func sessionBesideRunLoop(kept: Kept?) throws {
    alarm(0)
    let finish = Finish(), inbox = Inbox(), stop = Stop()
    // Before any other thread exists. Only a kept session takes SIGTERM and SIGINT as "quit".
    let signals = kept == nil ? [] : terminations {
        stop.request()
        inbox.put(.end)
    }
    defer { signals.forEach { $0.cancel() } }
    Thread.detachNewThread {
        finish.result = Result { try runSession(kept: kept, inbox: inbox, stop: stop) }
        // Queued on the loop, so finishing before the loop has started is not lost.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(CFRunLoopGetMain()) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    // Without a source of its own the loop would return at once.
    RunLoop.main.add(Timer(timeInterval: 86_400, repeats: true) { _ in }, forMode: .common)
    CFRunLoopRun()
    try finish.result.get()
}

@main
enum GlideChrome {
    @MainActor
    static func main() async {
        signal(SIGALRM) { _ in _exit(2) }
        signal(SIGPIPE, SIG_IGN)
        alarm(25)
        do {
            let command = try Command(Array(CommandLine.arguments.dropFirst()))
            let support = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support"
            if case .session = command { return try sessionBesideRunLoop(kept: nil) }
            if case .serve = command {
                // The lock comes first: a second `serve` ends here, before Chrome is asked anything.
                let kept = try Kept(parent: support)
                defer { kept.end() }
                return try sessionBesideRunLoop(kept: kept)
            }
            if case .send = command {
                alarm(45)
                let lines = send(from: STDIN_FILENO, parent: support)
                print(lines.joined(separator: "\n"))
                if !doneLine(lines.last).ok { exit(2) }
                return
            }
            guard case let .observe(request) = command else {
                guard let url = command.url else { throw Outcome.arguments }
                let (chrome, tabs) = try Chrome.tabs(at: url, until: ProcessInfo.processInfo.systemUptime + 18)
                if case let .tab(ref, _) = command { print(try heldReport(ref, chrome, tabs)) }
                else { print(try tabsReport(chrome, tabs).joined(separator: "\n")) }
                return
            }
            let chrome = try Chrome.running()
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
