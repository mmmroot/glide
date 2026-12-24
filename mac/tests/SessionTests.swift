import Foundation

// A scripted Chrome: it records every frame the session sends and answers from this state.
final class Browser: Wire {
    var order = ["T1"]
    var pages: [String: (url: String, opener: String?)] = ["T1": ("https://example.com/app", nil)]
    var nodes = [Fields]()
    var dom = [Int: Fields]()
    var quads: [[Double]] = [[10, 10, 50, 10, 50, 30, 10, 30]]
    var hit: Int? = 70
    // The document that is hit: the one the channel belongs to, unless a test names another.
    var frameID: Any? = "own"
    var size = (width: 800.0, height: 600.0)
    var focusLands = true
    var fail = Set<String>()
    var silent = Set<String>()
    var garbage = Set<String>()
    var events = [String: [Fields]]()
    var hooks = [String: (Browser, Fields) -> Void]()
    var sent = [(method: String, params: Fields, session: String?, id: Int)]()
    var queue = [String]()
    var created = 0
    var closed = false
    var down = false
    var refused = 0
    var success: Any? = true
    var scroll = 0.0
    var across = 0.0
    var view: Fields = ["scale": 1, "offsetX": 0, "offsetY": 0, "zoom": 1]
    var deadlines = [TimeInterval]()
    var shot: Any? = png().base64EncodedString()
    // Frames Chrome runs apart from the page, as it lists them; the document of the one named F1, on its own channel;
    // and what the page knows of it: the element that holds it and its content box.
    var frames = [Fields]()
    var inner: Browser?
    var owner: Any? = 40
    var box: Any? = [100, 50, 400, 50, 400, 250, 100, 250]
    var hitAt: ((Int, Int) -> Int?)?
    // What an expression evaluates to.
    var answer: Fields = ["result": ["type": "string", "value": "hi"]]
    // What the function called on an option answers, and boxes of single nodes where they differ from `quads`.
    var called: Fields = ["result": ["type": "string", "value": "chosen"]]
    var boxes = [Int: [[Double]]]()
    // Below the window until something scrolls it in.
    var away = false
    var oddBranch = false

    private func push(_ object: Fields) {
        queue.append(String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!)
    }

    func send(_ text: String, until deadline: TimeInterval) throws {
        if down {
            refused += 1
            throw Outcome.identity
        }
        deadlines.append(deadline)
        let frame = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! Fields
        let method = frame["method"] as! String, params = frame["params"] as! Fields, id = frame["id"] as! Int
        sent.append((method, params, frame["sessionId"] as? String, id))
        hooks[method]?(self, params)
        let page = frame["sessionId"] as? String == "s-F1" ? inner! : self
        if page !== self { page.hooks[method]?(self, params) }
        for event in events[method] ?? [] { push(event) }
        events[method] = nil
        if silent.contains(method) { return }
        if garbage.contains(method) { queue.append("not json"); return }
        if fail.contains(method) || page.fail.contains(method) { push(["id": id, "error": ["message": "secret https://private.example/token"]]); return }
        var result: Fields = [:]
        switch method {
        case "Target.getTargets":
            result["targetInfos"] = order.compactMap { id -> Fields? in
                guard let page = pages[id] else { return nil }
                var info: Fields = ["targetId": id, "type": "page", "url": page.url, "title": "private title"]
                if let opener = page.opener { info["openerId"] = opener }
                return info
            } + frames + [["targetId": "W1", "type": "service_worker", "url": "https://example.com/app"]]
        case "Target.attachToTarget": result["sessionId"] = "s-" + (params["targetId"] as! String)
        case "Target.createTarget":
            created += 1
            order.append("N\(created)")
            pages["N\(created)"] = (params["url"] as! String, nil)
            result["targetId"] = "N\(created)"
        case "Target.closeTarget":
            if let success { result["success"] = success }
            if success as? Bool == true { pages[params["targetId"] as! String] = nil }
        case "Page.getLayoutMetrics":
            result["cssLayoutViewport"] = ["pageX": page.across, "pageY": page.scroll, "clientWidth": page.size.width,
                                           "clientHeight": page.size.height]
            result["cssVisualViewport"] = page.view
        case "DOM.getFrameOwner": if let owner { result["backendNodeId"] = owner }
        case "DOM.getBoxModel": if let box { result["model"] = ["content": box] }
        case "Accessibility.getFullAXTree": result["nodes"] = page.nodes
        case "Accessibility.getPartialAXTree":
            // The node itself and everything above it, whatever the order.
            var next = page.nodes.first { $0["backendDOMNodeId"] as? Int == params["backendNodeId"] as? Int && $0["ignored"] as? Bool != true }
                ?? page.nodes.first { $0["backendDOMNodeId"] as? Int == params["backendNodeId"] as? Int }, found = [Fields]()
            guard next != nil else { push(["id": id, "error": ["message": "x"]]); return }
            while let node = next, found.count < 400 {
                found.append(node)
                next = (node["parentId"] as? String).flatMap { parent in page.nodes.first { $0["nodeId"] as? String == parent } }
            }
            result["nodes"] = oddBranch ? "none" : found
        case "Page.captureScreenshot": if let shot { result["data"] = shot }
        case "Runtime.evaluate": result = page.answer
        case "DOM.describeNode":
            guard var node = page.dom[params["backendNodeId"] as! Int] else { push(["id": id, "error": ["message": "x"]]); return }
            // Without a depth Chrome tells the node and its children, and not what is in those.
            if params["depth"] == nil { node["children"] = (node["children"] as? [Fields])?.map { $0.filter { $0.key != "children" } } }
            result["node"] = node
        case "DOM.getContentQuads":
            result["quads"] = page.away ? [[10, 5010, 50, 5010, 50, 5030, 10, 5030]] : page.boxes[params["backendNodeId"] as! Int] ?? page.quads
        case "DOM.scrollIntoViewIfNeeded": page.away = false
        case "DOM.resolveNode": result["object"] = ["type": "object", "objectId": "o\(params["backendNodeId"] as! Int)"]
        case "Runtime.callFunctionOn": result = page.called
        case "DOM.getNodeForLocation":
            guard let hit = page.hitAt?(params["x"] as! Int, params["y"] as! Int) ?? page.hit else { push(["id": id, "error": ["message": "x"]]); return }
            result["backendNodeId"] = hit
            if let frameID = page.frameID { result["frameId"] = frameID as? String == "own" ? (frame["sessionId"] as? String ?? "").dropFirst(2).description : frameID }
        case "DOM.focus":
            if page.focusLands, let backend = params["backendNodeId"] as? Int,
               let index = page.nodes.firstIndex(where: { $0["backendDOMNodeId"] as? Int == backend }) {
                page.nodes[index]["properties"] = (page.nodes[index]["properties"] as? [Fields] ?? [])
                    + [["name": "focused", "value": ["type": "boolean", "value": true]]]
            }
        default: break
        }
        push(["id": id, "result": result])
    }

    func receive(until deadline: TimeInterval) throws -> String {
        guard !closed else { throw Outcome.identity }
        guard !queue.isEmpty else { throw Outcome.incomplete }
        return queue.removeFirst()
    }

    func names(from start: Int = 0) -> [String] { sent.dropFirst(start).map(\.method) }
    func count(_ prefix: String) -> Int { sent.filter { $0.method.hasPrefix(prefix) }.count }
    func last(_ method: String) -> Fields? { sent.last { $0.method == method }?.params }
}

final class Seat {
    var front: pid_t? = 900
    var activated = [pid_t]()
    var restores = true
    var running = true
    var clock: TimeInterval = 0
    var paused: (() -> Void)?
    // How often a check of Chrome was begun beside a command, and how much had been sent when its result was waited for.
    var begun = 0
    var waited = [Int]()
    var kept = [Data]()
    var dropped = [String]()
    var keeps = true
}

// The start of a PNG of this size, and `more` bytes after it.
func png(_ width: Int = 800, _ height: Int = 600, more: Int = 0) -> Data {
    func four(_ number: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(number >> $0 & 255) } }
    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52] + four(width) + four(height)
                + [8, 6, 0, 0, 0, 1, 2, 3, 4]) + Data(count: more)
}

func ax(_ id: String, _ role: String, _ name: String = "", backend: Int? = nil, parent: String? = "1",
        children: [String] = [], value: String? = nil, ignored: Bool = false, props: [String: Any] = [:]) -> Fields {
    var node: Fields = ["nodeId": id, "ignored": ignored, "role": ["type": "role", "value": role],
                        "name": ["type": "computedString", "value": name], "childIds": children]
    if let backend { node["backendDOMNodeId"] = backend }
    if let parent { node["parentId"] = parent }
    if let value { node["value"] = ["type": "string", "value": value] }
    node["properties"] = props.map { ["name": $0.key, "value": ["value": $0.value]] as Fields }
    return node
}

func element(_ name: String, _ backend: Int, _ attributes: [String] = [], children: [Fields] = []) -> Fields {
    ["nodeName": name, "backendNodeId": backend, "attributes": attributes, "children": children]
}

let chromeID = ProcessIdentity(pid: 45, launch: Date(timeIntervalSinceReferenceDate: 788_000_000),
                               bundle: URL(fileURLWithPath: "/Applications/Google Chrome.app"))

func world() -> (Browser, Seat, Session) {
    let browser = Browser(), seat = Seat()
    browser.nodes = [
        ax("1", "RootWebArea", "Page", backend: 1, parent: nil, children: ["2", "3", "4", "5", "8", "10", "11", "13", "14"]),
        ax("2", "button", "Add one", backend: 7, children: ["20"]),
        ax("20", "StaticText", "Add one", backend: 70, parent: "2"),
        ax("3", "textbox", "Note", backend: 8, value: "old \"text\""),
        ax("4", "link", "More", backend: 9, props: ["url": "https://example.com/more?x=1"]),
        ax("5", "generic", "", backend: 5, children: ["6", "5"], ignored: true),
        ax("6", "button", "Inner", backend: 10, parent: "5", props: ["disabled": true]),
        ax("8", "heading", "Title", backend: 12, children: ["9"]),
        ax("9", "StaticText", "Title", backend: 120, parent: "8"),
        ax("10", "StaticText", "Loose\ntext \\ here", backend: 130),
        ax("11", "textbox", "Password", backend: 11, value: "hunter2"),
        ax("13", "button", "No backend"),
        ax("14", "button", "Not shown", backend: 14, ignored: true),
        // Something drawn, so that a picture may be taken. No other node leads to it, so no listing shows it.
        ax("90", "Canvas", "", backend: 90),
    ]
    browser.dom = [7: element("BUTTON", 7, [], children: [element("#text", 70)]), 8: element("INPUT", 8, ["type", "text"]),
                   9: element("A", 9, ["href", "/more?x=1"]), 10: element("BUTTON", 10), 11: element("INPUT", 11, ["TYPE", "Password"]),
                   1: element("#document", 1), 5: element("DIV", 5), 70: element("#text", 70)]
    let check: () throws -> ProcessIdentity = { guard seat.running else { throw Outcome.identity }; return chromeID }
    let desk = Desk(identity: check,
                    start: { seat.begun += 1; return { seat.waited.append(browser.sent.count); return try check() } },
                    front: { seat.front },
                    activate: { seat.activated.append($0); if seat.restores { seat.front = $0 }; return seat.restores },
                    now: { seat.clock }, pause: { seat.clock += $0; seat.paused?() },
                    keep: {
                        guard seat.keeps else { throw Outcome.place }
                        seat.kept.append($0)
                        return "/pictures/\(seat.kept.count).png"
                    },
                    drop: { seat.dropped.append($0) })
    return (browser, seat, Session(link: Link(browser, now: { seat.clock }), desk: desk, chrome: chromeID, debugPort: 9222))
}

func held() -> (Browser, Seat, Session) {
    let (browser, seat, session) = world()
    expect(session.run("hold https://example.com/app") == ["HELD h1", "DONE 1 OK"])
    expect(session.run("observe h1").last == "DONE 2 OK")
    return (browser, seat, session)
}

// A held tab whose page shows nothing protected (the usual one has a filled password field).
func plain() -> (Browser, Seat, Session) {
    let (browser, seat, session) = held()
    browser.nodes.removeAll { $0["nodeId"] as? String == "11" }
    return (browser, seat, session)
}

// The same with its picture taken: what `point` needs. The next command is the fourth.
func near(_ value: Any?, _ wanted: Double) -> Bool { (value as? Double).map { abs($0 - wanted) < 1e-6 } == true }

func pictured() -> (Browser, Seat, Session) {
    let (browser, seat, session) = plain()
    expect(session.run("picture h1") == ["PICTURE 800 600 /pictures/1.png", "DONE 3 OK"])
    return (browser, seat, session)
}

func sessionChecks() throws {
    // The protocol surface is a closed list.
    expect(Method.allCases.map(\.rawValue).sorted() == [
        "Accessibility.getFullAXTree", "Accessibility.getPartialAXTree", "DOM.describeNode", "DOM.focus", "DOM.getBoxModel", "DOM.getContentQuads",
        "DOM.getFrameOwner", "DOM.getNodeForLocation", "DOM.resolveNode",
        "DOM.scrollIntoViewIfNeeded", "DOM.setFileInputFiles", "Emulation.setFocusEmulationEnabled", "Input.dispatchDragEvent",
        "Input.dispatchKeyEvent", "Input.dispatchMouseEvent", "Input.insertText", "Input.setInterceptDrags", "Page.captureScreenshot", "Page.enable", "Page.getLayoutMetrics", "Page.handleJavaScriptDialog",
        "Page.setInterceptFileChooserDialog", "Runtime.callFunctionOn", "Runtime.evaluate", "Target.attachToTarget", "Target.closeTarget", "Target.createTarget",
        "Target.detachFromTarget", "Target.getTargets"])

    // Addresses and origins.
    expect(try sessionAddress("https://example.com/app", debugPort: 9222) == Origin("https://example.com:443/"))
    expect(try sessionAddress("http://127.0.0.1:8000/fixture/", debugPort: 9222).port == 8000)
    for bad in ["https://example.com/app?x=1", "https://example.com/app#x", "https://user@example.com/",
                "http://example.com/app", "http://localhost:8000/", "http://127.0.0.1/", "http://127.0.0.1:80/",
                "http://127.0.0.1:9222/", "http://127.0.0.2:8000/", "https://127.0.0.1:8000/", "http://127.0.0.1:70000/",
                "http://127.0.0.1:08000/", "http://127.0.0.1:8000/a.html", "http://127.0.0.1:8000/?x", "HTTP://127.0.0.1:8000/"] {
        rejects(.arguments) { _ = try sessionAddress(bad, debugPort: 9222) }
    }
    expect(Origin("https://a.example/") == Origin("HTTPS://A.example:443/x"))
    expect(Origin("https://a.example/") != Origin("https://a.example:8443/"))
    expect(Origin("https://a.example/") != Origin("http://a.example/"))
    expect(Origin("https://a.example:80/") != Origin("http://a.example/"))
    expect(Origin("http://127.0.0.1:8000/") != Origin("http://127.0.0.1:8001/"))
    expect(Origin("https://u@a.example/") == nil && Origin("file:///x") == nil && Origin("about:blank") == nil)

    // Chrome's endpoint record.
    let path = "/devtools/browser/ea59ee13-8eee-48d1-8040-915d504ae772"
    expect(try debugEndpoint("9222\n\(path)").port == 9222)
    expect(try debugEndpoint("9222\n\(path)\n").path == path)
    for bad in ["9222\n\(path)\n\n", "9222\n\(path)\nextra", "80\n\(path)", "09222\n\(path)", "9222",
                "9222\n/devtools/browser/" + String(repeating: "-", count: 36),
                "9222\n\(path.uppercased())", "9222\n\(path)/x", "\n9222\n\(path)", "99999\n\(path)"] {
        rejects(.debugging) { _ = try debugEndpoint(bad) }
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glide-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(atPath: folder) }
    func file(_ name: String, _ body: String, mode: Int = 0o600) -> String {
        FileManager.default.createFile(atPath: folder + "/" + name, contents: Data(body.utf8), attributes: [.posixPermissions: mode])
        return folder + "/" + name
    }
    expect(try ownedSmallFile(file("good", "9222\n\(path)\n")) == "9222\n\(path)\n")
    try FileManager.default.createSymbolicLink(atPath: folder + "/link", withDestinationPath: folder + "/good")
    expect(mkfifo(folder + "/pipe", 0o600) == 0)
    for bad in [folder + "/link", folder + "/pipe", folder + "/missing", folder, file("open", "x", mode: 0o622),
                file("group", "x", mode: 0o660), file("empty", ""), file("big", String(repeating: "x", count: 257))] {
        rejects(.debugging) { _ = try ownedSmallFile(bad) }
    }

    // Page text is one bounded, framed line.
    expect(quoted("a\"b\\") == #""a\"b\\""#)
    expect(quoted("a\nb\u{2028}c\u{2029}d\u{200B}e\u{7}f") == "\"a b c d e f\"")
    expect(quoted("a" + String(repeating: "\u{301}", count: 5000)).unicodeScalars.count == 122)
    expect(quoted(String(repeating: "é", count: 200)) == "\"" + String(repeating: "é", count: 120) + "\"")
    expect(protected(["type": "PASSWORD"]) && protected(["autocomplete": "section-a Current-Password"]))
    expect(protected(["autocomplete": "one-time-code"]) && protected(["autocomplete": "billing CC-number"]))
    expect(!protected(["type": "text", "autocomplete": "email"]) && !protected([:]))
    expect(protected(["autocomplete": "one-time-code\t"]) && protected(["autocomplete": "shipping\ncc-number"]))

    // The port check wants a TCP socket of that very process, listening, on 127.0.0.1.
    do {
        func socketOn(_ family: Int32, listening: Bool) -> (Int32, Int) {
            let fd = socket(family, SOCK_STREAM, 0)
            var port = 0
            if family == AF_INET {
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    expect(bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0) } }
                port = Int(UInt16(bigEndian: address.sin_port))
            } else {
                var address = sockaddr_in6()
                address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                address.sin6_family = sa_family_t(AF_INET6)
                address.sin6_addr = in6addr_loopback
                var length = socklen_t(MemoryLayout<sockaddr_in6>.size), only: Int32 = 1
                setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size))
                withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    expect(bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0) } }
                port = Int(UInt16(bigEndian: address.sin6_port))
            }
            if listening { expect(listen(fd, 1) == 0) }
            return (fd, port)
        }
        let (open4, port4) = socketOn(AF_INET, listening: true)
        let (bound, quiet) = socketOn(AF_INET, listening: false)
        let (open6, port6) = socketOn(AF_INET6, listening: true)
        expect(listens(getpid(), on: port4))
        expect(!listens(getpid(), on: quiet) && !listens(getpid(), on: port6) && !listens(getpid(), on: port4 == 65535 ? 1024 : port4 + 1))
        expect(!listens(1, on: port4) && !listens(getppid(), on: port4))
        for fd in [open4, bound, open6] { close(fd) }
        expect(!listens(getpid(), on: port4))
    }

    // The link answers errors with fixed outcomes and handles events only for its own sessions.
    do {
        var clock = 0.0
        let browser = Browser(), link = Link(browser, now: { clock })
        // Once the time is up nothing more is sent.
        clock = 1
        rejects(.incomplete) { _ = try link.call(.targets, until: 1) }
        expect(browser.sent.isEmpty)
        clock = 0
        // The same while answering a prompt: no answer goes out late, and none is reported.
        link.managed = ["s-T1"]
        browser.hooks["Target.getTargets"] = { _, _ in clock = 2 }
        browser.events["Target.getTargets"] = [["method": "Page.javascriptDialogOpening", "sessionId": "s-T1", "params": ["type": "alert"]]]
        rejects(.incomplete) { _ = try link.call(.targets, until: 1) }
        expect(browser.sent.count == 1 && link.notes.isEmpty)
        browser.hooks = [:]
        browser.queue = []
        link.managed = []
        clock = 0
        browser.fail = ["Target.getTargets"]
        rejects(.incomplete) { _ = try link.call(.targets, until: 1) }
        browser.fail = []
        browser.garbage = ["Target.getTargets"]
        rejects(.incomplete) { _ = try link.call(.targets, until: 1) }
        browser.garbage = []
        browser.silent = ["Target.getTargets"]
        rejects(.incomplete) { _ = try link.call(.targets, until: 1) }
        browser.silent = []
        link.managed = ["s-T1"]
        let dialog: Fields = ["method": "Page.javascriptDialogOpening", "sessionId": "s-T1", "params": ["type": "alert"]]
        let foreign: Fields = ["method": "Page.javascriptDialogOpening", "sessionId": "s-other", "params": ["type": "alert"]]
        let unload: Fields = ["method": "Page.javascriptDialogOpening", "sessionId": "s-T1", "params": ["type": "beforeunload"]]
        let picker: Fields = ["method": "Page.fileChooserOpened", "sessionId": "s-T1", "params": [:]]
        browser.events["Target.getTargets"] = [["id": 999_999, "result": [:]], foreign, dialog, picker, unload]
        let start = browser.sent.count
        expect(try link.call(.targets, until: 1)["targetInfos"] != nil)
        expect(browser.names(from: start) == ["Target.getTargets", "Page.handleJavaScriptDialog", "Page.handleJavaScriptDialog"])
        expect(browser.sent.dropFirst(start).allSatisfy { $0.params["accept"] as? Bool != true })
        expect(browser.sent.dropFirst(start + 1).allSatisfy { $0.session == "s-T1" })
        expect(Set(browser.sent.map(\.id)).count == browser.sent.count)
        expect(link.notes == ["DIALOG_DISMISSED", "FILE_PICKER_BLOCKED", "DIALOG_DISMISSED"])
        // A reply that carries an error is a failure whatever else it carries.
        browser.events["Target.getTargets"] = [["id": browser.sent.count + 1, "error": ["message": "x"], "result": ["targetInfos": []]]]
        rejects(.incomplete) { _ = try link.call(.targets, until: 1) }
        browser.queue = []
        link.notes = []
        // A leave-page prompt is accepted only on the one tab that is being closed.
        link.managed = ["s-T1", "s-T2"]
        link.leaving = "s-T1"
        var other = unload
        other["sessionId"] = "s-T2"
        browser.events["Target.getTargets"] = [unload, dialog, other]
        _ = try link.call(.targets, until: 1)
        expect(browser.sent.suffix(3).map { $0.params["accept"] as? Bool } == [true, false, false])
        expect(browser.sent.suffix(3).map(\.session) == ["s-T1", "s-T1", "s-T2"])
        expect(link.notes == ["DIALOG_DISMISSED", "DIALOG_DISMISSED"])
    }

    // Several requests at once: each gets its own answer, in whatever order they come and whatever comes in between.
    do {
        final class Backwards: Wire {
            let browser = Browser()
            func send(_ text: String, until deadline: TimeInterval) throws { try browser.send(text, until: deadline) }
            func receive(until deadline: TimeInterval) throws -> String {
                if browser.closed || browser.queue.isEmpty { return try browser.receive(until: deadline) }
                return browser.queue.removeLast()
            }
        }
        var clock = 0.0
        let wire = Backwards(), browser = wire.browser, link = Link(wire, now: { clock })
        browser.dom = [1: element("ONE", 1), 3: element("THREE", 3)]
        link.managed = ["s-T1"]
        browser.events["DOM.getBoxModel"] = [["method": "Page.javascriptDialogOpening", "sessionId": "s-T1", "params": ["type": "alert"]]]
        let asked: [(Method, Fields)] = [(.describe, ["backendNodeId": 1]), (.describe, ["backendNodeId": 2]), (.box, [:]), (.describe, ["backendNodeId": 3])]
        func told(_ answers: [Result<Fields, Error>]) -> [String] {
            answers.map { ((try? $0.get())?["node"] as? Fields)?["nodeName"] as? String ?? ((try? $0.get()) == nil ? "failed" : "other") }
        }
        expect(told(try link.calls(asked, on: "s-T1", until: 1)) == ["ONE", "failed", "other", "THREE"] && link.notes == ["DIALOG_DISMISSED"])
        expect(browser.names() == ["DOM.describeNode", "DOM.describeNode", "DOM.getBoxModel", "DOM.describeNode", "Page.handleJavaScriptDialog"])
        expect(Set(browser.sent.map(\.id)).count == 5)
        expect(try link.calls([], until: 1).isEmpty)
        // One that is never answered is incomplete, and its late answer is nobody's.
        browser.silent = ["DOM.getBoxModel"]
        expect(told(try link.calls(asked, on: "s-T1", until: 1)) == ["ONE", "failed", "failed", "THREE"])
        browser.silent = []
        browser.queue = ["{\"id\":\(browser.sent.last!.id),\"result\":{\"node\":{\"nodeName\":\"LATE\"}}}"]
        expect(told(try link.calls([asked[0]], until: 1)) == ["ONE"])
        browser.queue = []
        // The time runs out between a press and its release: the release is sent all the same. Nothing is sent after that.
        browser.hooks["Input.dispatchMouseEvent"] = { _, _ in clock = 5 }
        let start = browser.sent.count, pair: [(Method, Fields)] = [(.mouse, ["type": "mousePressed"]), (.mouse, ["type": "mouseReleased"])]
        _ = try link.calls(pair, on: "s-T1", until: 1)
        expect(browser.sent.dropFirst(start).map { $0.params["type"] as? String } == ["mousePressed", "mouseReleased"] && browser.deadlines.last == 6)
        rejects(.incomplete) { _ = try link.calls(pair, until: 1) }
        expect(browser.sent.count == start + 2)
        // Of questions the rest is left out then, and has no answer.
        clock = 0
        browser.hooks["DOM.describeNode"] = { _, _ in clock = 5 }
        expect(told(try link.calls(asked, on: "s-T1", until: 1)).suffix(3) == ["failed", "failed", "failed"] && browser.sent.count == start + 3)
        browser.hooks = [:]
        browser.queue = []
        // A connection that is lost in between ends all of it.
        clock = 0
        browser.hooks["DOM.getBoxModel"] = { browser, _ in browser.closed = true }
        rejects(.identity) { _ = try link.calls(asked, until: 1) }
        let end = browser.sent.count
        rejects(.identity) { _ = try link.calls(asked, until: 1) }
        expect(link.closed && browser.sent.count == end)
    }

    // Waiting for the owner's Allow that never comes.
    do {
        let (browser, _, session) = world()
        browser.silent = ["Target.getTargets"]
        rejects(.debugging) { try session.ready(within: 120) }
        browser.silent = []
        try session.ready(within: 120)
        // The whole Allow window applies to sending as well as to the reply.
        expect(browser.deadlines == [120, 120])
        // A Chrome that was replaced during the wait is not the one that was checked.
        let (_, seat, late) = world()
        seat.running = false
        rejects(.identity) { try late.ready(within: 120) }
        expect(late.over)
    }

    // Command grammar: nothing malformed reaches Chrome.
    do {
        let (browser, _, session) = held()
        let start = browser.sent.count
        var number = 2
        for bad in ["", "hold", "hold https://example.com/app extra", "hold https://example.com/app?x", "observe", "observe h0",
                    "observe h01", "observe h2", "observe H1", "click h1", "click h1 0", "click h1 01", "click h1 1 2",
                    "click h1 one", "type h1 1", "key h1 F5", "picture", "picture h2", "picture h1 x", "picture H1", "picture h1 ",
                    "point", "point h1", "point h1 10", "point h1 10 10 ", "point h1 10 10 10", "point h1 01 10", "point h1 10 01", "point h1 10 -1",
                    "point h1 +1 10", "point h1 1.5 10", "point h1 100000 10", "point h1 10 100000", "point h1 \u{661} 10", "point h1  10",
                    "point h2 10 10", "point H1 10 10", "read", "read h1", "read h1 ", "read h1   ", "read h2 1", "read H1 1", "script", "script h1",
                    "script h1 ", "script h2 1", "Script h1 1", "read h1 1\u{7}", "script h1 '\u{2028}'", "key h1 enter", "key h1", "close", "quit now", "bogus",
                    "observe h1 ", " observe h1", "key h1 Tab\u{7}", "type h1 2 a\u{7}b", "type h1 2 a\u{2028}b",
                    "type h1 2 a\u{200B}b", "type h1 3 " + String(repeating: "x", count: 2001)] {
            number += 1
            expect(session.run(bad) == ["DONE \(number) INVALID_REQUEST"])
        }
        expect(browser.count("Input.") == 0 && browser.count("Target.createTarget") == 0)
        expect(browser.names(from: start).allSatisfy { $0 == "Target.getTargets" || $0 == "Accessibility.getFullAXTree" })
    }

    // hold: exactly one page with exactly that address.
    do {
        let (browser, _, session) = world()
        expect(session.run("hold https://example.com/other") == ["DONE 1 NOT_FOUND"])
        expect(session.run("hold https://example.com/App") == ["DONE 2 NOT_FOUND"])
        expect(session.run("hold https://example.com/ap") == ["DONE 3 NOT_FOUND"])
        browser.order.append("T2")
        browser.pages["T2"] = ("https://example.com/app", nil)
        expect(session.run("hold https://example.com/app") == ["DONE 4 AMBIGUOUS"])
        expect(browser.count("Target.attachToTarget") == 0)
        browser.pages["T2"] = ("https://example.com/second", nil)
        let start = browser.sent.count
        expect(session.run("hold https://example.com/app") == ["HELD h1", "DONE 5 OK"])
        expect(browser.names(from: start) == ["Target.getTargets", "Target.attachToTarget", "Emulation.setFocusEmulationEnabled",
                                              "Page.enable", "Page.setInterceptFileChooserDialog"])
        expect(browser.last("Target.attachToTarget")?["flatten"] as? Bool == true)
        expect(browser.last("Emulation.setFocusEmulationEnabled")?["enabled"] as? Bool == true)
        expect(browser.last("Page.setInterceptFileChooserDialog")?["enabled"] as? Bool == true)
        expect(browser.sent.suffix(3).allSatisfy { $0.session == "s-T1" })
        expect(session.run("hold https://example.com/app") == ["DONE 6 INVALID_REQUEST"])
        expect(browser.count("Target.attachToTarget") == 1)
        // A failed set-up leaves nothing attached.
        browser.fail = ["Page.enable"]
        expect(session.run("hold https://example.com/second") == ["DONE 7 INCOMPLETE"])
        expect(browser.sent.last?.method == "Target.detachFromTarget" && browser.count("Target.closeTarget") == 0)
        expect(session.run("observe h2") == ["DONE 8 INVALID_REQUEST"])
    }
    // Cleaning up after a failed set-up gets its own time, even when the command's time is what ran out.
    do {
        let (browser, seat, session) = world()
        browser.fail = ["Page.enable"]
        browser.hooks["Page.enable"] = { _, _ in seat.clock += 20 }
        expect(session.run("open https://example.com/slow") == ["DONE 1 INCOMPLETE"])
        expect(browser.names().suffix(2) == ["Target.detachFromTarget", "Target.closeTarget"])
        expect(browser.deadlines.suffix(2) == [22, 22] && browser.pages["N1"] == nil)
    }

    // open: always in the background, at most eight handles, cleaned up when set-up fails.
    do {
        let (browser, _, session) = world()
        expect(session.run("open http://127.0.0.1:8000/fixture/") == ["OPENED h1", "DONE 1 OK"])
        expect(browser.last("Target.createTarget")?["background"] as? Bool == true)
        expect(browser.last("Target.createTarget")?["url"] as? String == "http://127.0.0.1:8000/fixture/")
        expect(browser.last("Target.createTarget")?.count == 2)
        for number in 2...8 { expect(session.run("open https://example.com/p\(number)").first == "OPENED h\(number)") }
        expect(session.run("open https://example.com/p9") == ["DONE 9 INVALID_REQUEST"])
        expect(session.run("hold https://example.com/app") == ["DONE 10 INVALID_REQUEST"])
        expect(browser.count("Target.createTarget") == 8)
        expect(session.run("close h8") == ["CLOSED", "DONE 11 OK"])
        browser.fail = ["Emulation.setFocusEmulationEnabled"]
        expect(session.run("open https://example.com/p9") == ["DONE 12 INCOMPLETE"])
        expect(browser.names().suffix(2) == ["Target.detachFromTarget", "Target.closeTarget"])
        expect(browser.pages["N9"] == nil)
    }

    // observe: a numbered outline, with page text treated as data.
    do {
        let (browser, _, session) = world()
        _ = session.run("hold https://example.com/app")
        expect(session.run("observe h1") == [
            "[1] button \"Add one\"", "[2] textbox \"Note\" value=\"old \\\"text\\\"\"", "[3] link \"More\"",
            "[4] button \"Inner\" disabled", "heading \"Title\"", "text \"Loose text \\\\ here\"",
            "[5] textbox \"Password\" protected", "DONE 2 OK"])
        expect(!session.run("observe h1").joined().contains("hunter2"))
        browser.nodes = [ax("1", "RootWebArea", parent: nil, children: (2...500).map(String.init))]
            + (2...500).map { ax(String($0), "button", "B\($0)", backend: $0) }
        let long = session.run("observe h1")
        expect(long.count == 402 && long[399].hasSuffix("] button \"B401\"") && long[400] == "TRUNCATED 401 499")
        // More than forty valued fields: the rest are listed, and say that their value is not.
        browser.nodes = [ax("1", "RootWebArea", parent: nil, children: (2...50).map(String.init))]
            + (2...50).map { ax(String($0), "textbox", "F", backend: 8, value: "v") }
        let many = session.run("observe h1")
        expect(many.filter { $0.hasSuffix("value=\"v\"") }.count == 40 && many.filter { $0.hasSuffix("\"F\" value not shown") }.count == 9)
        browser.nodes = []
        expect(session.run("observe h1") == ["DONE 6 OK"])
    }

    // Every step first proves the tab is still there and still on the origin the operator named.
    for (change, outcome) in [("gone", "TAB_GONE"), ("https://other.example/app", "LEFT_SITE"),
                              ("https://example.com:8443/app", "LEFT_SITE"), ("http://example.com/app", "LEFT_SITE"),
                              ("chrome://settings/", "LEFT_SITE")] {
        for command in ["observe h1", "click h1 1", "type h1 2 hello", "key h1 Enter", "picture h1", "point h1 10 10"] {
            let (browser, _, session) = pictured()
            browser.order.insert("T0", at: 0)
            browser.pages["T0"] = ("https://example.com/app", nil)
            if change == "gone" { browser.pages["T1"] = nil } else { browser.pages["T1"]?.url = change }
            let start = browser.sent.count
            expect(session.run(command) == ["DONE 4 \(outcome)"])
            expect(browser.names(from: start) == ["Target.getTargets"])
        }
    }
    // The same proof is repeated immediately before the first input frame.
    // Right before and right after each step that runs page script, and again as the last exchange before the input.
    // (type's first tab list is its own proof before it reads the page, covered above.)
    for (command, moments, script) in [("click h1 1", [2, 3, 4], "DOM.scrollIntoViewIfNeeded"), ("type h1 2 hello", [2, 3, 4], "DOM.focus"),
                                       ("click h1 1", [1, 2], ""), ("key h1 Enter", [1], "")] {
        for moment in moments {
            let (browser, _, session) = held()
            browser.away = script.contains("scroll")
            var calls = 0
            browser.hooks["Target.getTargets"] = { browser, _ in
                calls += 1
                if calls == moment { browser.pages["T1"]?.url = "https://other.example/" }
            }
            expect(session.run(command) == ["DONE 3 LEFT_SITE"])
            expect(browser.count("Input.") == 0 && browser.sent.last?.method == "Target.getTargets")
            // The step is not sent to a tab that has left; after a step that ran, only the tab list is read.
            if moment == moments[0], !script.isEmpty { expect(browser.count(script) == 0) }
            if moment == moments[0] + 1, !script.isEmpty { expect(browser.names().suffix(2) == [script, "Target.getTargets"]) }
        }
    }

    // An element is acted on only while it is still what the operator saw.
    for change in ["renamed", "role", "removed", "ignored", "beyond"] {
        for command in ["click h1 1", "type h1 2 hello"] {
            let (browser, _, session) = held()
            let index = command.hasPrefix("click") ? 1 : 3
            switch change {
            case "renamed": browser.nodes[index]["name"] = ["value": "Delete everything"]
            case "role": browser.nodes[index]["role"] = ["value": "link"]
            case "removed": browser.nodes.remove(at: index)
            case "ignored": browser.nodes[index]["ignored"] = true
            default: break
            }
            let run = change == "beyond" ? command.replacingOccurrences(of: " 1", with: " 9").replacingOccurrences(of: " 2 ", with: " 9 ") : command
            expect(session.run(run) == ["DONE 3 STALE"])
            expect(browser.count("Input.") == 0 && browser.count("DOM.focus") == 0)
        }
    }

    // click: measure, hit-test, prove, then three mouse frames at the centre.
    do {
        let (browser, seat, session) = held()
        let start = browser.sent.count
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"])
        // Everything is checked before the pointer comes, and all of it again once it is there: the control, then what is
        // above it and what is hit. The proof is an exchange of its own after that.
        let checks = ["Accessibility.getPartialAXTree", "DOM.getContentQuads", "Page.getLayoutMetrics", "DOM.describeNode",
                      "DOM.describeNode", "DOM.describeNode", "DOM.getNodeForLocation"]
        let clicking = checks + ["Target.getTargets", "Input.dispatchMouseEvent", "Target.getTargets"]
            + checks + ["Target.getTargets", "Input.dispatchMouseEvent", "Input.dispatchMouseEvent", "Target.getTargets"]
        expect(browser.names(from: start) == ["Target.getTargets"] + clicking)
        // One that is outside the window, or covered where it is, is scrolled to, and then everything is checked anew.
        for reason in ["away", "covered"] {
            let (browser, _, session) = held()
            if reason == "away" { browser.away = true } else {
                browser.hit = 999
                browser.hooks["DOM.scrollIntoViewIfNeeded"] = { browser, _ in browser.hit = 70 }
            }
            let start = browser.sent.count
            expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"])
            expect(browser.names(from: start) == ["Target.getTargets"] + (reason == "away" ? checks.dropLast() : checks)
                + ["Target.getTargets", "DOM.scrollIntoViewIfNeeded", "Target.getTargets"] + clicking)
        }
        // The reply does not wait for a window: no time passes.
        expect(seat.clock == 0)
        let mouse = browser.sent.filter { $0.method == "Input.dispatchMouseEvent" }
        expect(mouse.map { $0.params["type"] as? String } == ["mouseMoved", "mousePressed", "mouseReleased"])
        expect(mouse.allSatisfy { $0.params["x"] as? Int == 30 && $0.params["y"] as? Int == 20 && $0.session == "s-T1" })
        expect(mouse.map { $0.params["clickCount"] as? Int } == [0, 1, 1])
        expect(browser.last("DOM.getNodeForLocation")?["x"] as? Int == 30 && browser.last("DOM.getNodeForLocation")?["y"] as? Int == 20)
        let deep = browser.sent.first { $0.method == "DOM.describeNode" && $0.params["depth"] != nil }!.params
        expect(deep["depth"] as? Int == -1 && deep["pierce"] as? Bool == true)
        expect(browser.names(from: start).filter { $0 == "Target.getTargets" }.count == 5)
        expect(seat.activated.isEmpty && !session.over)
        // On a scrolled page the hit test takes the place in the page, the mouse the place in the window.
        browser.scroll = 2500.4
        expect(session.run("click h1 1") == ["CLICKED", "DONE 4 OK"])
        // They are the same spot, also when the page is scrolled by a fraction of a pixel.
        expect(browser.last("DOM.getNodeForLocation")?["x"] as? Int == 30 && browser.last("DOM.getNodeForLocation")?["y"] as? Int == 2521)
        expect(browser.sent.filter { $0.method == "Input.dispatchMouseEvent" }.suffix(3).allSatisfy { $0.params["x"] as? Int == 30 && near($0.params["y"], 20.6) })
    }
    // A second click on the same control: the pointer rests there already. Everything is checked once more, and pressed.
    let resting = ["Target.getTargets", "Accessibility.getPartialAXTree", "DOM.getContentQuads",
                   "Page.getLayoutMetrics", "DOM.describeNode", "DOM.describeNode", "DOM.describeNode", "DOM.getNodeForLocation", "Target.getTargets",
                   "Input.dispatchMouseEvent", "Input.dispatchMouseEvent", "Target.getTargets"]
    func moves(_ browser: Browser) -> Int { browser.sent.filter { $0.params["type"] as? String == "mouseMoved" }.count }
    func presses(_ browser: Browser) -> Int { browser.sent.filter { $0.params["type"] as? String == "mousePressed" }.count }
    do {
        let (browser, _, session) = held()
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"])
        for number in 4...6 {
            let start = browser.sent.count
            // (The list that the window check still owed has read is the first proof as well.)
            expect(session.run("click h1 1") == ["CLICKED", "DONE \(number) OK"] && browser.names(from: start) == resting)
        }
        expect(moves(browser) == 1 && presses(browser) == 4)
        // Looking at the page moves nothing.
        expect(session.run("observe h1").last == "DONE 7 OK" && session.run("click h1 1") == ["CLICKED", "DONE 8 OK"] && moves(browser) == 1)
    }
    // Whatever else happened in between, or a control that is somewhere else now, sends the pointer again.
    for between in ["click h1 4", "type h1 2 x", "key h1 Tab", "hover h1 1", "hover h1 4", "drag h1 1 4", "script h1 1", "point h1 10 10", "moved", "failed",
                    "another tab", "covered"] {
        let (browser, _, session) = plain()
        browser.nodes[6] = ax("6", "button", "Inner", backend: 10, parent: "5")
        browser.dom[10] = element("BUTTON", 10, [], children: [element("#text", 70)])
        expect(session.run("observe h1").last == "DONE 3 OK" && session.run("picture h1").last == "DONE 4 OK")
        expect(session.run("click h1 1") == ["CLICKED", "DONE 5 OK"])
        switch between {
        case "moved": browser.quads = [[10, 30, 50, 30, 50, 50, 10, 50]]
        case "failed":
            browser.fail = ["Input.dispatchMouseEvent"]
            expect(session.run("click h1 1") == ["DONE 6 INCOMPLETE"])
            browser.fail = []
        case "another tab":
            expect(session.run("open https://example.com/two").first == "OPENED h2" && session.run("observe h2").last == "DONE 7 OK")
            expect(session.run("click h2 1") == ["CLICKED", "DONE 8 OK"])
        case "covered":
            browser.hit = 999
            expect(session.run("click h1 1") == ["DONE 6 OBSCURED"])
            browser.hit = 70
        default:
            browser.boxes = between.hasPrefix("drag") ? [10: [[10, 60, 50, 60, 50, 80, 10, 80]]] : [:]
            browser.hitAt = between.hasPrefix("drag") ? { _, _ in 70 } : nil
            expect(session.run(between).last == "DONE 6 OK")
            browser.boxes = [:]
        }
        let start = moves(browser), pressed = presses(browser)
        expect(session.run("click h1 1").first == "CLICKED" && presses(browser) == pressed + 1)
        // (A click that is refused has scrolled before.)
        expect(moves(browser) == start + 1)
    }
    // Page script that Glide itself sets off, by scrolling or moving the focus, may have changed what is under the pointer.
    do {
        let (browser, _, session) = held()
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"])
        browser.away = true
        expect(session.run("click h1 1") == ["CLICKED", "DONE 4 OK"] && browser.count("DOM.scroll") == 1 && moves(browser) == 2)
        browser.focusLands = false
        expect(session.run("type h1 2 x") == ["DONE 5 NOT_EDITABLE"])
        expect(session.run("click h1 1") == ["CLICKED", "DONE 6 OK"] && moves(browser) == 3 && presses(browser) == 3)
        let (page, _, _, frame) = framed()
        for number in 6...7 { expect(frame.run("click h2 1") == ["CLICKED", "DONE \(number) OK"]) }
        expect(moves(page) == 2 && presses(page) == 2)
    }
    // A resting pointer is no reason to press what is not the same any more.
    for (trick, outcome) in [("renamed", "STALE"), ("gone", "STALE"), ("document", "STALE"), ("covered", "OBSCURED"), ("newtab", "OPENS_TAB"), ("form", "OPENS_TAB"),
                             ("menu", "CHOOSE_OPTION"), ("elsewhere", "LEFT_SITE")] {
        let (browser, _, session) = held()
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"])
        switch trick {
        case "renamed": browser.nodes[1]["name"] = ["value": "Delete everything"]
        case "gone": browser.nodes.remove(at: 1)
        case "document": browser.nodes[0]["backendDOMNodeId"] = 2; browser.dom[2] = element("#document", 2)
        case "covered": browser.hit = 999
        case "newtab": browser.dom[7] = element("BUTTON", 7, ["formtarget", "_blank"], children: [element("#text", 70)])
        case "form": browser.dom[1] = element("FORM", 1, ["target", "_blank"])
        case "menu": browser.dom[7] = element("SELECT", 7, [], children: [element("#text", 70)])
        default: browser.hooks["DOM.getNodeForLocation"] = { browser, _ in browser.pages["T1"]?.url = "https://other.example/" }
        }
        expect(session.run("click h1 1") == ["DONE 4 \(outcome)"] && presses(browser) == 1)
    }
    // A control with very much in it still says what it is before that is too much to look through.
    for (name, attributes, outcome) in [("SELECT", [String](), "CHOOSE_OPTION"), ("BUTTON", ["formtarget", "_blank"], "OPENS_TAB"), ("DIV", [], "INCOMPLETE")] {
        let (browser, _, session) = held()
        browser.dom[7] = element(name, 7, attributes, children: [element("DIV", 99, [], children: (100..<5200).map { element("OPTION", $0) })])
        expect(session.run("click h1 1") == ["DONE 3 \(outcome)"] && browser.count("Input.") == 0)
    }
    // The list read at the start of a command is the first proof only while it is fresh and says where the tab is.
    for (trick, lists) in [("fresh", 1), ("old", 2), ("empty", 2)] {
        let (browser, seat, session) = held()
        expect(session.run("key h1 Tab") == ["PRESSED", "DONE 3 OK"])
        var asked = 0
        browser.hooks["Target.getTargets"] = { browser, _ in
            asked += 1
            if trick == "old", asked == 1 { seat.clock += 0.06 }
            if trick == "empty" { browser.pages["T1"]?.url = asked == 1 ? "" : "https://example.com/app" }
        }
        let start = browser.sent.count
        expect(session.run("key h1 Tab") == ["PRESSED", "DONE 4 OK"])
        expect(browser.names(from: start).prefix { $0 == "Target.getTargets" }.count == lists)
    }
    // Nor is an element clicked outside a page area of a broken size.
    for (quad, size) in [([780.0, 10, 820, 10, 820, 30, 780, 30], (800.5, 600.0)), ([10.0, 580, 50, 580, 50, 620, 10, 620], (800.0, 600.5))] {
        let (browser, _, session) = held()
        (browser.quads, browser.size) = ([quad], size)
        (browser.across, browser.scroll) = (0.2, 0.2)
        expect(session.run("click h1 1") == ["DONE 3 OBSCURED"] && browser.count("Input.") == 0)
        (browser.across, browser.scroll) = (0, 0)
        expect(session.run("click h1 1") == ["CLICKED", "DONE 4 OK"])
    }
    // Anything drawn over the element, or a shape that is not a real box, stops the click.
    for obstacle in ["other", "error", "flat", "negative", "far", "none", "short", "huge", "below", "beside", "pinched", "shifted", "unmeasured",
                     "frame", "inframe"] {
        let (browser, _, session) = held()
        switch obstacle {
        case "other": browser.hit = 999
        case "error": browser.hit = nil
        case "flat": browser.quads = [[10, 10, 50, 10, 50, 10.5, 10, 10.5]]
        case "negative": browser.quads = [[-40, 10, -10, 10, -10, 30, -40, 30]]
        case "far": browser.quads = [[1e9, 10, 1e9 + 40, 10, 1e9 + 40, 30, 1e9, 30]]
        case "none": browser.quads = []
        case "short": browser.quads = [[10, 10, 50, 10]]
        case "below": browser.quads = [[10, 590, 50, 590, 50, 612, 10, 612]]
        case "beside": browser.quads = [[810, 10, 850, 10, 850, 30, 810, 30]]
        case "pinched": browser.view["scale"] = 2
        case "shifted": browser.view["offsetY"] = 4
        case "unmeasured": browser.view = [:]
        case "frame", "inframe":
            browser.dom[7] = element("BUTTON", 7, [], children: [element("IFRAME", 71, [], children: [element("#text", 72)])])
            browser.hit = obstacle == "frame" ? 71 : 72
        default: browser.dom[7] = element("BUTTON", 7, [], children: (100..<5200).map { element("I", $0) })
        }
        expect(session.run("click h1 1") == ["DONE 3 \(obstacle == "huge" ? "INCOMPLETE" : "OBSCURED")"])
        expect(browser.count("Input.") == 0)
    }

    // A link that would open a new tab is never clicked: same origin opens in the background, the rest is refused.
    do {
        let (browser, seat, session) = held()
        browser.dom[9] = element("A", 9, ["href", "/more?x=1", "TARGET", "_Blank"])
        expect(session.run("click h1 3") == ["OPENED h2", "DONE 3 OK"])
        expect(browser.last("Target.createTarget")?["url"] as? String == "https://example.com/more?x=1")
        expect(browser.last("Target.createTarget")?["background"] as? Bool == true)
        expect(browser.count("Input.") == 0 && seat.activated.isEmpty)
        expect(session.run("observe h2").last == "DONE 4 OK")
        for same in ["_self", "_PARENT", "_top", ""] {
            browser.dom[9] = element("A", 9, ["target", same], children: [element("#text", 70)])
            expect(session.run("click h1 3").first == "CLICKED")
        }
        expect(browser.count("Target.createTarget") == 1)
        browser.dom[9] = element("AREA", 9, ["target", "pop"])
        expect(session.run("click h1 3").first == "OPENED h3" && browser.count("Target.createTarget") == 2)
    }
    for refusal in ["cross", "port", "nourl", "long", "form", "formurl", "formtarget", "full"] {
        let (browser, _, session) = held()
        var command = "click h1 3"
        browser.dom[9] = element("A", 9, ["target", "_blank"])
        switch refusal {
        case "cross": browser.nodes[4] = ax("4", "link", "More", backend: 9, props: ["url": "https://other.example/more"])
        case "port": browser.nodes[4] = ax("4", "link", "More", backend: 9, props: ["url": "https://example.com:8443/more"])
        case "nourl":
            // (A button instead of the link is another control, with a number of its own.)
            browser.nodes[4] = ax("4", "button", "More", backend: 9)
            command = "click h1 6"
        case "long": browser.nodes[4] = ax("4", "link", "More", backend: 9,
                                           props: ["url": "https://example.com/" + String(repeating: "a", count: 2048)])
        case "form":
            browser.dom[9] = element("A", 9)
            browser.dom[1] = element("FORM", 1, ["target", "results"])
            command = "click h1 1"
        case "formurl": browser.dom[9] = element("FORM", 9, ["target", "_blank"])
        case "formtarget":
            browser.dom[7] = element("BUTTON", 7, ["formtarget", "_blank"])
            command = "click h1 1"
        default: for number in 2...8 { expect(session.run("open https://example.com/p\(number)").first == "OPENED h\(number)") }
        }
        let made = browser.count("Target.createTarget")
        _ = session.run("observe h1")
        expect(session.run(command).last?.hasSuffix(" OPENS_TAB") == true)
        expect(browser.count("Input.") == 0 && browser.count("Target.createTarget") == made)
    }
    // What sits under the click point inside the control counts too, and so does a form elsewhere in the page.
    for (inner, outcome) in [(element("A", 71, ["target", "_blank"], children: [element("#text", 70)]), "OPENS_TAB"),
                             (element("SPAN", 71, [], children: [element("BUTTON", 72, ["formtarget", "x"], children: [element("#text", 70)])]), "OPENS_TAB"),
                             (element("INPUT", 70, ["type", "Submit", "form", "elsewhere"]), "OPENS_TAB"),
                             (element("A", 71, ["target", "_self"], children: [element("#text", 70)]), "OK"),
                             (element("INPUT", 70, ["type", "text", "form", "elsewhere"]), "OK")] {
        let (browser, _, session) = held()
        // The second child is a new-tab link beside the click point, which changes nothing.
        browser.dom[7] = element("DIV", 7, [], children: [inner, element("A", 73, ["target", "_blank"], children: [element("#text", 74)])])
        expect(session.run("click h1 1").last == "DONE 3 \(outcome)")
        expect(browser.count("Input.") == (outcome == "OK" ? 3 : 0) && browser.count("Target.createTarget") == 0)
    }
    for (attributes, outcome) in [(["form", "elsewhere"], "OPENS_TAB"), (["form", "elsewhere", "type", "submit"], "OPENS_TAB"),
                                  (["form", "elsewhere", "formtarget", "_blank"], "OPENS_TAB"),
                                  (["form", "elsewhere", "type", "Button"], "OK"), (["form", "elsewhere", "formtarget", "_self"], "OK")] {
        let (browser, _, session) = held()
        browser.dom[7] = element("BUTTON", 7, attributes, children: [element("#text", 70)])
        expect(session.run("click h1 1").last == "DONE 3 \(outcome)")
        expect(browser.count("Input.") == (outcome == "OK" ? 3 : 0))
    }
    // Scrolling the control into view runs page script. Whatever it changes is seen before the click.
    for (trick, outcome) in [("formtarget", "OPENS_TAB"), ("form", "OPENS_TAB"), ("renamed", "STALE"), ("nested", "OPENS_TAB")] {
        let (browser, _, session) = held()
        browser.away = true
        browser.hooks["DOM.scrollIntoViewIfNeeded"] = { browser, _ in
            switch trick {
            case "formtarget": browser.dom[7] = element("BUTTON", 7, ["formtarget", "_blank"], children: [element("#text", 70)])
            case "form": browser.dom[1] = element("FORM", 1, ["target", "_blank"])
            case "renamed": browser.nodes[1]["name"] = ["value": "Delete everything"]
            default: browser.dom[7] = element("DIV", 7, [], children: [element("A", 71, ["target", "x"], children: [element("#text", 70)])])
            }
        }
        expect(session.run("click h1 1") == ["DONE 3 \(outcome)"] && browser.count("Input.") == 0)
    }
    // A control that cannot be scrolled to is not clicked; if it is also no longer what was listed, that is what is said.
    do {
        let (browser, _, session) = held()
        browser.away = true
        browser.fail = ["DOM.scrollIntoViewIfNeeded"]
        expect(session.run("click h1 1") == ["DONE 3 INCOMPLETE"] && browser.count("Input.") == 0)
        browser.nodes[1]["ignored"] = true
        expect(session.run("click h1 1") == ["DONE 4 STALE"])
    }
    // A window opened by the scroll step is dealt with at once, however the click would have ended.
    for ending in ["clicked", "stale", "newtab", "refused", "covered", "unscrollable", "late"] {
        let (browser, seat, session) = held()
        browser.away = true
        switch ending {
        case "newtab": browser.dom[7] = element("A", 7, ["target", "_blank"])
        case "refused": browser.dom[7] = element("BUTTON", 7, ["formtarget", "_blank"])
        case "covered": browser.hit = 999
        case "unscrollable": browser.fail = ["DOM.scrollIntoViewIfNeeded"]
        default: break
        }
        browser.hooks["DOM.scrollIntoViewIfNeeded"] = { browser, _ in
            browser.order.append("P1")
            browser.pages["P1"] = ("https://ads.example/", "T1")
            seat.front = 45
            if ending == "stale" { browser.nodes[1]["name"] = ["value": "Other"] }
            if ending == "late" { seat.clock += 20 }
        }
        expect(session.run("click h1 1") == ["FOCUS RESTORED", "DONE 3 FOCUS_TAKEN"])
        expect(browser.count("Input.") == 0 && browser.count("Target.createTarget") == 0 && browser.count("Accessibility.") == 2)
        expect(browser.pages["P1"] == nil && seat.activated == [900] && session.over)
    }
    // Something above the control that Chrome does not describe could open a tab: nothing is pressed.
    do {
        let (browser, _, session) = held()
        browser.dom[1] = nil
        expect(session.run("click h1 1") == ["DONE 3 STALE"] && browser.count("Input.") == 0)
    }
    // The walk must end at the page itself: a loose branch or a parent that is not a name refuses.
    for trick in ["detached", "numeric"] {
        let (browser, _, session) = held()
        browser.nodes[1] = ax("2", "button", "Add one", backend: 7, parent: "c1", children: ["20"])
        var loose = ax("c1", "generic", parent: nil, ignored: true)
        if trick == "numeric" { loose["parentId"] = 1 }
        browser.nodes.append(loose)
        expect(session.run("click h1 1") == ["DONE 3 STALE"] && browser.count("Input.") == 0)
    }
    // The walk up the page must reach the top: a very deep or broken chain refuses.
    for (depth, broken, outcome) in [(200, false, "OK"), (300, false, "OPENS_TAB"), (3, true, "STALE")] {
        let (browser, _, session) = held()
        browser.nodes[1] = ax("2", "button", "Add one", backend: 7, parent: "c1", children: ["20"])
        browser.nodes += (1...depth).map { ax("c\($0)", "generic", parent: $0 == depth ? (broken ? "nowhere" : "1") : "c\($0 + 1)", ignored: true) }
        expect(session.run("click h1 1").last == "DONE 3 \(outcome)")
        expect(browser.count("Input.") == (outcome == "OK" ? 3 : 0))
    }
    // A new-tab form far up the page is still found.
    do {
        let (browser, _, session) = held()
        browser.nodes[1] = ax("2", "button", "Add one", backend: 7, parent: "c1", children: ["20"])
        browser.nodes += (1...100).map { ax("c\($0)", "generic", backend: $0 == 90 ? 900 : nil, parent: $0 == 100 ? "1" : "c\($0 + 1)", ignored: true) }
        browser.dom[900] = element("FORM", 900, ["target", "_blank"])
        expect(session.run("click h1 1") == ["DONE 3 OPENS_TAB"] && browser.count("Input.") == 0)
    }
    // A target attribute on a node that cannot open anything is no reason to refuse.
    do {
        let (browser, _, session) = held()
        browser.dom[7] = element("BUTTON", 7, ["target", "_blank"], children: [element("#text", 70)])
        browser.dom[1] = element("HTML", 1, ["formtarget", "_blank"])
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"])
    }

    // type: only into the chosen, editable, unprotected field, and only once focus is really there.
    do {
        let (browser, _, session) = held()
        let start = browser.sent.count
        expect(session.run("type h1 2 hello  wide world") == ["TYPED", "DONE 3 OK"])
        expect(Array(browser.names(from: start).prefix(12)) == [
            "Target.getTargets", "Accessibility.getPartialAXTree", "DOM.describeNode", "Target.getTargets", "DOM.focus", "Target.getTargets",
            "Accessibility.getPartialAXTree", "DOM.describeNode", "Target.getTargets",
            "Input.dispatchKeyEvent", "Input.dispatchKeyEvent", "Input.insertText"])
        expect(browser.last("Input.insertText")?["text"] as? String == "hello  wide world")
        let keys = browser.sent.filter { $0.method == "Input.dispatchKeyEvent" }.map(\.params)
        expect(keys[0]["commands"] as? [String] == ["selectAll"] && keys[0]["type"] as? String == "rawKeyDown")
        expect(keys[1]["commands"] == nil && keys[1]["type"] as? String == "keyUp")
        expect(browser.last("DOM.focus")?["backendNodeId"] as? Int == 8)
    }
    for refusal in ["password", "otp", "card", "button", "disabled", "readonly", "unfocused"] {
        let (browser, _, session) = held()
        var command = "type h1 2 hello", outcome = "NOT_EDITABLE"
        switch refusal {
        case "password": command = "type h1 5 hello"; outcome = "PROTECTED_FIELD"
        case "otp": browser.dom[8] = element("INPUT", 8, ["autocomplete", "One-Time-Code"]); outcome = "PROTECTED_FIELD"
        case "card": browser.dom[8] = element("INPUT", 8, ["autocomplete", "cc-number"]); outcome = "PROTECTED_FIELD"
        case "button": command = "type h1 1 hello"
        case "disabled": browser.nodes[3] = ax("3", "textbox", "Note", backend: 8, value: "old \"text\"", props: ["disabled": true])
        case "readonly": browser.nodes[3] = ax("3", "textbox", "Note", backend: 8, value: "old \"text\"", props: ["readonly": true])
        default: browser.focusLands = false
        }
        expect(session.run(command) == ["DONE 3 \(outcome)"])
        expect(browser.count("Input.") == 0)
        expect(browser.count("DOM.focus") == (refusal == "unfocused" ? 1 : 0))
    }

    // A field that has the focus already is not focused again, and everything about it is checked all the same.
    for (trick, outcome) in [("", "OK"), ("password", "PROTECTED_FIELD"), ("readonly", "NOT_EDITABLE"), ("disabled", "NOT_EDITABLE"), ("renamed", "STALE"),
                             ("select", "CHOOSE_OPTION"), ("elsewhere", "LEFT_SITE")] {
        let (browser, _, session) = held()
        expect(session.run("type h1 2 one").last == "DONE 3 OK" && browser.count("DOM.focus") == 1)
        switch trick {
        case "password": browser.dom[8] = element("INPUT", 8, ["type", "password"])
        case "readonly", "disabled":
            browser.nodes[3]["properties"] = [["name": "focused", "value": ["value": true]], ["name": trick, "value": ["value": true]]]
        case "renamed": browser.nodes[3]["name"] = ["value": "Other"]
        case "select": browser.dom[8] = element("SELECT", 8, [])
        case "elsewhere": browser.hooks["DOM.describeNode"] = { browser, _ in browser.pages["T1"]?.url = "https://other.example/" }
        default: break
        }
        let start = browser.sent.count, typed = browser.count("Input.")
        expect(session.run("type h1 2 two") == (outcome == "OK" ? ["TYPED", "DONE 4 OK"] : ["DONE 4 \(outcome)"]))
        expect(browser.count("DOM.focus") == 1 && browser.count("Input.") == typed + (outcome == "OK" ? 3 : 0))
        if outcome == "OK" {
            expect(browser.names(from: start) == ["Target.getTargets", "Accessibility.getPartialAXTree", "DOM.describeNode", "Target.getTargets",
                                                 "Input.dispatchKeyEvent", "Input.dispatchKeyEvent", "Input.insertText", "Target.getTargets"])
        }
    }
    // A field that is gone once it has the focus is no field to type into, and without the keys that select what is in
    // the field no text is sent.
    do {
        let (browser, _, session) = held()
        browser.hooks["DOM.focus"] = { browser, _ in browser.nodes.removeAll { $0["backendDOMNodeId"] as? Int == 8 } }
        expect(session.run("type h1 2 hello") == ["DONE 3 NOT_EDITABLE"] && browser.count("Input.") == 0)
        let (other, _, second) = held()
        other.fail = ["Input.dispatchKeyEvent"]
        expect(second.run("type h1 2 hello") == ["DONE 3 INCOMPLETE"] && other.count("Input.dispatchKeyEvent") == 2 && other.count("Input.insertText") == 0)
    }

    // Taking focus runs page script. Whatever it changes is seen before any text is sent.
    for (trick, outcome) in [("password", "PROTECTED_FIELD"), ("readonly", "NOT_EDITABLE"), ("disabled", "NOT_EDITABLE"),
                             ("role", "NOT_EDITABLE"), ("hidden", "NOT_EDITABLE"), ("popup", "FOCUS_TAKEN")] {
        let (browser, seat, session) = held()
        browser.hooks["DOM.focus"] = { browser, _ in
            switch trick {
            case "password": browser.dom[8] = element("INPUT", 8, ["type", "password"])
            case "role": browser.nodes[3]["role"] = ["value": "button"]
            case "hidden": browser.nodes[3]["ignored"] = true
            case "popup":
                browser.order.append("P1")
                browser.pages["P1"] = ("https://ads.example/", "T1")
                seat.front = 45
            default: browser.nodes[3] = ax("3", "textbox", "Note", backend: 8, value: "x", props: [trick: true])
            }
        }
        expect(session.run("type h1 2 hello") == (trick == "popup" ? ["FOCUS RESTORED"] : []) + ["DONE 3 \(outcome)"])
        expect(browser.count("Input.") == 0 && browser.count("DOM.focus") == 1)
        if trick == "popup" { expect(browser.pages["P1"] == nil && seat.activated == [900] && session.over) }
    }

    // A window opened by the focus step is dealt with even when that step then fails or the tab has left.
    for trick in ["password", "readonly", "left", "gone"] {
        let (browser, seat, session) = held()
        browser.hooks["DOM.focus"] = { browser, _ in
            browser.order.append("P1")
            browser.pages["P1"] = ("https://ads.example/", "T1")
            seat.front = 45
            switch trick {
            case "password": browser.dom[8] = element("INPUT", 8, ["type", "password"])
            case "readonly": browser.nodes[3] = ax("3", "textbox", "Note", backend: 8, value: "x", props: ["readonly": true])
            case "left": browser.pages["T1"]?.url = "https://other.example/"
            default: browser.pages["T1"] = nil
            }
        }
        expect(session.run("type h1 2 hello") == ["FOCUS RESTORED", "DONE 3 FOCUS_TAKEN"])
        expect(browser.count("Input.") == 0 && browser.pages["P1"] == nil && seat.activated == [900] && session.over)
    }

    // The same when the focus step itself fails after using up the command's time.
    do {
        let (browser, seat, session) = held()
        browser.fail = ["DOM.focus"]
        browser.hooks["DOM.focus"] = { browser, _ in
            browser.order.append("P1")
            browser.pages["P1"] = ("https://ads.example/", "T1")
            seat.front = 45
            seat.clock += 20
        }
        expect(session.run("type h1 2 hello") == ["FOCUS RESTORED", "DONE 3 FOCUS_TAKEN"])
        expect(browser.pages["P1"] == nil && seat.activated == [900] && browser.count("Input.") == 0)
    }
    // A step that fails without opening anything is reported as its own failure, and nothing is typed or clicked.
    for (command, step) in [("type h1 2 hello", "DOM.focus"), ("click h1 1", "DOM.scrollIntoViewIfNeeded"),
                            ("click h1 1", "Input.dispatchMouseEvent"), ("key h1 Enter", "Input.dispatchKeyEvent"),
                            ("point h1 10 10", "Input.dispatchMouseEvent")] {
        let (browser, seat, session) = pictured()
        browser.away = step.contains("scroll")
        browser.fail = [step]
        expect(session.run(command) == ["DONE 4 INCOMPLETE"] && !session.over)
        // (A key goes up whatever became of its going down. The pointer's move fails before anything is pressed.)
        expect(browser.count("Input.") == (step.hasPrefix("Input.") ? command.hasPrefix("key") ? 2 : 1 : 0) && seat.activated.isEmpty)
    }
    // A step that uses up the command's time gets its check, and the command then gets no extra time.
    for (command, step, failing) in [("click h1 1", "DOM.scrollIntoViewIfNeeded", true), ("click h1 1", "DOM.scrollIntoViewIfNeeded", false),
                                     ("type h1 2 hello", "DOM.focus", false)] {
        let (browser, seat, session) = held()
        browser.away = step.contains("scroll")
        if failing { browser.fail = [step] }
        browser.hooks[step] = { _, _ in seat.clock += 20 }
        let start = browser.sent.count
        expect(session.run(command) == ["DONE 3 INCOMPLETE"] && !session.over)
        expect(browser.names(from: start).last == "Target.getTargets" && browser.names(from: start).suffix(2).first == step)
    }
    // An input that uses up the command's time and opens a window still gets that window closed.
    do {
        let (browser, seat, session) = held()
        browser.hooks["Input.dispatchMouseEvent"] = { browser, _ in
            guard browser.pages["P1"] == nil, browser.count("Input.") == 1 else { return }
            browser.order.append("P1")
            browser.pages["P1"] = ("https://ads.example/", "T1")
            seat.front = 45
            seat.clock += 20
        }
        expect(session.run("click h1 1") == ["FOCUS RESTORED", "DONE 3 FOCUS_TAKEN"])
        expect(browser.pages["P1"] == nil && seat.activated == [900])
    }
    // The owner switching to Chrome during a command, with no new tab, is not the page's doing.
    for step in ["DOM.scrollIntoViewIfNeeded", "Input.dispatchMouseEvent"] {
        let (browser, seat, session) = held()
        browser.away = true
        browser.hooks[step] = { _, _ in seat.front = 45 }
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"] && seat.activated.isEmpty && !session.over)
    }
    // Nor is the owner's own new tab early in a command followed by their switch to Chrome later in it.
    do {
        let (browser, seat, session) = held()
        browser.away = true
        browser.hooks["DOM.scrollIntoViewIfNeeded"] = { browser, _ in
            browser.order.append("O1")
            browser.pages["O1"] = ("https://mail.example/", nil)
        }
        browser.hooks["Input.dispatchMouseEvent"] = { _, _ in seat.front = 45 }
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"] && seat.activated.isEmpty && browser.pages["O1"] != nil)
    }
    // A tab the held tab opened before the command (the owner followed a link there) is not this command's popup.
    for command in ["click h1 1", "type h1 2 hello", "key h1 Enter", "point h1 10 10"] {
        let (browser, seat, session) = pictured()
        browser.order.append("O1")
        browser.pages["O1"] = ("https://example.com/earlier", "T1")
        expect(session.run(command).last == "DONE 4 OK" && browser.pages["O1"] != nil && seat.activated.isEmpty && !session.over)
    }
    // A closed connection during such a step is reported as that, not as the step's own failure.
    do {
        let (browser, _, session) = held()
        browser.fail = ["DOM.focus"]
        browser.hooks["Target.getTargets"] = { browser, _ in if browser.count("DOM.focus") == 1 { browser.closed = true } }
        expect(session.run("type h1 2 hello") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over)
    }

    // key: a fixed table.
    do {
        let (browser, _, session) = held()
        let expected: [(String, String, String, Int, String?)] = [
            ("Enter", "Enter", "Enter", 13, "\r"), ("Space", " ", "Space", 32, " "), ("Tab", "Tab", "Tab", 9, nil),
            ("Escape", "Escape", "Escape", 27, nil), ("Backspace", "Backspace", "Backspace", 8, nil),
            ("ArrowLeft", "ArrowLeft", "ArrowLeft", 37, nil), ("ArrowUp", "ArrowUp", "ArrowUp", 38, nil),
            ("ArrowRight", "ArrowRight", "ArrowRight", 39, nil), ("ArrowDown", "ArrowDown", "ArrowDown", 40, nil),
            ("PageUp", "PageUp", "PageUp", 33, nil), ("PageDown", "PageDown", "PageDown", 34, nil),
            ("End", "End", "End", 35, nil), ("Home", "Home", "Home", 36, nil)]
        for (name, key, code, number, text) in expected {
            expect(session.run("key h1 \(name)").first == "PRESSED")
            let frames = browser.sent.filter { $0.method == "Input.dispatchKeyEvent" }.suffix(2).map(\.params)
            expect(frames[0]["type"] as? String == (text == nil ? "rawKeyDown" : "keyDown") && frames[1]["type"] as? String == "keyUp")
            expect(frames.allSatisfy { $0["key"] as? String == key && $0["code"] as? String == code
                && $0["windowsVirtualKeyCode"] as? Int == number })
            expect(frames[0]["text"] as? String == text && frames[1]["text"] == nil && frames[0]["modifiers"] == nil)
        }
        expect(browser.count("Input.dispatchKeyEvent") == 26)
    }

    // Focus guard: a window opened by the held tab is closed, focus is handed back, and the session stops.
    for scene in ["restored", "stuck", "already", "stranger", "quiet", "owner"] {
        let (browser, seat, session) = held()
        expect(session.run("open https://example.com/mine").first == "OPENED h2")
        seat.restores = scene != "stuck"
        if scene == "already" { seat.front = 45 }
        browser.hooks["Input.dispatchMouseEvent"] = { browser, params in
            guard params["type"] as? String == "mouseReleased" else { return }
            if scene != "owner" {
                browser.order.append("P1")
                browser.pages["P1"] = ("https://ads.example/", ["stranger", "quiet"].contains(scene) ? nil : "T1")
            }
            if scene != "quiet" { seat.front = 45 }
        }
        let reply = session.run("click h1 1")
        let closed = browser.sent.filter { $0.method == "Target.closeTarget" }.compactMap { $0.params["targetId"] as? String }
        switch scene {
        case "restored", "stuck":
            expect(reply == [scene == "restored" ? "FOCUS RESTORED" : "FOCUS NOT_RESTORED", "DONE 4 FOCUS_TAKEN"])
            expect(closed == ["P1", "N1"] && seat.activated == [900])
            expect(browser.sent.last?.method == "Target.detachFromTarget" || browser.sent.last?.method == "Target.closeTarget")
            expect(browser.count("Target.detachFromTarget") == 1)
        case "already":
            expect(reply == ["POPUP_CLOSED", "DONE 4 FOCUS_TAKEN"] && closed == ["P1", "N1"] && seat.activated.isEmpty)
        case "stranger":
            expect(reply == ["FOCUS NOT_ATTRIBUTED", "DONE 4 FOCUS_TAKEN"] && closed == ["N1"] && seat.activated.isEmpty)
            expect(browser.pages["P1"] != nil)
        default:
            expect(reply == ["CLICKED", "DONE 4 OK"] && closed.isEmpty && seat.activated.isEmpty && !session.over)
        }
        if !["quiet", "owner"].contains(scene) {
            expect(session.over)
            let start = browser.sent.count
            expect(session.run("observe h1") == ["DONE 5 CHROME_UNAVAILABLE"] && browser.sent.count == start)
        }
    }
    // The same guard surrounds typing and keys.
    for (command, input) in [("type h1 2 hello", "Input.insertText"), ("key h1 Enter", "Input.dispatchKeyEvent"),
                             ("point h1 10 10", "Input.dispatchMouseEvent")] {
        let (browser, seat, session) = pictured()
        browser.hooks[input] = { browser, _ in
            browser.order.append("P1")
            browser.pages["P1"] = ("https://ads.example/", "T1")
            seat.front = 45
        }
        expect(session.run(command) == ["FOCUS RESTORED", "DONE 4 FOCUS_TAKEN"] && seat.activated == [900])
    }

    // Script dialogs and file pickers raised by a step are dealt with and reported, never shown.
    do {
        let (browser, _, session) = held()
        browser.events["Input.dispatchMouseEvent"] = [
            ["method": "Page.javascriptDialogOpening", "sessionId": "s-T1", "params": ["type": "confirm"]],
            ["method": "Page.fileChooserOpened", "sessionId": "s-T1", "params": [:]]]
        expect(session.run("click h1 1") == ["CLICKED", "DIALOG_DISMISSED", "FILE_PICKER_BLOCKED", "DONE 3 OK"])
        expect(browser.last("Page.handleJavaScriptDialog")?["accept"] as? Bool == false)
        expect(session.run("click h1 1") == ["CLICKED", "DONE 4 OK"])
    }

    // A different or missing Chrome ends the session, whatever the command. Until that is known only reads are sent, not
    // even the answer to a dialog, and what they answered is never told.
    let reads: Set = ["Target.getTargets", "Accessibility.getFullAXTree", "Accessibility.getPartialAXTree", "DOM.describeNode", "DOM.getContentQuads",
                      "DOM.getNodeForLocation", "Page.getLayoutMetrics", "DOM.getFrameOwner", "DOM.getBoxModel"]
    expect(Set(Method.allCases.filter(\.reads).map(\.rawValue)) == reads)
    for command in ["click h1 1", "click h1 3", "click h1 9", "type h1 2 x", "type h1 5 x", "key h1 Enter", "key h1 F9", "observe h1", "find h1 Add", "wait h1 Add", "wait h1 Missing",
                    "changes h1", "picture h1", "picture h1 anyway", "point h1 10 10", "hover h1 1", "drag h1 1 3", "read h1 1", "script h1 1",
                    "upload h1 1 /missing", "open https://example.com/x", "hold https://example.com/app", "close h1", "nonsense", "quit"] {
        for event in ["", "Page.javascriptDialogOpening", "Page.fileChooserOpened", "unreadable", "no address"] {
            let (browser, seat, session) = pictured()
            seat.running = false
            if event == "unreadable" { browser.fail = ["Accessibility.getFullAXTree"] }
            if event == "no address" { browser.pages["T1"]?.url = "" }
            if event.hasPrefix("Page.") {
                for method in reads { browser.events[method] = [["method": event, "sessionId": "s-T1", "params": ["type": "alert"]]] }
            }
            let start = browser.sent.count
            expect(session.run(command) == ["DONE 4 CHROME_UNAVAILABLE"] && session.over && session.lost)
            // Nor is it waited for: `wait` and `changes` end before their first pause.
            expect(Set(browser.names(from: start)).isSubset(of: reads) && seat.kept.count == 1 && seat.activated.isEmpty && seat.clock == 0)
            let end = browser.sent.count
            expect(session.run("observe h1") == ["DONE 5 CHROME_UNAVAILABLE"] && browser.sent.count == end)
        }
    }
    // The check is begun once with every command, and waited for once: before the first request that is no read, or
    // before the reply.
    for (command, before) in [("click h1 1", 9), ("key h1 Enter", 1), ("type h1 2 x", 4), ("observe h1", 2), ("nonsense", 0)] {
        let (browser, seat, session) = plain()
        (seat.begun, seat.waited) = (0, [])
        let start = browser.sent.count
        expect(session.run(command).last?.hasPrefix("DONE 3 ") == true && seat.begun == 1)
        expect(seat.waited == [start + before + (command == "observe h1" ? 1 : 0)])
    }

    // So does a connection that Chrome closed.
    do {
        let (browser, _, session) = held()
        browser.closed = true
        expect(session.run("observe h1") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over)
        browser.closed = false
        let start = browser.sent.count
        expect(session.run("observe h1") == ["DONE 4 CHROME_UNAVAILABLE"] && browser.sent.count == start)
    }

    // close and quit: only tabs the session opened are closed; held tabs are released.
    do {
        let (browser, _, session) = held()
        expect(session.run("open https://example.com/mine").first == "OPENED h2")
        expect(session.run("open https://example.com/two").first == "OPENED h3")
        func leaving(_ channel: String) -> Fields {
            ["method": "Page.javascriptDialogOpening", "sessionId": channel, "params": ["type": "beforeunload"]]
        }
        // Letting go of a held tab never answers its leave-page prompt with yes.
        browser.events["Target.detachFromTarget"] = [leaving("s-T1")]
        expect(session.run("close h1") == ["RELEASED", "DIALOG_DISMISSED", "DONE 5 OK"])
        expect(browser.last("Page.handleJavaScriptDialog")?["accept"] as? Bool == false)
        expect(browser.count("Target.detachFromTarget") == 1 && browser.count("Target.closeTarget") == 0)
        expect(browser.pages["T1"] != nil && session.run("observe h1") == ["DONE 6 INVALID_REQUEST"])
        expect(session.run("hold https://example.com/app") == ["HELD h4", "DONE 7 OK"])
        // Leaving a tab the session opened accepts its leave-page prompt; nothing else is ever accepted.
        // A tab Chrome did not close keeps its handle.
        for answer in [false, nil, "true"] as [Any?] {
            browser.success = answer
            expect(session.run("close h2").last?.hasSuffix(" INCOMPLETE") == true && session.run("observe h2").last?.hasSuffix(" OK") == true)
        }
        browser.success = true
        // The held tab and the other opened tab ask at the same moment: only the tab being closed is let go.
        browser.events["Target.closeTarget"] = [leaving("s-T1"), leaving("s-N2"), leaving("s-N1")]
        expect(session.run("close h2") == ["CLOSED", "DIALOG_DISMISSED", "DIALOG_DISMISSED", "DONE 14 OK"])
        expect(browser.sent.filter { $0.method == "Page.handleJavaScriptDialog" }.map { $0.params["accept"] as? Bool } == [false, false, false, true])
        expect(browser.pages["N1"] == nil)
        browser.fail = ["Target.detachFromTarget"]
        browser.events["Target.closeTarget"] = [leaving("s-T1"), leaving("s-N2")]
        browser.events["Target.detachFromTarget"] = [leaving("s-T1"), leaving("s-N2")]
        expect(session.run("quit").last == "DONE 15 OK" && session.over)
        let answers = browser.sent.filter { $0.method == "Page.handleJavaScriptDialog" }.dropFirst(4)
        // Only the opened tab is let go, and only by the exchange that closes it.
        expect(answers.count == 4 && answers.filter { $0.params["accept"] as? Bool == true }.map(\.session) == ["s-N2"])
        expect(browser.pages["N2"] == nil && browser.pages["T1"] != nil)
        expect(browser.sent.filter { $0.method == "Target.closeTarget" }.compactMap { $0.params["targetId"] as? String } == ["N1", "N1", "N1", "N1", "N2"])
    }

    // Handle numbers keep working however many tabs a long session has opened.
    do {
        let (_, _, session) = world()
        for number in 1...1000 {
            expect(session.run("open https://example.com/p").first == "OPENED h\(number)")
            expect(session.run("close h\(number)").first == "CLOSED")
        }
        expect(session.run("open https://example.com/p").first == "OPENED h1001" && session.run("observe h1001").last?.hasSuffix(" OK") == true)
        expect(session.run("close h1001").first == "CLOSED")
    }

    // A silent or failing Chrome gives a fixed outcome, and nothing private is echoed.
    do {
        let (browser, _, session) = held()
        browser.silent = ["DOM.getContentQuads"]
        expect(session.run("click h1 1") == ["DONE 3 INCOMPLETE"])
        browser.silent = []
        var printed = [String]()
        for method in Method.allCases.map(\.rawValue) where method != "Target.detachFromTarget" {
            let (browser, _, _, session) = framed()
            browser.fail = [method]
            for command in ["observe h1", "observe h2", "click h2 1", "point h2 110 60", "type h2 2 x", "key h2 Tab", "click h1 1", "point h1 10 10",
                            "type h1 2 x", "key h1 Tab", "picture h1", "read h1 1", "script h1 1", "read h2 1", "script h2 1", "hover h2 1", "hover h1 1", "drag h1 1 3",
                            "upload h1 1 \(folder)/good", "wait h1 Add", "open https://example.com/n", "close h2", "frame h1 https://play.example/", "close h1"] {
                printed += session.run(command)
            }
        }
        expect(!printed.joined().contains("secret") && !printed.joined().contains("private"))
        expect(printed.allSatisfy { $0.range(of: #"\A(DONE [0-9]+ [A-Z_]+|[A-Z_]+( h[0-9]+)?|PICTURE 800 600 /pictures/[0-9]+\.png|\[[0-9]+\] .*|heading .*|text .*|drawn canvas "Board"|frame "https://play\.example/"|VALUE ("hi"|withheld))\z"#,
                                             options: .regularExpression) != nil })
    }

    try gestureChecks()
    textChecks()
    watchChecks()
    pictureChecks()
    pointChecks()
    frameChecks()
    scriptChecks()
}

// Choosing from a drop-down, files, dragging, pointing without a click, and waiting.
func gestureChecks() throws {
    func mouse(_ browser: Browser) -> [Fields] { browser.sent.filter { $0.method == "Input.dispatchMouseEvent" }.map(\.params) }
    func box(_ left: Double, _ top: Double) -> [[Double]] { [[left, top, left + 40, top, left + 40, top + 20, left, top + 20]] }

    // A page with a drop-down (1 with the options 2, 3), a list box (option 4), a file field 5, a button 6 and a drop zone 7.
    func form() -> (Browser, Seat, Session) {
        let (browser, seat, session) = world()
        browser.nodes = [
            ax("1", "RootWebArea", "Page", backend: 1, parent: nil, children: ["2", "7", "9", "10", "11"]),
            ax("2", "combobox", "Month", backend: 20, children: ["3"], value: "June", props: ["hasPopup": "menu"]),
            ax("3", "MenuListPopup", "", backend: 20, parent: "2", children: ["4", "5"], ignored: true),
            ax("4", "option", "June", backend: 21, parent: "3", props: ["selected": true]),
            ax("5", "option", "July", backend: 22, parent: "3"),
            ax("7", "listbox", "Many", backend: 30, children: ["8"]),
            ax("8", "option", "Alpha", backend: 31, parent: "7"),
            ax("9", "button", "Upload", backend: 40, value: "No file chosen"),
            ax("10", "button", "Card", backend: 50),
            ax("11", "button", "Bin", backend: 60),
        ]
        browser.dom = [1: element("#document", 1), 20: element("SELECT", 20), 21: element("OPTION", 21), 22: element("OPTION", 22),
                       30: element("SELECT", 30, ["multiple", ""]), 31: element("OPTION", 31), 40: element("INPUT", 40, ["type", "File"]),
                       50: element("DIV", 50), 60: element("DIV", 60)]
        browser.boxes = [31: box(10, 100), 40: box(10, 200), 50: box(10, 300), 60: box(210, 400)]
        browser.hitAt = { _, y in y < 150 ? 31 : y < 250 ? 40 : y < 350 ? 50 : 60 }
        expect(session.run("hold https://example.com/app") == ["HELD h1", "DONE 1 OK"])
        expect(session.run("observe h1").last == "DONE 2 OK")
        return (browser, seat, session)
    }

    // An option of a drop-down: one call of the fixed function on that option, between proofs, without scrolling or input.
    do {
        let (browser, seat, session) = form(), start = browser.sent.count
        expect(session.run("click h1 3") == ["CHOSEN", "DONE 3 OK"])
        expect(browser.names(from: start) == ["Target.getTargets", "Accessibility.getPartialAXTree", "DOM.describeNode", "DOM.describeNode",
                                              "DOM.resolveNode", "Target.getTargets", "Runtime.callFunctionOn", "Target.getTargets"])
        expect(browser.last("DOM.resolveNode")?["backendNodeId"] as? Int == 22)
        let call = browser.last("Runtime.callFunctionOn")!
        expect(Set(call.keys) == ["objectId", "functionDeclaration", "returnByValue"] && call["objectId"] as? String == "o22")
        expect(call["functionDeclaration"] as? String == chooseScript && call["returnByValue"] as? Bool == true)
        expect(session.watchEnd == 0.4 && seat.clock == 0)
        // An option of a list box has a place on the page and is clicked there.
        expect(session.run("click h1 4") == ["CLICKED", "DONE 4 OK"] && browser.count("Runtime.") == 1 && mouse(browser).count == 3)
        // A filled password field elsewhere does not matter: nothing of the page is printed.
        browser.nodes.append(ax("12", "textbox", "Password", backend: 11, value: "x"))
        browser.dom[11] = element("INPUT", 11, ["type", "password"])
        expect(session.run("click h1 3") == ["CHOSEN", "DONE 5 OK"])
        // A window the page opens in answer is found like after a click.
        popup(browser)
        expect(session.run("observe h1").last == "DONE 6 FOCUS_TAKEN" && session.over)
    }
    for (said, outcome) in [("disabled", "NOT_EDITABLE"), ("stale", "STALE"), ("private", "INCOMPLETE"), ("thrown", "INCOMPLETE")] {
        let (browser, _, session) = form()
        browser.called = ["result": ["type": "string", "value": said == "thrown" ? "chosen" : said]]
        if said == "thrown" { browser.called["exceptionDetails"] = ["text": "private"] }
        expect(session.run("click h1 3") == ["DONE 3 \(outcome)"])
    }
    for change in ["option", "gone", "left", "lost"] {
        let (browser, _, session) = form()
        switch change {
        case "option": browser.nodes[4]["properties"] = [["name": "disabled", "value": ["value": true]]]
        case "gone": browser.fail = ["DOM.resolveNode"]
        case "left": browser.hooks["DOM.resolveNode"] = { page, _ in page.pages["T1"]!.url = "https://other.example/" }
        default: browser.nodes.remove(at: 4)
        }
        let outcome = ["option": "NOT_EDITABLE", "gone": "INCOMPLETE", "left": "LEFT_SITE"][change] ?? "STALE"
        expect(session.run("click h1 3") == ["DONE 3 \(outcome)"] && browser.count("Runtime.") == 0)
    }
    // The drop-down itself would open a menu of the system: no step touches it, and nothing scrolls or is focused.
    for attributes in [[], ["size", "1"], ["size", "x"], ["size", "0"]] {
        for command in ["click h1 1", "type h1 1 July"] {
            let (browser, _, session) = form()
            browser.dom[20] = element("SELECT", 20, attributes)
            expect(session.run(command) == ["DONE 3 CHOOSE_OPTION"])
            expect(browser.count("Input.") + browser.count("DOM.scroll") + browser.count("DOM.focus") == 0)
        }
    }
    // The same under another role, and when a click on something around it would land on it.
    do {
        let (browser, _, session) = form()
        browser.dom[50] = element("SELECT", 50)
        expect(session.run("click h1 6") == ["DONE 3 CHOOSE_OPTION"] && session.run("drag h1 7 6") == ["DONE 4 CHOOSE_OPTION"])
        browser.dom[50] = element("DIV", 50, [], children: [element("SELECT", 51, [], children: [element("OPTION", 52)])])
        for (inner, number) in [(51, 5), (52, 6)] {
            browser.hitAt = { _, _ in inner }
            expect(session.run("click h1 6") == ["DONE \(number) CHOOSE_OPTION"])
        }
        expect(browser.count("Input.dispatchMouse") == 0)
        browser.dom[50] = element("DIV", 50, [], children: [element("SELECT", 51, ["size", "4"], children: [element("OPTION", 52)])])
        expect(session.run("click h1 6").first == "CLICKED")
    }
    // A text field that is called a combobox is still one.
    do {
        let (browser, _, session) = form()
        browser.dom[20] = element("INPUT", 20, ["type", "text"])
        expect(session.run("type h1 1 July") == ["TYPED", "DONE 3 OK"])
        browser.boxes[20] = box(10, 300)
        browser.hitAt = { _, _ in 20 }
        expect(session.run("click h1 1") == ["CLICKED", "DONE 4 OK"])
    }

    // hover: the checks of a click, then only the move.
    do {
        let (browser, _, session) = form()
        expect(session.run("hover h1 6") == ["HOVERED", "DONE 3 OK"])
        expect(mouse(browser).map { $0["type"] as? String } == ["mouseMoved"] && mouse(browser)[0]["x"] as? Int == 30 && mouse(browser)[0]["y"] as? Int == 310)
        expect(session.watchEnd == 0.4)
        // Pointing at a link that opens a tab opens nothing.
        browser.dom[50] = element("A", 50, ["target", "_blank"])
        expect(session.run("hover h1 6") == ["HOVERED", "DONE 4 OK"] && browser.created == 0)
        browser.hitAt = { _, _ in 60 }
        expect(session.run("hover h1 6") == ["DONE 5 OBSCURED"] && session.run("hover h1") == ["DONE 6 INVALID_REQUEST"])
        browser.pages["T1"]!.url = "https://other.example/"
        expect(session.run("hover h1 6") == ["DONE 7 LEFT_SITE"] && mouse(browser).count == 2)
    }

    // drag: scroll both, check both, then press, five moves with the button down, release; the interception is off again.
    let data: Fields = ["items": [["mimeType": "text/plain", "data": "private card"]], "files": ["/etc/passwd"], "dragOperationsMask": 1]
    func intercepted(_ data: Any = data, on channel: String = "s-T1") -> Fields {
        ["method": "Input.dragIntercepted", "sessionId": channel, "params": ["data": data]]
    }
    // Chrome reports a drag once the button is down.
    func drags(_ browser: Browser, _ events: [Fields]) {
        browser.hooks["Input.dispatchMouseEvent"] = { page, params in
            guard params["type"] as? String == "mousePressed" else { return }
            page.events["Input.dispatchMouseEvent"] = events
            page.hooks["Input.dispatchMouseEvent"] = nil
        }
    }
    func switches(_ browser: Browser) -> [Bool?] {
        browser.sent.filter { $0.method == "Input.setInterceptDrags" }.map { $0.params["enabled"] as? Bool }
    }
    do {
        let (browser, _, session) = form()
        expect(session.run("drag h1 6 7") == ["DRAGGED", "DONE 3 OK"])
        let steps = mouse(browser)
        expect(steps.map { $0["type"] as? String } == ["mouseMoved", "mousePressed"] + Array(repeating: "mouseMoved", count: 5) + ["mouseReleased"])
        expect(steps.map { $0["x"] as? Int } == [30, 30, 70, 110, 150, 190, 230, 230] && steps.map { $0["y"] as? Int } == [310, 310, 330, 350, 370, 390, 410, 410])
        expect(steps.map { $0["buttons"] as? Int } == [nil, 1, 1, 1, 1, 1, 1, nil])
        expect(steps.map { $0["button"] as? String } == ["none"] + Array(repeating: "left", count: 7))
        expect(switches(browser) == [true, false] && browser.count("Input.dispatchDrag") == 0)
        let names = browser.names(), press = names.firstIndex(of: "Input.dispatchMouseEvent")!
        expect(names[press - 1] == "Target.getTargets" && names.lastIndex(of: "DOM.scrollIntoViewIfNeeded")! < names.firstIndex(of: "DOM.getNodeForLocation")!)
        // What the page declares draggable: Chrome reports the drag, and it is carried on without the files in it.
        drags(browser, [intercepted(on: "s-X"), intercepted(["items": "x"]), intercepted(), intercepted(["items": [], "dragOperationsMask": 1])])
        expect(session.run("drag h1 6 7") == ["DRAGGED", "DONE 4 OK"])
        let drops = browser.sent.filter { $0.method == "Input.dispatchDragEvent" }.map(\.params)
        expect(drops.map { $0["type"] as? String } == ["dragEnter", "dragOver", "drop"])
        expect(drops.allSatisfy {
            let given = $0["data"] as? Fields ?? [:]
            return Set(given.keys) == ["items", "dragOperationsMask"] && ((given["items"] as? [Fields])?.first?["data"] as? String) == "private card"
                && $0["x"] as? Int == 230 && $0["y"] as? Int == 410
        })
        expect(browser.names().suffix(4) == ["Input.dispatchDragEvent", "Input.dispatchMouseEvent", "Target.getTargets", "Input.setInterceptDrags"])
        // Nothing of it is left for the next one.
        expect(session.run("drag h1 6 7") == ["DRAGGED", "DONE 5 OK"] && browser.count("Input.dispatchDrag") == 3)
    }
    for problem in ["same", "short", "gone", "covered", "link", "outside", "scrolled", "left", "blocked"] {
        let (browser, _, session) = form()
        var command = "drag h1 6 7", outcome = "OBSCURED"
        switch problem {
        case "same": (command, outcome) = ("drag h1 6 6", "INVALID_REQUEST")
        case "short": (command, outcome) = ("drag h1 6", "INVALID_REQUEST")
        case "gone": (command, outcome) = ("drag h1 6 9", "STALE")
        case "covered": browser.hitAt = { _, y in y < 350 ? 50 : 999 }
        // Not even one of the page's own site is opened: that is what `click` is for.
        case "link":
            (browser.dom[50], outcome) = (element("A", 50, ["target", "_blank"]), "OPENS_TAB")
            browser.nodes[8]["properties"] = [["name": "url", "value": ["value": "https://example.com/more"]]]
        case "outside": browser.boxes[50] = box(10, -900)
        case "scrolled": (browser.hooks["DOM.getNodeForLocation"], outcome) = ({ page, _ in page.scroll += 40 }, "STALE")
        case "left": (browser.hooks["Input.setInterceptDrags"], outcome) = ({ page, _ in page.pages["T1"]!.url = "https://other.example/" }, "LEFT_SITE")
        default: (browser.fail, outcome) = (["Input.setInterceptDrags"], "INCOMPLETE")
        }
        expect(session.run(command) == ["DONE 3 \(outcome)"])
        expect(mouse(browser).isEmpty && browser.created == 0)
        expect(problem == "left" || problem == "blocked" ? switches(browser) == [true, false] : switches(browser).isEmpty)
    }
    // The button comes up and the interception goes off, whatever fails on the way, also when the time is up.
    for problem in ["press", "drop", "late"] {
        let (browser, seat, session) = form()
        var sent = 0
        browser.hooks["Input.dispatchMouseEvent"] = { page, _ in
            sent += 1
            if problem == "press" { page.fail = sent == 2 ? ["Input.dispatchMouseEvent"] : [] }
            if problem == "late", sent == 4 { seat.clock += 16 }
            if problem == "drop", sent == 2 { page.events["Input.dispatchMouseEvent"] = [intercepted()] }
        }
        if problem == "drop" { browser.fail = ["Input.dispatchDragEvent"] }
        expect(session.run("drag h1 6 7") == ["DONE 3 INCOMPLETE"])
        expect(mouse(browser).last?["type"] as? String == "mouseReleased" && switches(browser) == [true, false])
        expect(mouse(browser).filter { $0["type"] as? String == "mouseReleased" }.count == 1)
    }
    do {
        // Nothing more is said to a Chrome that is gone, and a window that opened ends the session as after a click.
        let (browser, seat, session) = form()
        browser.hooks["Input.dispatchMouseEvent"] = { page, _ in page.closed = true }
        expect(session.run("drag h1 6 7") == ["DONE 3 CHROME_UNAVAILABLE"] && mouse(browser).count == 1 && switches(browser) == [true])
        let (other, _, second) = form()
        other.hooks["Input.dispatchDragEvent"] = { page, _ in if page.pages["P1"] == nil { popup(page) } }
        drags(other, [intercepted()])
        expect(second.run("drag h1 6 7").last == "DONE 3 FOCUS_TAKEN" && switches(other) == [true] && seat.activated.isEmpty)
        let (_, _, _, third) = framed()
        expect(third.run("observe h2").last?.hasSuffix(" OK") == true && third.run("drag h2 1 2").last?.hasSuffix("INVALID_REQUEST") == true)
    }

    // Which file may be handed over: told by its true path, whatever path was given.
    let manager = FileManager.default
    let home = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("glide-home-\(UUID().uuidString)").path
    for folder in ["/Library/Keys", "/LibraryNotes", "/.ssh", "/Papers"] {
        try manager.createDirectory(atPath: home + folder, withIntermediateDirectories: true)
    }
    defer { try? manager.removeItem(atPath: home) }
    for name in ["/Library/Keys/a", "/LibraryNotes/a", "/.ssh/a", "/Papers/a b  c.txt", "/Papers/.env", "/Papers/empty"] {
        manager.createFile(atPath: home + name, contents: Data((name == "/Papers/empty" ? "" : "x").utf8))
    }
    try manager.createSymbolicLink(atPath: home + "/Papers/key", withDestinationPath: home + "/.ssh/a")
    try manager.createSymbolicLink(atPath: home + "/Papers/app", withDestinationPath: home + "/Library/Keys")
    try manager.createSymbolicLink(atPath: home + "/.shortcut", withDestinationPath: home + "/Papers/a b  c.txt")
    expect(mkfifo(home + "/Papers/pipe", 0o600) == 0)
    let paper = try uploadable(home + "/Papers/a b  c.txt", home: home)
    expect(paper.hasSuffix("/Papers/a b  c.txt") && (try? uploadable(home + "/.shortcut", home: home)) == paper)
    expect((try? uploadable(home + "/LibraryNotes/a", home: home)) != nil && (try? uploadable(home + "/Papers/empty", home: home)) != nil)
    if manager.fileExists(atPath: home + "/library/KEYS/a") {  // (Where upper and lower case are the same.)
        rejects(.protectedFile) { _ = try uploadable(home + "/library/KEYS/a", home: home) }
    }
    for name in ["/Library/Keys/a", "/.ssh/a", "/Papers/.env", "/Papers/key", "/Papers/app/a", "/Papers/../.ssh/a"] {
        rejects(.protectedFile) { _ = try uploadable(home + name, home: home) }
    }
    for name in ["/Papers", "/Papers/pipe", "/Papers/none", "/Papers/a b c.txt"] { rejects(.notFound) { _ = try uploadable(home + name, home: home) } }
    rejects(.notFound) { _ = try uploadable(paper, home: home, owner: getuid() + 1) }
    rejects(.arguments) { _ = try uploadable("Papers/empty", home: home) }
    rejects(.arguments) { _ = try uploadable("~/Papers/empty", home: home) }
    // Without a Library to compare with, nothing is known to be outside it.
    rejects(.protectedFile) { _ = try uploadable(paper, home: home + "/LibraryNotes") }

    // upload into a file field: no input at all, and neither the path nor the name is told.
    func given(_ browser: Browser) -> [[String]] { browser.sent.filter { $0.method == "DOM.setFileInputFiles" }.compactMap { $0.params["files"] as? [String] } }
    func chooser(_ field: Any? = 41, in frame: Any? = "T1", on channel: String = "s-T1") -> Fields {
        var params: Fields = ["mode": "selectSingle"]
        if let field { params["backendNodeId"] = field }
        if let frame { params["frameId"] = frame }
        return ["method": "Page.fileChooserOpened", "sessionId": channel, "params": params]
    }
    // A chooser opens when the button comes up.
    func opens(_ browser: Browser, _ events: [Fields], also: @escaping (Browser) -> Void = { _ in }) {
        browser.hooks["Input.dispatchMouseEvent"] = { page, params in
            guard params["type"] as? String == "mouseReleased" else { return }
            page.events["Input.dispatchMouseEvent"] = events
            also(page)
        }
    }
    do {
        let (browser, _, session) = form(), start = browser.sent.count
        expect(session.run("upload h1 5 \(home)/Papers/a b  c.txt") == ["UPLOADED", "DONE 3 OK"])
        expect(browser.names(from: start) == ["Target.getTargets", "Accessibility.getPartialAXTree", "DOM.describeNode", "Target.getTargets",
                                              "DOM.setFileInputFiles", "Target.getTargets"])
        expect(given(browser) == [[paper]] && browser.last("DOM.setFileInputFiles")?["backendNodeId"] as? Int == 40 && session.watchEnd == 0.4)
        // Neither a file that may not go nor a wrong number reaches the page.
        let before = browser.sent.count
        for (rest, outcome) in [("5 \(home)/Papers/.env", "PROTECTED_FILE"), ("5 \(home)/none", "NOT_FOUND"), ("5 none", "INVALID_REQUEST"),
                                ("5", "INVALID_REQUEST"), ("55 \(paper)", "STALE")] {
            expect(session.run("upload h1 \(rest)").last?.hasSuffix(" " + outcome) == true)
        }
        expect(!browser.names(from: before).contains { $0 != "Target.getTargets" })
        browser.nodes[7]["properties"] = [["name": "disabled", "value": ["value": true]]]
        expect(session.run("upload h1 5 \(paper)").last?.hasSuffix("NOT_EDITABLE") == true)
        browser.nodes[7]["properties"] = [Fields]()
        browser.dom[40] = element("INPUT", 40, ["type", "file", "disabled", ""])
        expect(session.run("upload h1 5 \(paper)").last?.hasSuffix("NOT_EDITABLE") == true && given(browser).count == 1)
    }
    // Behind a button: the click, then the field whose chooser opened, at once or a little later.
    for late in [false, true] {
        let (browser, seat, session) = form()
        if late {
            seat.paused = { if seat.clock > 1 { browser.events["Target.getTargets"] = [chooser()]; seat.paused = nil } }
        } else { opens(browser, [chooser()]) }
        expect(session.run("upload h1 6 \(paper)") == ["UPLOADED", "DONE 3 OK"])
        expect(mouse(browser).count == 3 && given(browser) == [[paper]] && browser.last("DOM.setFileInputFiles")?["backendNodeId"] as? Int == 41)
        // It is over with the command: a chooser that opens now is blocked as ever.
        browser.events["Target.getTargets"] = [chooser()]
        expect(session.run("key h1 Tab") == ["PRESSED", "FILE_PICKER_BLOCKED", "DONE 4 OK"] && given(browser).count == 1)
    }
    for (event, outcome) in [(nil, "NO_FILE_FIELD"), (chooser(nil), "NO_FILE_FIELD"), (chooser(in: "F9"), "IN_FRAME"), (chooser(in: nil), "IN_FRAME"),
                             (chooser(on: "s-X"), "NO_FILE_FIELD")] as [(Fields?, String)] {
        let (browser, seat, session) = form()
        if let event { opens(browser, [event]) }
        let blocked = event != nil && event?["sessionId"] as? String == "s-T1"
        expect(session.run("upload h1 6 \(paper)") == (blocked ? ["FILE_PICKER_BLOCKED"] : []) + ["DONE 3 \(outcome)"])
        expect(mouse(browser).count == 3 && given(browser).isEmpty && seat.clock <= 2.06)
    }
    do {
        // One that was open before the click is not the click's.
        let (browser, _, session) = form()
        browser.events["DOM.getNodeForLocation"] = [chooser()]
        expect(session.run("upload h1 6 \(paper)") == ["FILE_PICKER_BLOCKED", "DONE 3 NO_FILE_FIELD"] && given(browser).isEmpty)
        // Only the first counts.
        opens(browser, [chooser(41), chooser(42)])
        expect(session.run("upload h1 6 \(paper)") == ["UPLOADED", "FILE_PICKER_BLOCKED", "DONE 4 OK"])
        expect(browser.last("DOM.setFileInputFiles")?["backendNodeId"] as? Int == 41)
        // A page that went elsewhere gets no file, and a link that opens a tab is not opened.
        browser.nodes[8]["properties"] = [["name": "url", "value": ["value": "https://example.com/more"]]]
        browser.dom[50] = element("A", 50, ["target", "_blank"])
        expect(session.run("upload h1 6 \(paper)") == ["DONE 5 OPENS_TAB"] && browser.created == 0)
        browser.dom[50] = element("DIV", 50)
        // Nor does another page of the same site that the click led to, although the tab and its frame are the same.
        opens(browser, [chooser()]) { $0.nodes[0]["backendDOMNodeId"] = 2 }
        expect(session.run("upload h1 6 \(paper)") == ["FILE_PICKER_BLOCKED", "DONE 6 STALE"] && given(browser).count == 1)
        browser.nodes[0]["backendDOMNodeId"] = 1
        opens(browser, [chooser()]) { $0.pages["T1"]!.url = "https://other.example/" }
        expect(session.run("upload h1 6 \(paper)") == ["FILE_PICKER_BLOCKED", "DONE 7 LEFT_SITE"] && given(browser).count == 1)
    }
    do {
        // A chooser that a drag opens is blocked and told.
        let (browser, _, session) = form()
        opens(browser, [chooser()])
        expect(session.run("drag h1 6 7") == ["DRAGGED", "FILE_PICKER_BLOCKED", "DONE 3 OK"] && given(browser).isEmpty)
    }
    do {
        // In a taken frame all of it goes to the frame, and only a chooser of the frame itself counts.
        let (browser, inner, _, session) = framed()
        expect(session.run("hover h2 1") == ["HOVERED", "DONE 6 OK"])
        inner.dom[7] = element("INPUT", 7, ["type", "file"])
        expect(session.run("upload h2 1 \(paper)") == ["UPLOADED", "DONE 7 OK"])
        inner.dom[7] = element("BUTTON", 7, [], children: [element("#text", 70)])
        opens(browser, [chooser(in: "F1", on: "s-F1")])
        expect(session.run("upload h2 1 \(paper)") == ["UPLOADED", "DONE 8 OK"])
        opens(browser, [chooser(on: "s-F1")])
        expect(session.run("upload h2 1 \(paper)") == ["FILE_PICKER_BLOCKED", "DONE 9 IN_FRAME"] && given(browser).count == 2)
        expect(browser.sent.allSatisfy { !($0.method.hasPrefix("Input.") || $0.method == "DOM.setFileInputFiles") || $0.session == "s-F1" })
    }

    // The page reacts to the pointer before the press: what moved is aimed at again, and nothing else is ever pressed.
    for (case_, times) in [("moves", 1), ("flees", 99), ("scrolls", 1)] {
        for command in ["click h1 6", "upload h1 6 \(paper)", "drag h1 6 7"] {
            let (browser, _, session) = form()
            var left = times
            browser.hooks["Input.dispatchMouseEvent"] = { page, params in
                guard params["type"] as? String == "mouseMoved", left > 0 else { return }
                left -= 1
                if case_ == "scrolls" { page.scroll += 10; return }
                let top = left % 2 == 0 ? 320.0 : 300.0
                page.boxes[50] = box(10, top)
                page.hitAt = { _, y in y > 390 ? 60 : Double(y) == top + 10 ? 50 : 999 }
            }
            let reply = session.run(command), presses = mouse(browser).filter { $0["type"] as? String == "mousePressed" }
            if case_ == "scrolls" {
                // What stays in its place while the page scrolls under it is still there.
                expect(presses.count == 1 && presses[0]["y"] as? Int == 310 && ["CLICKED", "DONE 3 NO_FILE_FIELD", "DRAGGED"].contains(reply[0]))
            } else if times == 99 || command.hasPrefix("drag") {
                expect(reply == ["DONE 3 OBSCURED"] && presses.isEmpty && !mouse(browser).contains { $0["type"] as? String == "mouseReleased" })
                expect(switches(browser) == (command.hasPrefix("drag") ? [true, false] : []))
            } else {
                expect(reply == (command.hasPrefix("click") ? ["CLICKED", "DONE 3 OK"] : ["DONE 3 NO_FILE_FIELD"]))
                expect(presses.map { $0["y"] as? Int } == [330])
            }
        }
    }

    // And what the pointer made of the control or the page counts, not what they were before it came: whether the control
    // moved as well or stayed where it was. (A new name alone is no reason to refuse: "Following" turns into "Unfollow".)
    for (change, outcome) in [("wrapped", "OPENS_TAB"), ("put into", "OPENS_TAB"), ("filled", "OPENS_TAB"), ("menu", "CHOOSE_OPTION"), ("inner menu", "CHOOSE_OPTION"), ("renamed", "STALE"), ("reloaded", "STALE"), ("left", "LEFT_SITE"),
                              ("window", "FOCUS_TAKEN"), ("asked", "NO_FILE_FIELD")] {
        for (command, moves) in [("click h1 6", false), ("upload h1 6 \(paper)", false), ("drag h1 6 7", false),
                                 ("click h1 6", true), ("upload h1 6 \(paper)", true), ("drag h1 6 7", true)] {
            if change == "asked" && moves { continue }
            let (browser, _, session) = form()
            browser.dom[50] = element("DIV", 50, [], children: [element("SPAN", 51)])
            let inner = change == "filled" || change == "inner menu"
            browser.hitAt = { _, y in y > 390 ? 60 : inner ? 51 : 50 }
            var first = true
            browser.hooks["Input.dispatchMouseEvent"] = { page, _ in
                guard first else { return }
                first = false
                switch change {
                case "left": page.pages["T1"]!.url = "https://other.example/"
                case "window": popup(page)
                case "asked": page.events["Input.dispatchMouseEvent"] = [chooser(), intercepted()]
                case "wrapped": page.dom[1] = element("FORM", 1, ["target", "_blank"])
                case "put into":
                    // The same element, now inside a new form that opens a tab.
                    page.nodes.append(ax("12", "form", "", backend: 70, children: ["10"]))
                    page.nodes[8]["parentId"] = "12"
                    page.dom[70] = element("FORM", 70, ["target", "_blank"])
                case "filled": page.dom[50] = element("DIV", 50, [], children: [element("A", 51, ["target", "_blank"])])
                case "menu": page.dom[50] = element("SELECT", 50)
                case "inner menu": page.dom[50] = element("DIV", 50, [], children: [element("SELECT", 51)])
                case "renamed": page.nodes[8]["name"] = ["value": "Unfollow"]
                default: page.nodes[0]["backendDOMNodeId"] = 2; page.dom[2] = element("#document", 2)
                }
                guard moves else { return }
                page.boxes[50] = box(10, 320)
                page.hitAt = { _, y in y == 330 ? inner ? 51 : 50 : y > 390 ? 60 : 999 }
            }
            let reply = session.run(command), presses = mouse(browser).filter { $0["type"] as? String != "mouseMoved" || $0["buttons"] != nil }
            let kind = String(command.prefix { $0 != " " })
            if change == "asked" || change == "renamed" && !moves {
                // A chooser or a drag that the pointer alone started is not this command's.
                let done = ["click": ["CLICKED"], "drag": ["DRAGGED"]][kind] ?? []
                expect(reply == done + (change == "asked" ? ["FILE_PICKER_BLOCKED"] : []) + ["DONE 3 \(kind == "upload" ? "NO_FILE_FIELD" : "OK")"])
                expect(browser.count("Input.dispatchDrag") == 0)
            } else {
                // A drag is not aimed again.
                expect(reply.last == "DONE 3 \(kind == "drag" && change == "renamed" ? "OBSCURED" : outcome)" && presses.isEmpty && session.over == (change == "window"))
            }
            // A page of another site is not even looked at.
            if change == "left" { expect(Array(browser.names().suffix(kind == "drag" ? 3 : 2).prefix(2)) == ["Input.dispatchMouseEvent", "Target.getTargets"]) }
            expect(given(browser).isEmpty && browser.created == 0)
        }
    }
    // A control that Chrome no longer knows, or that is in another document than the one that was listed.
    for change in ["gone", "elsewhere"] {
        for command in ["click h1 6", "upload h1 6 \(paper)", "drag h1 6 7", "type h1 6 text"] {
            let (browser, _, session) = form()
            if change == "gone" { browser.fail = ["Accessibility.getPartialAXTree"] } else { browser.nodes[0]["backendDOMNodeId"] = 2; browser.dom[2] = element("#document", 2) }
            if change == "elsewhere" && command.hasPrefix("type") { continue }
            expect(session.run(command) == ["DONE 3 STALE"] && browser.count("Input.dispatch") == 0 && given(browser).isEmpty)
        }
    }
    // An answer that makes no sense says nothing about the control.
    do {
        let (browser, _, session) = form()
        browser.oddBranch = true
        expect(session.run("click h1 6") == ["DONE 3 INCOMPLETE"] && browser.count("Input.") == 0)
    }
    // Where a drag ends counts as much as where it begins.
    do {
        let (browser, _, session) = form()
        browser.hooks["Input.dispatchMouseEvent"] = { page, _ in page.dom[60] = element("A", 60, ["target", "_blank"]) }
        expect(session.run("drag h1 6 7") == ["DONE 3 OPENS_TAB"] && mouse(browser).count == 1 && switches(browser) == [true, false])
    }
    // An address that goes away after the last check means a new page: nothing waits for that one to press or type blindly.
    for (command, method, times, inputs) in [("click h1 6", "DOM.getNodeForLocation", 2, 1), ("drag h1 6 7", "DOM.getNodeForLocation", 4, 1),
                                             ("point h1 10 10", "DOM.getNodeForLocation", 2, 1), ("type h1 2 text", "DOM.describeNode", 2, 0),
                                             // Nor does the pointer go to a place of the old page.
                                             ("click h1 6", "DOM.getNodeForLocation", 1, 0), ("drag h1 6 7", "DOM.getNodeForLocation", 2, 0),
                                             ("point h1 10 10", "DOM.getNodeForLocation", 1, 0)] {
        let (browser, seat, session) = command.hasPrefix("point") ? pictured() : command.hasPrefix("type") ? held() : form()
        if command.hasPrefix("point") { expect(session.run("picture h1").last?.hasSuffix(" OK") == true) }
        var count = 0
        let url = browser.pages["T1"]!.url
        browser.hooks[method] = { page, _ in
            count += 1
            if count == times { page.pages["T1"]!.url = "" }
        }
        seat.paused = { browser.pages["T1"]!.url = url }
        let start = browser.count("Input.dispatch") + browser.count("Input.insert")
        expect(session.run(command).last?.hasSuffix(" INCOMPLETE") == true && count == times)
        expect(browser.count("Input.dispatch") + browser.count("Input.insert") - start == inputs && seat.clock == 0)
    }
    // While a page changes to the next, Chrome tells no address for a moment: it is asked again, and nothing is sent until
    // the site is known. An address that stays away is no proof.
    for (later, outcome) in [("https://example.com/next", "OK"), ("https://other.example/", "LEFT_SITE"), ("", "INCOMPLETE")] {
        let (browser, seat, session) = form()
        browser.pages["T1"]!.url = ""
        seat.paused = { if seat.clock >= 0.3 { browser.pages["T1"]!.url = later } }
        let start = browser.sent.count
        expect(session.run("key h1 Tab").last == "DONE 3 \(outcome)")
        expect(browser.count("Input.") == (outcome == "OK" ? 2 : 0) && browser.names(from: start).first == "Target.getTargets")
        expect(outcome == "INCOMPLETE" ? (1...1.03).contains(seat.clock) : (0.3...0.33).contains(seat.clock))
    }
    // A point of a picture is not aimed again, and a control in a frame that something covered for a moment is.
    for change in ["scrolled", "other", "covered"] {
        for (command, retries) in [("point h1 10 10", false), ("point h2 110 60", false), ("click h2 1", true)] where change != "covered" || command.contains("h2") {
            let (browser, inner, _, session) = framed()
            let page = command.contains("h2") ? inner : browser, hit = page.hitAt
            var first = true
            browser.hooks["Input.dispatchMouseEvent"] = { _, _ in
                guard first else { return }
                first = false
                switch change {
                case "scrolled": page.scroll += 5
                case "other": page.hitAt = { x, y in page.hitAt = hit; return 1 }
                default: let under = browser.hitAt; browser.hitAt = { x, y in browser.hitAt = under; return 9999 }
                }
            }
            expect(session.run(command) == (retries ? ["CLICKED", "DONE 6 OK"] : ["DONE 6 \(change == "covered" ? "OBSCURED" : "STALE")"]))
            expect(mouse(browser).filter { $0["type"] as? String != "mouseMoved" }.count == (retries ? 2 : 0))
        }
    }

    // wait: at once, later than any other command may take, never, and not on another site.
    do {
        let (browser, seat, session) = form()
        expect(session.run("wait h1 card") == ["[6] button \"Card\"", "DONE 3 OK"] && seat.clock == 0)
        seat.paused = {
            browser.fail = seat.clock < 3 ? ["Accessibility.getFullAXTree"] : []
            if seat.clock >= 20 { browser.nodes[8]["name"] = ["value": "Card ready"] }
        }
        expect(session.run("wait h1 ready card") == ["[8] button \"Card ready\"", "DONE 4 OK"] && seat.clock == 20)
        expect(browser.names().filter { $0.hasPrefix("Accessibility") }.count == 1 + 1 + 41 && browser.count("Input.") == 0)
        expect(session.run("click h1 8").first == "CLICKED")
        seat.paused = nil
        let began = seat.clock
        expect(session.run("wait h1 never") == ["DONE 6 NOT_FOUND"] && seat.clock == began + 25)
        expect(session.run("wait h1") == ["DONE 7 INVALID_REQUEST"] && session.run("wait h1  ") == ["DONE 8 INVALID_REQUEST"])
        seat.paused = { browser.pages["T1"]!.url = "https://other.example/" }
        expect(session.run("wait h1 never") == ["DONE 9 LEFT_SITE"] && seat.clock == began + 25.5)
        browser.pages["T1"]!.url = "https://example.com/app"
        seat.paused = { browser.closed = true }
        expect(session.run("wait h1 never") == ["DONE 10 CHROME_UNAVAILABLE"] && seat.clock == began + 26)
    }
    do {
        // A page that cannot be read to the end is told as that, and a slow Chrome does not stretch the time.
        let (browser, seat, session) = form()
        browser.fail = ["Accessibility.getFullAXTree"]
        browser.hooks["Accessibility.getFullAXTree"] = { _, _ in seat.clock += 4 }
        expect(session.run("wait h1 card") == ["DONE 3 INCOMPLETE"] && seat.clock <= 30)
        // Also when there is no time left for one more look: a failed look is never told as "not there".
        browser.hooks["Accessibility.getFullAXTree"] = { _, _ in seat.clock += 24.7 }
        expect(session.run("wait h1 card") == ["DONE 4 INCOMPLETE"])
        // An address that stays away is told the same way, not as "not there".
        (browser.fail, browser.hooks) = ([], [:])
        browser.pages["T1"]!.url = ""
        expect(session.run("wait h1 card") == ["DONE 5 INCOMPLETE"])
    }
}

// Working from text: numbers that stay, the whole page, what changed, and a picture only where something is drawn.
func textChecks() {
    func page(_ nodes: [Fields], root: Int? = 1) -> [Fields] {
        [ax("1", "RootWebArea", "Page", backend: root, parent: nil, children: nodes.map { $0["nodeId"] as! String })] + nodes
    }
    func shows(_ nodes: [Fields]) -> (Browser, Seat, Session) {
        let (browser, seat, session) = world()
        browser.nodes = page(nodes)
        expect(session.run("hold https://example.com/app") == ["HELD h1", "DONE 1 OK"])
        return (browser, seat, session)
    }
    let one = ax("2", "button", "One", backend: 7), two = ax("3", "button", "Two", backend: 8)

    // A control keeps its number when others come and go, and a number never comes to mean another control.
    do {
        let (browser, _, session) = shows([one, two])
        expect(session.run("observe h1") == ["[1] button \"One\"", "[2] button \"Two\"", "DONE 2 OK"])
        browser.nodes = page([ax("4", "button", "New", backend: 9), two, one])
        expect(session.run("observe h1") == ["[3] button \"New\"", "[2] button \"Two\"", "[1] button \"One\"", "DONE 3 OK"])
        // Renamed: a new number, and the old one is refused although the node is there.
        browser.nodes = page([ax("2", "button", "Uno", backend: 7), two])
        expect(session.run("click h1 1") == ["DONE 4 STALE"])
        expect(session.run("observe h1") == ["[4] button \"Uno\"", "[2] button \"Two\"", "DONE 5 OK"])
        expect(session.run("click h1 1") == ["DONE 6 STALE"] && session.run("click h1 3") == ["DONE 7 STALE"] && session.run("click h1 5") == ["DONE 8 STALE"])
        // Another document with the same nodes: the count goes on, and the old numbers name nothing.
        browser.nodes = page([one, two], root: 50)
        expect(session.run("observe h1") == ["[5] button \"One\"", "[6] button \"Two\"", "DONE 9 OK"])
        expect(session.run("click h1 2") == ["DONE 10 STALE"] && session.run("click h1 999999999") == ["DONE 11 STALE"])
        expect(session.run("click h1 1000000000") == ["DONE 12 INVALID_REQUEST"])
        // No certain document is never the same one.
        browser.nodes = page([one], root: nil)
        expect(session.run("observe h1").first == "[7] button \"One\"" && session.run("observe h1").first == "[8] button \"One\"")
        expect(session.run("changes h1") == ["NEW PAGE", "[9] button \"One\"", "DONE 15 OK"])
        expect(browser.count("Input.") == 0)
    }
    // A page that never stops making controls does not fill the memory, and old numbers stay refused.
    do {
        let (browser, _, session) = shows([one])
        expect(session.run("observe h1").first == "[1] button \"One\"")
        for round in 0..<6 {
            browser.nodes = page((2..<19_002).map { ax(String($0), "button", "R\(round)", backend: $0) })
            expect(session.run("observe h1").first == "[\(round * 19_000 + 2)] button \"R\(round)\"")
        }
        // What went is told with its old number, what is still there keeps its own, and the rest is forgotten.
        expect(session.run("changes h1") == ["NO_CHANGES", "DONE 9 OK"] && session.run("observe h1").first == "[95002] button \"R5\"")
        browser.nodes = page([one])
        expect(session.run("changes h1")[0] == "- [95002] button \"R5\"" && session.run("observe h1").first == "[114002] button \"One\"")
        expect(session.run("click h1 1") == ["DONE 13 STALE"] && session.run("click h1 95002") == ["DONE 14 STALE"])
        browser.nodes = page((2..<19_002).map { ax(String($0), "button", "R4", backend: $0) })
        expect(session.run("observe h1").first == "[114003] button \"R4\"")
        for round in 10..<14 {
            browser.nodes = page((2..<19_002).map { ax(String($0), "button", "R\(round)", backend: $0) })
            _ = session.run("observe h1")
        }
        // Also when the very look that tells it is the one that forgets.
        browser.nodes = page([one])
        expect(session.run("changes h1")[0] == "- [190003] button \"R13\"")
    }

    // The whole page is read, and told in parts.
    do {
        let (browser, _, session) = shows((2...1001).map { ax(String($0), $0 % 2 == 0 ? "button" : "StaticText", "Item \($0)", backend: $0) })
        let start = browser.sent.count, first = session.run("observe h1")
        expect(first.count == 402 && first[0] == "[1] button \"Item 2\"" && first[399] == "text \"Item 401\"" && first[400] == "TRUNCATED 401 1000")
        expect(browser.names(from: start) == ["Target.getTargets", "Accessibility.getFullAXTree"])
        let last = session.run("observe h1 801")
        expect(last.count == 201 && last[0] == "[401] button \"Item 802\"" && last[199] == "text \"Item 1001\"")
        expect(session.run("observe h1 1000") == ["text \"Item 1001\"", "DONE 4 OK"] && session.run("observe h1 1001") == ["DONE 5 OK"])
        expect(session.run("observe h1 999999999999999999") == ["DONE 6 OK"])
        for bad in ["0", "01", "x", "-1", "1 2", "", "1000000000000000000"] {
            expect(session.run("observe h1 " + bad).last?.hasSuffix(" INVALID_REQUEST") == true)
        }
        // A control beyond the first part has a number that works.
        browser.quads = [[10, 10, 50, 10, 50, 30, 10, 30]]
        browser.dom = [1000: element("BUTTON", 1000), 1: element("#document", 1)]
        browser.hit = 1000
        expect(session.run("click h1 500") == ["CLICKED", "DONE 14 OK"])
        // Words, in any order and case; a role counts as a word.
        expect(session.run("find h1 1000") == ["[500] button \"Item 1000\"", "DONE 15 OK"])
        expect(session.run("find h1 1001 ITEM text") == ["text \"Item 1001\"", "DONE 16 OK"])
        expect(session.run("find h1 Item 1000 nowhere") == ["DONE 17 NOT_FOUND"])
        let all = session.run("find h1 button")
        expect(all.count == 402 && all[400] == "TRUNCATED")
        for bad in ["find", "find h1", "find h1 ", "find h1   ", "find h2 x"] { expect(session.run(bad).last?.hasSuffix(" INVALID_REQUEST") == true) }
        // It reads the page anew, and `changes` goes on from there.
        browser.nodes.append(ax("2000", "StaticText", "Fresh ü", backend: 2000))
        browser.nodes[0]["childIds"] = (browser.nodes[0]["childIds"] as! [String]) + ["2000"]
        expect(session.run("find h1 fresh U").first == "text \"Fresh ü\"")
        expect(session.run("changes h1").first == "NO_CHANGES")
    }
    // A reply is bounded by its characters too, counted as scalars; one line always fits.
    do {
        expect(bounded(["a", "b", "c"], from: 2) == ["b", "c"] && bounded([]) == [] && bounded(["a"], from: 5) == [])
        let long = String(repeating: "x", count: 10_000)
        expect(bounded([long, long]) == [long, long] && bounded([long, long, "y"]) == [long, long, "TRUNCATED"])
        expect(bounded([long, long, "y"], next: true).last == "TRUNCATED 3 3" && bounded([long + long + "z", "y"]).count == 2)
        expect(bounded(["e" + String(repeating: "\u{301}", count: 19_999), "y"]).last == "TRUNCATED")
        expect(bounded((1...400).map(String.init)).count == 400 && bounded((1...401).map(String.init)).count == 401)
        // Texts are cut at 500 characters, errors at 120.
        let (_, _, session) = shows([ax("2", "StaticText", String(repeating: "w", count: 600)), ax("3", "textbox", "F", backend: 8, value: String(repeating: "v", count: 600))])
        let told = session.run("observe h1"), words = String(repeating: "w", count: 500), value = String(repeating: "v", count: 500)
        expect(told[0] == "text \"\(words)\"" && told[1] == "[1] textbox \"F\" value=\"\(value)\"")
        expect(quoted("abc", limit: 2) == "\"ab\"")
    }

    // What a person sees on a control, in the shapes Chrome uses, and what no text tells.
    do {
        let (_, _, session) = shows([
            ax("2", "checkbox", "A", backend: 2, props: ["checked": "true", "focused": true]), ax("3", "checkbox", "B", backend: 3, props: ["checked": "false", "invalid": "false"]),
            ax("4", "checkbox", "C", backend: 4, props: ["checked": "mixed"]), ax("5", "button", "D", backend: 5, props: ["pressed": "true", "expanded": false]),
            ax("6", "button", "E", backend: 6, props: ["pressed": "false", "expanded": true, "disabled": true]), ax("7", "tab", "F", backend: 7, props: ["selected": true]),
            ax("8", "tab", "G", backend: 8, props: ["selected": false, "focused": false]), ax("9", "textbox", "H", backend: 8, value: "v", props: ["invalid": "spelling"]),
            ax("10", "image", "A cat", backend: 10), ax("11", "image", " ", backend: 11), ax("12", "img", "A dog", backend: 12),
            ax("13", "link", "I", backend: 13, children: ["14", "15"]), ax("14", "image", "Inside", backend: 14, parent: "13"), ax("15", "Canvas", "Chart", backend: 15, parent: "13"),
            ax("16", "Video", "", backend: 16), ax("17", "Canvas", "Hidden", backend: 17, ignored: true), ax("18", "EmbeddedObject", "Doc", backend: 18)])
        expect(session.run("observe h1") == [
            "[1] checkbox \"A\" checked focused", "[2] checkbox \"B\" unchecked", "[3] checkbox \"C\" mixed", "[4] button \"D\" pressed collapsed",
            "[5] button \"E\" unpressed expanded disabled", "[6] tab \"F\" selected", "[7] tab \"G\"", "[8] textbox \"H\" value=\"v\" invalid",
            "image \"A cat\"", "image \"A dog\"", "[9] link \"I\"", "drawn canvas \"Chart\"", "drawn video \"\"", "drawn embeddedobject \"Doc\"", "DONE 2 OK"])
    }

    // What changed: once the page is quiet, in the page's order, with the numbers of before.
    do {
        let (browser, seat, session) = shows([one, two, ax("5", "StaticText", "Count 0")])
        expect(session.run("changes h1") == ["DONE 2 STALE"])
        _ = session.run("observe h1")
        var start = seat.clock
        expect(session.run("changes h1") == ["NO_CHANGES", "DONE 4 OK"] && (2...2.2).contains(seat.clock - start))
        // It is there at once: the page only has to stay the same for a moment.
        browser.nodes = page([one, ax("6", "checkbox", "Three", backend: 9, props: ["checked": "false"]), ax("5", "StaticText", "Count 1")])
        start = seat.clock
        expect(session.run("changes h1") == ["- [2] button \"Two\"", "- text \"Count 0\"", "+ [3] checkbox \"Three\" unchecked", "+ text \"Count 1\"", "DONE 5 OK"])
        expect((0.25...0.35).contains(seat.clock - start))
        // A state is a change of the same control; order alone is not one; the same text twice counts twice.
        browser.nodes = page([ax("5", "StaticText", "Count 1"), ax("7", "StaticText", "Count 1"), ax("6", "checkbox", "Three", backend: 9, props: ["checked": "true"]), one])
        expect(session.run("changes h1") == ["- [3] checkbox \"Three\" unchecked", "+ text \"Count 1\"", "+ [3] checkbox \"Three\" checked", "DONE 6 OK"])
        // It comes later: the look waits for it, and until the page is quiet.
        var step = 0
        seat.paused = {
            step += 1
            if step == 5 { browser.nodes = page([one]) }
            if step == 6 { browser.nodes = page([two]) }
        }
        expect(session.run("changes h1") == ["- text \"Count 1\"", "- text \"Count 1\"", "- [3] checkbox \"Three\" checked", "- [1] button \"One\"",
                                             "+ [2] button \"Two\"", "DONE 7 OK"] && step == 9)
        // A page that never rests: five seconds, what differs then, and no number for what only passed by.
        seat.paused = { step += 1; browser.nodes = page([two, ax("8", "button", "Tick \(step)", backend: 20)]) }
        start = seat.clock
        expect(session.run("changes h1") == ["+ [4] button \"Tick \(step)\"", "STILL_CHANGING", "DONE 8 OK"] && (5...5.2).contains(seat.clock - start))
        seat.paused = nil
        browser.nodes = page([two])
        expect(session.run("changes h1").first == "- [4] button \"Tick \(step)\"")
        // Another document, after a moment in which there is nothing to read.
        step = 0
        browser.nodes = []
        seat.paused = { step += 1; browser.nodes = step < 5 ? page([], root: 60) : page([one], root: 60) }
        expect(session.run("changes h1") == ["NEW PAGE", "[5] button \"One\"", "DONE 10 OK"] && step == 8)
        // While a page is loading a reading can fail: it is tried again, for five seconds.
        step = 0
        browser.fail = ["Accessibility.getFullAXTree"]
        seat.paused = { step += 1; if step == 3 { browser.fail = []; browser.nodes = page([two], root: 60) } }
        expect(session.run("changes h1") == ["- [5] button \"One\"", "+ [6] button \"Two\"", "DONE 11 OK"])
        // So can the question about one field, when the field is replaced meanwhile.
        browser.nodes = page([ax("9", "textbox", "F", backend: 8, value: "v")], root: 60)
        browser.fail = ["DOM.describeNode"]
        expect(session.run("observe h1") == ["DONE 12 INCOMPLETE"])
        step = 0
        seat.paused = { step += 1; if step == 2 { browser.fail = [] } }
        expect(session.run("changes h1") == ["- [6] button \"Two\"", "+ [7] textbox \"F\" value=\"v\"", "DONE 13 OK"])
        browser.fail = ["Accessibility.getFullAXTree"]
        seat.paused = nil
        start = seat.clock
        expect(session.run("changes h1") == ["DONE 14 INCOMPLETE"] && (5...5.2).contains(seat.clock - start) && !session.over)
        browser.fail = []
        expect(session.run("changes h1 1") == ["DONE 15 INVALID_REQUEST"] && session.run("changes h2") == ["DONE 16 INVALID_REQUEST"])
        expect(browser.count("Input.") == 0 && browser.count("Runtime.") == 0)
    }
    // The focus moves with every click, long before the page answers. It is told, but not taken for the answer.
    do {
        let (browser, seat, session) = shows([one, two])
        _ = session.run("observe h1")
        let focused = ax("2", "button", "One", backend: 7, props: ["focused": true])
        browser.nodes = page([focused, two])
        seat.paused = { if seat.clock >= 0.7 { browser.nodes = page([focused, two, ax("5", "StaticText", "It came")]) } }
        expect(session.run("changes h1") == ["- [1] button \"One\"", "+ [1] button \"One\" focused", "+ text \"It came\"", "DONE 3 OK"] && (0.9...1.1).contains(seat.clock))
        seat.paused = nil
        browser.nodes = page([one, two, ax("5", "StaticText", "It came")])
        let start = seat.clock
        expect(session.run("changes h1") == ["- [1] button \"One\" focused", "+ [1] button \"One\"", "DONE 4 OK"] && (2...2.2).contains(seat.clock - start))
        // Also on a control that is disabled. Another control that looks the same is new.
        browser.nodes = page([ax("2", "button", "One", backend: 7, props: ["focused": true, "disabled": true]), two])
        expect(session.run("changes h1").contains("+ [1] button \"One\" disabled focused"))
        browser.nodes = page([ax("2", "button", "One", backend: 7, props: ["disabled": true]), two])
        var begun = seat.clock
        expect(session.run("changes h1").count == 3 && (2...2.2).contains(seat.clock - begun))
        browser.nodes = page([ax("2", "button", "One", backend: 9, props: ["disabled": true]), two])
        begun = seat.clock
        expect(session.run("changes h1") == ["- [1] button \"One\" disabled", "+ [3] button \"One\" disabled", "DONE 7 OK"] && seat.clock - begun < 0.4)
        // A moment in which the page cannot be read is no quiet one.
        browser.nodes = page([one, two])
        begun = seat.clock
        seat.paused = { browser.fail = (0.05..<0.25).contains(seat.clock - begun) ? ["Accessibility.getFullAXTree"] : [] }
        expect(session.run("changes h1").last == "DONE 8 OK" && (0.45...0.65).contains(seat.clock - begun))
        // One failed reading costs one pause.
        browser.nodes = page([two])
        begun = seat.clock
        seat.paused = { browser.fail = (0.05..<0.15).contains(seat.clock - begun) ? ["Accessibility.getFullAXTree"] : [] }
        expect(session.run("changes h1").last == "DONE 9 OK" && (0.35...0.45).contains(seat.clock - begun))
        // A page that cannot be read any more until the time is over: what was seen last is told.
        browser.nodes = page([one])
        begun = seat.clock
        seat.paused = { browser.fail = ["Accessibility.getFullAXTree"] }
        expect(session.run("changes h1") == ["- [2] button \"Two\"", "+ [1] button \"One\"", "STILL_CHANGING", "DONE 10 OK"] && (5...5.2).contains(seat.clock - begun))
        browser.fail = []
        seat.paused = nil
        // A text that ends in the word is a text.
        browser.nodes = page([one, two, ax("5", "StaticText", "It came focused")])
        let then = seat.clock
        expect(session.run("changes h1").contains("+ text \"It came focused\"") && seat.clock - then < 0.4)
        // Another document with the same words is new at once.
        browser.nodes = page([one, two, ax("5", "StaticText", "It came focused")], root: 70)
        let last = seat.clock
        expect(session.run("changes h1").first == "NEW PAGE" && seat.clock - last < 0.4)
    }
    // Every reading has its own proof: nothing is read of another site, also when the tab leaves between two readings.
    do {
        let (browser, seat, session) = shows([one])
        _ = session.run("observe h1")
        var start = 0
        seat.paused = {
            guard start == 0 else { return }
            browser.pages["T1"] = ("https://other.example/", nil)
            start = browser.sent.count
        }
        expect(session.run("changes h1") == ["DONE 3 LEFT_SITE"] && browser.names(from: start) == ["Target.getTargets"])
        // Also after the last one.
        let (second, quiet, other) = shows([one])
        _ = other.run("observe h1")
        second.nodes = page([two])
        var reads = 0
        second.hooks["Accessibility.getFullAXTree"] = { browser, _ in
            reads += 1
            if reads == 4 { browser.pages["T1"] = ("https://other.example/", nil) }
        }
        expect(other.run("changes h1") == ["DONE 3 LEFT_SITE"] && reads == 4 && quiet.clock < 0.4)
        second.pages["T1"] = nil
        expect(other.run("changes h1") == ["DONE 4 TAB_GONE"])
    }
    // The window that a click opens a moment later is found by the look that follows the click.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"])
        let clicked = seat.clock
        seat.paused = { if seat.clock - clicked >= 0.2, browser.pages["P1"] == nil, !session.over { popup(browser); seat.front = chromeID.pid } }
        expect(session.run("changes h1") == ["FOCUS RESTORED", "DONE 4 FOCUS_TAKEN"] && closedTabs(browser) == ["P1"] && seat.clock - clicked < 0.5)
    }
    // A connection that ends meanwhile ends the look.
    do {
        let (browser, seat, session) = held()
        seat.paused = { browser.closed = true }
        expect(session.run("changes h1") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over && seat.clock < 0.2)
    }
    // Protected values are in none of the listings, and not what a search finds.
    do {
        let (browser, _, session) = held()
        expect(session.run("find h1 hunter2") == ["DONE 3 NOT_FOUND"] && session.run("find h1 protected") == ["[5] textbox \"Password\" protected", "DONE 4 OK"])
        // A field that turns into a protected one between two looks: the look asks again.
        browser.dom[8] = element("INPUT", 8, ["type", "password"])
        expect(session.run("changes h1") == ["- [2] textbox \"Note\" value=\"old \\\"text\\\"\"", "+ [2] textbox \"Note\" protected", "DONE 5 OK"])
    }
    // Frames of other sites are lines too, by site only; a taken frame is looked at under its own handle.
    do {
        let (browser, inner, _, session) = framed()
        expect(session.run("find h1 frame") == ["frame \"https://play.example/\"", "DONE 6 OK"])
        inner.nodes[5] = ax("5", "Canvas", "Board 2", backend: 5)
        expect(session.run("changes h2") == ["- drawn canvas \"Board\"", "+ drawn canvas \"Board 2\"", "DONE 7 OK"])
        browser.frames = []
        expect(session.run("changes h1") == ["- frame \"https://play.example/\"", "DONE 8 OK"] && session.run("changes h2") == ["DONE 9 TAB_GONE"])
    }

    // A picture only where something is drawn, unless the operator says that only a picture will do.
    do {
        let (browser, seat, session) = plain()
        browser.nodes.removeAll { $0["nodeId"] as? String == "90" }
        expect(session.run("picture h1") == ["DONE 3 READ_INSTEAD"] && browser.count("Page.captureScreenshot") == 0 && seat.kept == [])
        expect(session.run("point h1 10 10") == ["DONE 4 STALE"])
        expect(session.run("picture h1 anyway") == ["PICTURE 800 600 /pictures/1.png", "DONE 5 OK"] && session.run("point h1 10 10") == ["CLICKED", "DONE 6 OK"])
        for (role, drawn) in [("Canvas", true), ("Video", true), ("PluginObject", true), ("embeddedObject", true), ("image", false), ("figure", false)] {
            browser.nodes.append(ax("90", role, "", backend: 90))
            expect(session.run("picture h1").last?.hasSuffix(drawn ? " OK" : " READ_INSTEAD") == true)
            browser.nodes.removeLast()
        }
        browser.nodes.append(ax("90", "Canvas", "", backend: 90, ignored: true))
        expect(session.run("picture h1") == ["DONE 13 READ_INSTEAD"])
        for bad in ["picture h1 Anyway", "picture h1 anyway ", "picture h1 anyway x", "picture anyway", "picture h2 anyway"] {
            expect(session.run(bad).last?.hasSuffix(" INVALID_REQUEST") == true)
        }
        // The proof and the protected fields come first, and hold with `anyway` as well.
        browser.nodes.append(ax("11", "textbox", "Password", backend: 11, value: "hunter2"))
        expect(session.run("picture h1") == ["DONE 19 PROTECTED_FIELD"] && session.run("picture h1 anyway") == ["DONE 20 PROTECTED_FIELD"])
        browser.pages["T1"] = ("https://other.example/", nil)
        let start = browser.sent.count
        expect(session.run("picture h1") == ["DONE 21 LEFT_SITE"] && session.run("picture h1 anyway") == ["DONE 22 LEFT_SITE"])
        expect(browser.names(from: start).allSatisfy { $0 == "Target.getTargets" } && seat.kept.count == 5)
    }
    // A canvas without a name is in no tree: it is found in the document, wherever it sits, when it takes up room.
    for (place, wide, high, drawn) in [("children", 32.0, 32.0, true), ("shadowRoots", 300, 300, true), ("contentDocument", 300, 300, true), ("children", 300, 31, false),
                                       ("children", 31, 300, false), ("children", 0, 0, false)] {
        let (browser, seat, session) = plain()
        browser.nodes.removeAll { $0["nodeId"] as? String == "90" }
        var body = element("BODY", 60), top = element("#document", 1)
        body[place] = place == "contentDocument" ? element("#document", 61, children: [element("canvas", 62)]) as Any : [element("canvas", 62)]
        top["children"] = [body]
        browser.dom[1] = top
        browser.quads = [[10, 10, 10 + wide, 10, 10 + wide, 10 + high, 10, 10 + high]]
        let start = browser.sent.count
        expect(session.run("picture h1").last == (drawn ? "DONE 3 OK" : "DONE 3 READ_INSTEAD") && seat.kept.count == (drawn ? 1 : 0))
        let asked = browser.sent[start...].filter { $0.method == "DOM.describeNode" && $0.params["depth"] as? Int == -1 }
        expect(asked.map { $0.params["backendNodeId"] as? Int } == [1] && asked[0].params["pierce"] as? Bool == true)
        expect(browser.sent[start...].filter { $0.method == "DOM.getContentQuads" }.map { $0.params["backendNodeId"] as? Int } == [62])
    }
    // It is asked only when nothing drawn is listed; without an answer there is no picture, and no wrong advice.
    do {
        let (browser, seat, session) = plain()
        browser.nodes.removeAll { $0["value"] != nil }  // (A field with a value is asked about first.)
        browser.fail = ["DOM.describeNode"]
        expect(session.run("picture h1 anyway").last == "DONE 3 OK" && session.run("picture h1").last == "DONE 4 OK")
        browser.nodes.removeAll { $0["nodeId"] as? String == "90" }
        expect(session.run("picture h1") == ["DONE 5 INCOMPLETE"] && seat.kept.count == 2)
        // The place of a canvas: refused by Chrome it is a hidden one, but without an answer in time it is unknown.
        browser.dom[1] = element("#document", 1, children: [element("CANVAS", 62)])
        browser.fail = ["DOM.getContentQuads"]
        expect(session.run("picture h1") == ["DONE 6 READ_INSTEAD"])
        browser.hooks["DOM.getContentQuads"] = { _, _ in seat.clock += 20 }
        expect(session.run("picture h1") == ["DONE 7 INCOMPLETE"] && !session.over && seat.kept.count == 2)
        // More than fifty are not asked about.
        browser.dom[1] = element("#document", 1, children: (100..<151).map { element("CANVAS", $0) })
        let start = browser.sent.count
        expect(session.run("picture h1").last == "DONE 8 OK" && !browser.names(from: start).contains("DOM.getContentQuads"))
        browser.dom[1] = element("#document", 1, children: (100..<150).map { element("CANVAS", $0) })
        browser.hooks["DOM.getContentQuads"] = nil
        let then = browser.sent.count
        expect(session.run("picture h1") == ["DONE 9 READ_INSTEAD"] && browser.names(from: then).filter { $0 == "DOM.getContentQuads" }.count == 50)
        // A Chrome that is gone is not asked about the next one.
        browser.hooks["DOM.getContentQuads"] = { browser, _ in browser.closed = true }
        let last = browser.sent.count
        expect(session.run("picture h1") == ["DONE 10 CHROME_UNAVAILABLE"] && session.over)
        expect(browser.names(from: last).last == "DOM.getContentQuads" && browser.refused == 0)
    }
    // What a taken frame draws counts for the picture of its tab, and a frame has none of its own.
    do {
        let (browser, inner, _, session) = framed()
        browser.nodes.removeAll { $0["nodeId"] as? String == "90" }
        expect(session.run("picture h1").last == "DONE 6 OK")
        inner.nodes.removeAll { $0["nodeId"] as? String == "5" }
        expect(session.run("picture h1") == ["DONE 7 READ_INSTEAD"] && session.run("picture h2 anyway") == ["DONE 8 INVALID_REQUEST"])
    }
}

func popup(_ browser: Browser, _ id: String = "P1", opener: String? = "T1") {
    browser.order.append(id)
    browser.pages[id] = ("https://ads.example/", opener)
}

func closedTabs(_ browser: Browser) -> [String] {
    browser.sent.filter { $0.method == "Target.closeTarget" }.compactMap { $0.params["targetId"] as? String }
}

// The window check after the reply: the session loop's `tick`, the sweep at the start of the next command, and the
// rules for how long a step is watched.
func watchChecks() {
    // The loop's sleep.
    expect(nextWait(now: 10, watchEnd: nil, idleDeadline: 600) == 240 && nextWait(now: 400, watchEnd: nil, idleDeadline: 600) == 200)
    expect(nextWait(now: 600, watchEnd: nil, idleDeadline: 600) == nil && nextWait(now: 601, watchEnd: 601.2, idleDeadline: 600) == nil)
    expect(nextWait(now: 10, watchEnd: 10.4, idleDeadline: 600) == 0.05)
    expect(abs(nextWait(now: 10.38, watchEnd: 10.4, idleDeadline: 600)! - 0.02) < 1e-9)
    expect(nextWait(now: 10.395, watchEnd: 10.4, idleDeadline: 600) == 0.01 && nextWait(now: 11, watchEnd: 10.4, idleDeadline: 600) == 0.01)
    expect(abs(nextWait(now: 599.995, watchEnd: 600.2, idleDeadline: 600)! - 0.005) < 1e-9)

    // The short second look at a running application: only "not there" is tried again, and not for long.
    do {
        var clock = 0.0, turns = 0, tries = 0
        expect((try? retrying(until: 0.25, now: { clock }, turn: { turns += 1 }) { 7 }) == 7 && turns == 0)
        let third = try? retrying(until: 0.25, now: { clock }, turn: { turns += 1; clock += 0.002 }) { () throws -> Int in
            tries += 1
            if tries < 3 { throw Outcome.identity }
            return 9
        }
        expect(third == 9 && turns == 2)
        (turns, clock) = (0, 0)
        rejects(.identity) {
            _ = try retrying(until: 0.25, now: { clock }, turn: { turns += 1; clock += 0.002 }) { () throws -> Int in throw Outcome.identity }
        }
        expect((120...130).contains(turns))
        turns = 0
        rejects(.changed) {
            _ = try retrying(until: 1, now: { 0 }, turn: { turns += 1 }) { () throws -> Int in throw Outcome.changed }
        }
        expect(turns == 0)
        rejects(.identity) {
            _ = try retrying(until: 1, now: { 0 }, turn: { turns += 1 }) { () throws -> Int in throw Outcome.identity }
        }
        expect(turns == 199)
    }

    // A question to a run loop is answered on that loop; one that is not answered in time is withdrawn for good.
    do {
        let loop = CFRunLoopGetCurrent()!
        let alive = Timer(timeInterval: 60, repeats: false) { _ in }
        RunLoop.current.add(alive, forMode: .default)
        let count = Asked<Int>(), got = Asked<Int>()
        count.value = 0
        // Nobody runs this loop while the caller waits on it.
        expect(asked(on: loop, within: 0.05) { () -> Int in count.value! += 1; return 1 } == nil)
        CFRunLoopRunInMode(.defaultMode, 0.05, false)
        expect(count.value == 0)
        func fromAnotherThread(within limit: TimeInterval, _ ask: @escaping () -> Int) -> Int? {
            got.lock.lock()
            got.value = nil
            got.lock.unlock()
            // The other thread starts from inside the loop, so the loop is running before its wait begins.
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
                Thread.detachNewThread {
                    let answer = asked(on: loop, within: limit, ask)
                    got.lock.lock()
                    got.value = answer
                    got.lock.unlock()
                    CFRunLoopStop(loop)
                }
            }
            CFRunLoopRunInMode(.defaultMode, 5, false)
            got.lock.lock()
            defer { got.lock.unlock() }
            return got.value
        }
        expect(fromAnotherThread(within: 5) { count.value! += 1; return 7 } == 7 && count.value == 1)
        // An answer that is being given when the wait ends is not lost. (On a machine too busy to start the
        // question within the limit it is withdrawn instead, and then never asked.)
        let late = fromAnotherThread(within: 0.05) { count.value! += 1; Thread.sleep(forTimeInterval: 0.3); return 9 }
        expect(count.value == 2 ? late == 9 : late == nil && count.value == 1)
        alive.invalidate()
    }

    // The re-check wants the validated instance and ignores other processes with the same bundle id.
    expect((try? validatedInstance(among: [1, 2, 3]) { $0 == 2 }) == 2)
    rejects(.identity) { _ = try validatedInstance(among: [1, 3]) { $0 == 2 } }
    rejects(.identity) { _ = try validatedInstance(among: [2, 2]) { $0 == 2 } }
    rejects(.identity) { _ = try validatedInstance(among: [Int]()) { _ in true } }

    // A window that comes after the reply is closed by the loop, focus is handed back then, nothing is printed, and
    // the next command, whatever it is, only carries the news.
    let commands = ["observe h1", "click h1 1", "point h1 10 10", "type h1 2 x", "key h1 Tab", "picture h1", "open https://example.com/n",
                    "hold https://example.com/app", "close h1"]
    for next in commands + ["quit", "nonsense"] {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"] && session.watchEnd == 0.4)
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        session.tick()
        expect(closedTabs(browser) == ["P1"] && seat.activated == [900] && session.over && session.verdict && session.owed)
        let start = browser.sent.count
        expect(session.run(next) == ["FOCUS RESTORED", "DONE 4 FOCUS_TAKEN"] && browser.sent.count == start && !session.verdict)
        expect(session.run("observe h1") == ["DONE 5 CHROME_UNAVAILABLE"] && browser.sent.count == start)
    }
    // Without a tick in between, the next command finds it first, and hands focus back to the app that was in front
    // when the step ran even though Chrome is in front by now.
    for next in commands {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        expect(session.run(next) == ["FOCUS RESTORED", "DONE 4 FOCUS_TAKEN"] && closedTabs(browser) == ["P1"] && seat.activated == [900])
    }
    // quit never depends on a tab list: with a check owed and the list failing, tabs the session opened are closed.
    do {
        let (browser, _, session) = held()
        expect(session.run("open https://example.com/mine").first == "OPENED h2")
        expect(session.run("click h1 1").last == "DONE 4 OK")
        browser.fail = ["Target.getTargets"]
        expect(session.run("quit") == ["DONE 5 OK"] && session.over && closedTabs(browser) == ["N1"])
        expect(session.watchEnd == nil)
    }
    // quit also deals with a window that came just before it, and still succeeds.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        expect(session.run("quit") == ["FOCUS RESTORED", "DONE 4 OK"] && closedTabs(browser) == ["P1"] && seat.activated == [900])
        expect(session.over && !session.verdict)
    }
    // But a Chrome that is gone, or a closed connection, ends quit like any other command: nothing more is sent.
    for scene in ["gone", "closed"] {
        let (browser, seat, session) = held()
        expect(session.run("open https://example.com/mine").first == "OPENED h2")
        expect(session.run("click h1 1").last == "DONE 4 OK")
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        if scene == "gone" { browser.hooks["Target.closeTarget"] = { _, _ in seat.running = false } }
        if scene == "closed" { browser.closed = true }
        let start = browser.sent.count
        expect(session.run("quit") == ["DONE 5 CHROME_UNAVAILABLE"] && session.over && seat.activated.isEmpty)
        expect(browser.names(from: start) == (scene == "gone" ? ["Target.getTargets", "Target.closeTarget"] : ["Target.getTargets"]))
    }
    // The connection closes while a window is being closed: no other window, tab or application is touched.
    for windows in [1, 2] {
        let (browser, seat, session) = held()
        expect(session.run("open https://example.com/mine").first == "OPENED h2")
        expect(session.run("click h1 1").last == "DONE 4 OK")
        seat.clock = 0.2
        popup(browser)
        if windows == 2 { popup(browser, "P2") }
        seat.front = 45
        browser.hooks["Target.closeTarget"] = { browser, _ in browser.closed = true }
        let start = browser.sent.count
        expect(session.run("quit") == ["DONE 5 CHROME_UNAVAILABLE"] && session.over && seat.activated.isEmpty)
        expect(browser.names(from: start) == ["Target.getTargets", "Target.closeTarget"] && seat.clock == 0.2)
    }
    // The connection closes while quit releases the first of two tabs: the second is not sent anything.
    do {
        let (browser, _, session) = held()
        expect(session.run("open https://example.com/mine").first == "OPENED h2")
        browser.hooks["Target.closeTarget"] = { browser, _ in browser.closed = true }
        browser.hooks["Target.detachFromTarget"] = { browser, _ in browser.closed = true }
        let start = browser.sent.count
        expect(session.run("quit") == ["DONE 4 CHROME_UNAVAILABLE"] && session.over)
        expect(browser.names(from: start).filter { $0 != "Target.getTargets" }.count == 1)
    }
    // The window is closed and focus handed back, then the connection closes while the tabs are released: the
    // note still comes, the second tab is sent nothing, and the outcome says Chrome is gone.
    for scene in ["quit", "observe h1", "tick"] {
        let (browser, seat, session) = held()
        browser.order.append("T2")
        browser.pages["T2"] = ("https://example.com/two", nil)
        expect(session.run("hold https://example.com/two").first == "HELD h2")
        expect(session.run("click h1 1").last == "DONE 4 OK")
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        browser.hooks["Target.detachFromTarget"] = { browser, _ in browser.closed = true }
        let start = browser.sent.count
        if scene == "tick" {
            session.tick()
            // The loop must go on for one more command, or the note and the outcome would never be printed.
            expect(session.over && !session.verdict && session.watchEnd == nil && session.owed)
        }
        expect(session.run(scene == "tick" ? "observe h1" : scene) == ["FOCUS RESTORED", "DONE 5 CHROME_UNAVAILABLE"])
        expect(session.over && !session.owed && seat.activated == [900])
        expect(browser.names(from: start) == ["Target.getTargets", "Target.closeTarget", "Target.detachFromTarget"])
    }
    // The sending side learns of the closed connection first: one refused frame, then nothing is tried again.
    do {
        let (browser, _, session) = held()
        browser.order.append("T2")
        browser.pages["T2"] = ("https://example.com/two", nil)
        expect(session.run("hold https://example.com/two").first == "HELD h2")
        browser.down = true
        let start = browser.sent.count
        expect(session.run("quit") == ["DONE 4 CHROME_UNAVAILABLE"] && session.over && browser.refused == 1)
        expect(session.run("observe h1") == ["DONE 5 CHROME_UNAVAILABLE"] && browser.refused == 1)
        expect(browser.sent.count == start)
    }
    // A step that ignores the failure of one call still ends the session when that failure was a closed connection.
    for method in ["DOM.describeNode", "DOM.getNodeForLocation"] {
        let (browser, _, session) = held()
        browser.hooks[method] = { browser, _ in browser.closed = true }
        let start = browser.sent.count
        expect(session.run("click h1 1") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over)
        expect(browser.names(from: start).last == method)
    }
    // A new tab whose set-up fails for another reason, and whose detach then finds the connection closed, is not
    // sent a close.
    do {
        let (browser, _, session) = held()
        browser.fail.insert("Emulation.setFocusEmulationEnabled")
        browser.hooks["Target.detachFromTarget"] = { browser, _ in browser.closed = true }
        expect(session.run("open https://example.com/n") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over)
        expect(browser.names().last == "Target.detachFromTarget" && closedTabs(browser).isEmpty)
    }
    // A page dialog arrives and the answer to it finds the connection closed: no note, nothing more is sent.
    do {
        let (browser, _, session) = held()
        browser.events["Target.getTargets"] = [["method": "Page.javascriptDialogOpening", "sessionId": "s-T1", "params": ["type": "alert"]]]
        browser.hooks["Target.getTargets"] = { browser, _ in browser.down = true }
        let start = browser.sent.count
        expect(session.run("click h1 1") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over && !session.owed)
        expect(browser.refused == 1 && browser.sent.count == start + 1)
        expect(session.run("quit") == ["DONE 4 CHROME_UNAVAILABLE"] && browser.refused == 1)
    }
    // How a send ended.
    expect(sendOutcome(completed: false, failed: false) == .incomplete && sendOutcome(completed: false, failed: true) == .identity)
    expect(sendOutcome(completed: true, failed: true) == .identity && sendOutcome(completed: true, failed: false) == nil)
    // Nothing is owed in an ordinary session, a window found between commands is.
    do {
        let (browser, seat, session) = held()
        expect(!session.owed && session.run("click h1 1").last == "DONE 3 OK" && !session.owed)
        seat.clock = 0.2
        popup(browser)
        session.tick()
        expect(session.over && session.owed && session.run("quit").last == "DONE 4 FOCUS_TAKEN" && !session.owed)
    }
    // A tab that cannot be taken because the connection closed is not sent a detach either.
    do {
        let (browser, _, session) = world()
        browser.hooks["Emulation.setFocusEmulationEnabled"] = { browser, _ in browser.closed = true }
        expect(session.run("hold https://example.com/app") == ["DONE 1 CHROME_UNAVAILABLE"] && session.over)
        expect(browser.names().last == "Emulation.setFocusEmulationEnabled")
    }
    // Any other command reports a failing check as its own outcome and changes nothing.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.1
        browser.fail = ["Target.getTargets"]
        expect(session.run("close h1") == ["DONE 4 INCOMPLETE"])
        browser.fail = []
        expect(session.run("close h1") == ["RELEASED", "DONE 5 OK"])
    }

    // How long a step is watched. One timestamp, taken before the tab list is read, decides.
    do {
        // A check that started before the 0.4 s ended is not the last one, however late its answer comes.
        var (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.39
        browser.hooks["Target.getTargets"] = { _, _ in seat.clock = 0.43 }
        session.tick()
        expect(session.watchEnd == 0.4 && !session.over)
        browser.hooks = [:]
        popup(browser)
        seat.front = 45
        session.tick()
        expect(closedTabs(browser) == ["P1"] && seat.activated == [900] && session.verdict)

        // A check that starts at or after the end is the last one: after it nothing more is read.
        (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.45
        var start = browser.sent.count
        session.tick()
        expect(browser.names(from: start) == ["Target.getTargets"] && session.watchEnd == nil)
        session.tick()
        expect(browser.sent.count == start + 1)
        // A tab that comes after it is the owner's business.
        popup(browser)
        seat.front = 45
        expect(session.run("observe h1").last == "DONE 4 OK" && closedTabs(browser).isEmpty && seat.activated.isEmpty)

        // Later than 0.5 s after the step nothing is closed or activated, by the loop or by a command.
        for way in ["tick", "command"] {
            (browser, seat, session) = held()
            expect(session.run("click h1 1").last == "DONE 3 OK")
            seat.clock = 0.51
            popup(browser)
            seat.front = 45
            start = browser.sent.count
            if way == "tick" {
                session.tick()
                expect(browser.sent.count == start && session.watchEnd == nil)
            }
            expect(session.run("observe h1").last == "DONE 4 OK" && closedTabs(browser).isEmpty && seat.activated.isEmpty && !session.over)
            // It stays theirs when a later step is watched.
            seat.front = 900
            expect(session.run("click h1 1") == ["CLICKED", "DONE 5 OK"] && closedTabs(browser).isEmpty && seat.activated.isEmpty)
        }

        // A read that fails keeps the watch while it is not yet due and drops it once it is.
        for (moment, kept) in [(0.2, true), (0.45, false)] {
            for trouble in ["fail", "silent", "garbage"] {
                (browser, seat, session) = held()
                expect(session.run("click h1 1").last == "DONE 3 OK")
                seat.clock = moment
                switch trouble {
                case "fail": browser.fail = ["Target.getTargets"]
                case "silent": browser.silent = ["Target.getTargets"]
                default: browser.garbage = ["Target.getTargets"]
                }
                session.tick()
                expect((session.watchEnd != nil) == kept && !session.over && !session.verdict)
            }
        }
        // A read that takes longer than the watch lasts ends it too.
        (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.3
        browser.fail = ["Target.getTargets"]
        browser.hooks["Target.getTargets"] = { _, _ in seat.clock = 0.6 }
        session.tick()
        expect(session.watchEnd == nil && !session.over)

        // With no check owed the loop sends nothing.
        (browser, seat, session) = held()
        start = browser.sent.count
        session.tick()
        expect(browser.sent.count == start)
    }

    // A check for an earlier step does not shorten the command that runs it.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.1
        let start = browser.deadlines.count
        expect(session.run("observe h1").last == "DONE 4 OK")
        expect(browser.deadlines[start] == 0.1 + 2 && browser.deadlines.last == 0.1 + 15)
    }

    // Each held tab is watched for its own step only.
    do {
        let (browser, seat, session) = held()
        expect(session.run("open https://example.com/mine").first == "OPENED h2")
        expect(session.run("observe h2").last == "DONE 4 OK")
        expect(session.run("click h1 1").last == "DONE 5 OK")
        seat.clock = 0.25
        expect(session.run("click h2 1").last == "DONE 6 OK")
        seat.clock = 0.55
        // 0.55 s after its step the first tab opens one: not this session's doing.
        popup(browser, "P1", opener: "T1")
        session.tick()
        expect(closedTabs(browser).isEmpty && !session.over && !session.owed)
        // The second tab's step is 0.3 s old.
        popup(browser, "P2", opener: "N1")
        seat.front = 45
        session.tick()
        expect(closedTabs(browser) == ["P2", "N1"] && seat.activated == [900] && browser.pages["P1"] != nil)
    }

    // The app to hand focus back to is read by each input command, never kept from an older one: the owner went to
    // Chrome between two quick commands, so nothing is activated for a window from the second.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.1
        seat.front = 45
        browser.hooks["Input.dispatchKeyEvent"] = { browser, _ in if browser.pages["P1"] == nil { popup(browser) } }
        expect(session.run("key h1 Tab") == ["POPUP_CLOSED", "DONE 4 FOCUS_TAKEN"] && seat.activated.isEmpty)
    }

    // A step that ran page script is watched even when its command then stops or its input fails.
    for scene in ["obscured", "unfocused", "input"] {
        let (browser, seat, session) = held()
        switch scene {
        case "obscured":
            browser.hit = nil
            expect(session.run("click h1 1") == ["DONE 3 OBSCURED"])
        case "unfocused":
            browser.focusLands = false
            expect(session.run("type h1 2 x") == ["DONE 3 NOT_EDITABLE"])
        default:
            browser.fail = ["Input.dispatchKeyEvent"]
            expect(session.run("key h1 Tab") == ["DONE 3 INCOMPLETE"])
        }
        expect(session.watchEnd == 0.4)
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        session.tick()
        expect(closedTabs(browser) == ["P1"] && seat.activated == [900] && session.verdict)
    }
    // Releasing the tab does not end the watch on what its step may still open.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        expect(session.run("close h1") == ["RELEASED", "DONE 4 OK"])
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        session.tick()
        expect(closedTabs(browser) == ["P1"] && seat.activated == [900])
    }

    // Tabs that were there before the first tab list, and tabs the session opens, are never windows to close.
    do {
        var (browser, seat, session) = world()
        expect(session.run("open https://example.com/n") == ["OPENED h1", "DONE 1 OK"])
        expect(Array(browser.names().prefix(2)) == ["Target.getTargets", "Target.createTarget"])
        expect(session.run("observe h1").last == "DONE 2 OK")
        browser.hooks["Input.dispatchMouseEvent"] = { _, _ in seat.front = 45 }
        expect(session.run("click h1 1") == ["CLICKED", "DONE 3 OK"] && closedTabs(browser).isEmpty)

        (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.1
        seat.front = 45
        expect(session.run("open https://example.com/n") == ["OPENED h2", "DONE 4 OK"])
        session.tick()
        expect(closedTabs(browser).isEmpty && !session.over && seat.activated.isEmpty)
    }

    // Chrome must still be the validated one between closing a window and activating anything.
    for way in ["tick", "command"] {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        browser.hooks["Target.closeTarget"] = { _, _ in seat.running = false }
        if way == "tick" { session.tick() } else { expect(session.run("observe h1") == ["DONE 4 CHROME_UNAVAILABLE"]) }
        expect(closedTabs(browser) == ["P1"] && seat.activated.isEmpty && session.over && !session.verdict && session.owed == (way == "tick"))
        let start = browser.sent.count
        expect(session.run("observe h1").last?.hasSuffix("CHROME_UNAVAILABLE") == true && browser.sent.count == start && !session.owed)
    }
    // The loop does nothing more once Chrome is gone or the connection is closed.
    for scene in ["gone", "closed"] {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        if scene == "gone" { seat.running = false } else { browser.closed = true }
        let start = browser.sent.count
        session.tick()
        expect(session.over && !session.verdict && session.watchEnd == nil && seat.activated.isEmpty && closedTabs(browser).isEmpty && session.owed)
        expect(browser.sent.count == start + (scene == "gone" ? 0 : 1))
        expect(session.run("observe h1") == ["DONE 4 CHROME_UNAVAILABLE"])
    }

    // Chrome comes to the front a moment after its new tab exists: the hand-back waits for that, at most 0.5 s.
    for scene in ["soon", "never", "owner in Chrome", "front unknown"] {
        let (browser, seat, session) = held()
        if scene == "owner in Chrome" { seat.front = 45 }
        if scene == "front unknown" { seat.front = nil }
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        // (The owner who was in Chrome has moved to another application since.)
        seat.front = 900
        popup(browser)
        if scene == "soon" { seat.paused = { if seat.clock >= 0.4 { seat.front = 45 } } }
        session.tick()
        let waited = seat.clock - 0.2
        expect(closedTabs(browser) == ["P1"] && session.verdict)
        switch scene {
        case "soon":
            expect(seat.activated == [900] && abs(waited - 0.2) < 0.011)
            expect(session.run("observe h1") == ["FOCUS RESTORED", "DONE 4 FOCUS_TAKEN"])
        case "never":
            expect(seat.activated.isEmpty && abs(waited - 0.5) < 0.011)
            expect(session.run("observe h1") == ["POPUP_CLOSED", "DONE 4 FOCUS_TAKEN"])
        default:
            // Nobody to hand focus back to, so nothing to wait for.
            expect(seat.activated.isEmpty && waited == 0)
            expect(session.run("observe h1") == ["POPUP_CLOSED", "DONE 4 FOCUS_TAKEN"])
        }
    }
    // A popup that left Chrome behind never makes Glide activate anything.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        popup(browser)
        seat.paused = { seat.front = 901 }
        session.tick()
        expect(seat.activated.isEmpty && session.run("observe h1") == ["POPUP_CLOSED", "DONE 4 FOCUS_TAKEN"])
    }

    // The owner was in Chrome and opens a tab of their own while a step is still watched: not Glide's business.
    do {
        let (browser, seat, session) = held()
        seat.front = 45
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        popup(browser, "P1", opener: nil)
        session.tick()
        expect(!session.over && !session.verdict && closedTabs(browser).isEmpty && seat.activated.isEmpty && !session.owed)
        expect(session.run("observe h1").last == "DONE 4 OK")
    }

    // Several windows share one limit for closing them.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        popup(browser, "P1")
        popup(browser, "P2")
        browser.hooks["Target.closeTarget"] = { _, _ in seat.clock += 0.5 }
        session.tick()
        let limits = zip(browser.sent, browser.deadlines).filter { $0.0.method == "Target.closeTarget" }.map(\.1)
        expect(limits.count == 2 && limits[0] == 0.2 + 2 && limits[1] == limits[0])
    }

    // A prompt the page raised between commands is dismissed then and reported with the next reply.
    do {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK")
        seat.clock = 0.2
        browser.events["Target.getTargets"] = [
            ["method": "Page.javascriptDialogOpening", "sessionId": "s-T1", "params": ["type": "alert"]]]
        session.tick()
        expect(browser.count("Page.handleJavaScriptDialog") == 1 && !session.over)
        let reply = session.run("observe h1")
        expect(reply.suffix(2) == ["DIALOG_DISMISSED", "DONE 4 OK"])
        expect(session.run("observe h1").suffix(2).first != "DIALOG_DISMISSED")
    }
}

// A click at a pixel of the latest picture.
func pointChecks() {
    func mouse(_ browser: Browser) -> [Fields] { browser.sent.filter { $0.method == "Input.dispatchMouseEvent" }.map(\.params) }
    func at(_ params: Fields?) -> [Int?] { [params?["x"] as? Int, params?["y"] as? Int] }

    // Proof, what the window shows, the tree, what is at the spot, everything around it, proof, three mouse frames.
    do {
        let (browser, seat, session) = pictured()
        browser.scroll = 2500.4
        browser.across = 40.6
        expect(session.run("picture h1").last == "DONE 4 OK")
        let start = browser.sent.count
        expect(session.run("point h1 30 20") == ["CLICKED", "DONE 5 OK"])
        let checks = ["Page.getLayoutMetrics", "DOM.getNodeForLocation", "Accessibility.getPartialAXTree", "DOM.describeNode", "DOM.describeNode", "DOM.describeNode"]
        expect(browser.names(from: start) == ["Target.getTargets"] + checks + ["Target.getTargets", "Input.dispatchMouseEvent", "Target.getTargets"]
            + checks + ["Target.getTargets", "Input.dispatchMouseEvent", "Input.dispatchMouseEvent", "Target.getTargets"])
        expect(browser.sent.filter { $0.method == "DOM.describeNode" }.suffix(3).map { $0.params["backendNodeId"] as? Int } == [70, 7, 1])
        expect(mouse(browser).map { $0["type"] as? String } == ["mouseMoved", "mousePressed", "mouseReleased"])
        expect(mouse(browser).map { $0["button"] as? String } == ["none", "left", "left"])
        expect(mouse(browser).map { $0["clickCount"] as? Int } == [0, 1, 1])
        expect(at(browser.last("DOM.getNodeForLocation")) == [71, 2521])
        // The click goes exactly where the hit test looked, and that is inside the pixel asked for.
        expect(mouse(browser).allSatisfy { near($0["x"], 30.4) && near($0["y"], 20.6) })
        expect(session.watchEnd == 0.4 && seat.activated == [] && !session.over)
        browser.scroll = 100
        browser.across = 0
        expect(session.run("picture h1").last == "DONE 6 OK")
        // The same picture serves again while the page stays put.
        expect(session.run("point h1 0 0") == ["CLICKED", "DONE 7 OK"] && at(mouse(browser).last) == [0, 0])
        expect(session.run("point h1 799 599") == ["CLICKED", "DONE 8 OK"] && at(mouse(browser).last) == [799, 599])
        let sent = browser.sent.count
        expect(session.run("point h1 800 10") == ["DONE 9 INVALID_REQUEST"] && session.run("point h1 10 600") == ["DONE 10 INVALID_REQUEST"])
        // (Each command starts with the window check while an earlier step is still watched.)
        expect(browser.names(from: sent).allSatisfy { $0 == "Target.getTargets" } && mouse(browser).count == 9)
    }
    // It needs a picture, not an `observe`; and the picture must be of that tab.
    do {
        let (browser, _, session) = world()
        browser.nodes.removeAll { $0["nodeId"] as? String == "11" }
        browser.order.append("T2")
        browser.pages["T2"] = ("https://example.com/two", nil)
        expect(session.run("hold https://example.com/app").first == "HELD h1" && session.run("hold https://example.com/two").first == "HELD h2")
        let start = browser.sent.count
        expect(session.run("point h1 10 10") == ["DONE 3 STALE"] && browser.sent.count == start)
        expect(session.run("picture h1").last == "DONE 4 OK" && session.run("point h2 10 10") == ["DONE 5 STALE"])
        expect(session.run("point h1 10 10") == ["CLICKED", "DONE 6 OK"])
    }
    // From the picture's pixels to the page's, for displays that draw one page pixel with more or fewer of theirs.
    for (shot, size, given, spot) in [((1600, 1200), (800.0, 600.0), (0, 0), [0, 0]), ((1600, 1200), (800, 600), (1, 1), [0, 0]),
                                      ((1600, 1200), (800, 600), (2, 3), [1, 1]), ((1600, 1200), (800, 600), (1599, 1199), [799, 599]),
                                      ((1200, 900), (800, 600), (100, 101), [67, 67]), ((1200, 900), (800, 600), (1199, 899), [799, 599]),
                                      ((400, 300), (800, 600), (399, 0), [799, 1]), ((3200, 2400), (800, 600), (3199, 7), [799, 1]),
                                      // The display rounded the last row up: one that is not in the page is not clicked.
                                      ((150, 152), (100, 101), (0, 150), [0, 100]), ((150, 152), (100, 101), (0, 151), [])] {
        let (browser, _, session) = plain()
        browser.shot = png(shot.0, shot.1).base64EncodedString()
        browser.size = size
        expect(session.run("picture h1").last == "DONE 3 OK")
        let reply = session.run("point h1 \(given.0) \(given.1)")
        expect(spot.isEmpty ? reply == ["DONE 4 OBSCURED"] && mouse(browser).isEmpty : at(mouse(browser).last) == spot)
    }
    // On a page of a broken size, scrolled by a fraction of a pixel, the last pixels would be clicked outside of it.
    for (size, across, down, given, fits) in [((800.6, 600.0), 0.2, 0.0, "799 10", false), ((800.6, 600.0), 0.5, 0.0, "799 10", true),
                                              ((800.0, 600.6), 0.0, 0.2, "10 599", true), ((800.0, 599.4), 0.0, 0.2, "10 599", false),
                                              ((800.0, 599.4), 0.0, 0.7, "10 599", true)] {
        let (browser, _, session) = plain()
        (browser.size, browser.across, browser.scroll) = (size, across, down)
        expect(session.run("picture h1").last == "DONE 3 OK")
        expect(session.run("point h1 \(given)") == (fits ? ["CLICKED", "DONE 4 OK"] : ["DONE 4 OBSCURED"]))
        expect(browser.count("Input.") == (fits ? 3 : 0))
    }
    // Sizes that do not belong together are not guessed at, and neither is a zoomed page.
    for (shot, size, zoom) in [((800, 600), (800.0, 599.0), 1.0 as Any?), ((800, 600), (785, 600), 1), ((800, 600), (1601, 1201), 1),
                               ((3300, 2475), (800, 600), 1), ((800, 600), (0, 600), 1), ((800, 600), (800, 0), 1),
                               ((800, 600), (-800, -600), 1), ((800, 600), (0.5, 0.375), 1), ((800, 600), (800, 600), 1.1),
                               ((800, 600), (800, 600), nil), ((800, 600), (800, 600), "1")] {
        let (browser, _, session) = plain()
        browser.shot = png(shot.0, shot.1).base64EncodedString()
        browser.size = size
        browser.view["zoom"] = zoom
        expect(session.run("picture h1").last == "DONE 3 OK")
        expect(session.run("point h1 10 10") == ["DONE 4 OBSCURED"])
        expect(browser.count("Input.") == 0 && browser.count("DOM.getNodeForLocation") == 0)
    }
    // The window must still show what the picture shows.
    for change in ["scrolled", "scrolled across", "wider", "taller", "zoomed", "document", "no document", "pinched"] {
        let (browser, _, session) = pictured()
        switch change {
        case "scrolled": browser.scroll = 1
        case "scrolled across": browser.across = 1
        case "wider": browser.size.width = 801
        case "taller": browser.size.height = 601
        case "zoomed": browser.view["zoom"] = 1.1
        case "document": browser.nodes[0]["backendDOMNodeId"] = 2
        case "no document": browser.nodes[0]["role"] = ["value": "generic"]
        default: browser.view["scale"] = 2
        }
        expect(session.run("point h1 10 10") == [change == "pinched" ? "DONE 4 OBSCURED" : "DONE 4 STALE"])
        expect(browser.count("Input.") == 0 && !session.over)
    }
    // A picture during which the page moved, or of which it cannot be told what it shows, is only to look at: also
    // when an earlier one could be clicked on.
    for change in ["scrolled", "document", "layout fails", "pinched", "no root", "two roots", "loose root", "odd root", "null parent"] {
        let (browser, seat, session) = pictured()
        switch change {
        case "scrolled": browser.hooks["Page.captureScreenshot"] = { browser, _ in browser.scroll = 5 }
        case "document": browser.hooks["Page.captureScreenshot"] = { browser, _ in browser.nodes[0]["backendDOMNodeId"] = 2 }
        case "layout fails": browser.fail = ["Page.getLayoutMetrics"]
        case "pinched": browser.view["scale"] = 2
        case "no root": browser.nodes[0]["role"] = ["value": "generic"]
        case "two roots": browser.nodes.append(ax("99", "RootWebArea", "Page", backend: 99, parent: nil))
        case "loose root": browser.nodes[0]["backendDOMNodeId"] = nil
        case "odd root": browser.nodes[0]["parentId"] = 7
        default: browser.nodes[0]["parentId"] = NSNull()
        }
        expect(session.run("picture h1") == ["PICTURE 800 600 /pictures/2.png", "DONE 4 OK"] && seat.kept.count == 2)
        // The last page state is steady: only the picture's own record decides.
        expect(session.run("point h1 10 10") == (change == "null parent" ? ["CLICKED", "DONE 5 OK"] : ["DONE 5 STALE"]))
        browser.hooks = [:]
        browser.fail = []
        browser.view["scale"] = 1
        browser.nodes.removeAll { $0["nodeId"] as? String == "99" }
        browser.nodes[0] = ax("1", "RootWebArea", "Page", backend: 1, parent: nil)
        expect(session.run("picture h1").last == "DONE 6 OK" && session.run("point h1 10 10") == ["CLICKED", "DONE 7 OK"])
    }
    // A picture that was not stored changes nothing: the earlier one is still the latest.
    for trouble in ["refused", "unstored", "no capture"] {
        let (browser, seat, session) = pictured()
        browser.shot = png(400, 300).base64EncodedString()
        if trouble == "refused" { browser.dom[8] = element("INPUT", 8, ["type", "password"]) }
        if trouble == "unstored" { seat.keeps = false }
        if trouble == "no capture" { browser.fail = ["Page.captureScreenshot"] }
        expect(session.run("picture h1").last?.hasSuffix("OK") == false)
        expect(session.run("point h1 700 500") == ["CLICKED", "DONE 5 OK"] && at(mouse(browser).last) == [700, 500])
    }
    // A connection that closes while a picture is measured ends the session, whatever else was read.
    do {
        let (browser, seat, session) = plain()
        browser.hooks["Page.getLayoutMetrics"] = { browser, _ in browser.closed = true }
        expect(session.run("picture h1") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over && seat.kept == [])
    }
    // Also when it closes in the look after the capture: the picture is there, and is not stored.
    do {
        let (browser, seat, session) = plain()
        browser.hooks["Page.getLayoutMetrics"] = { browser, _ in if browser.count("Page.getLayoutMetrics") == 2 { browser.closed = true } }
        expect(session.run("picture h1") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over)
        expect(browser.count("Page.captureScreenshot") == 1 && seat.kept == [])
    }
    // A picture that is removed because newer ones came is not clicked on any more; the newer ones are.
    do {
        let (browser, seat, session) = pictured()
        browser.order.append("T2")
        browser.pages["T2"] = ("https://example.com/two", nil)
        expect(session.run("hold https://example.com/two").first == "HELD h2")
        for _ in 1...7 { expect(session.run("picture h2").last?.hasSuffix("OK") == true) }
        expect(seat.dropped == [] && session.run("point h1 10 10") == ["CLICKED", "DONE 12 OK"])
        expect(session.run("picture h2").last == "DONE 13 OK" && seat.dropped == ["/pictures/1.png"])
        expect(session.run("point h1 10 10") == ["DONE 14 STALE"])
        browser.frameID = "T2"
        expect(session.run("point h2 10 10") == ["CLICKED", "DONE 15 OK"])
    }
    // What is in a frame is another document.
    for frame in ["F2", "", 7, nil] as [Any?] {
        let (browser, _, session) = pictured()
        browser.frameID = frame
        expect(session.run("point h1 10 10") == ["DONE 4 IN_FRAME"] && browser.count("Input.") == 0)
    }
    for owner in ["IFRAME", "frame", "OBJECT", "EMBED", "FENCEDFRAME", "PORTAL"] {
        for place in [70, 7] {
            let (browser, _, session) = pictured()
            browser.dom[place] = element(owner, place)
            expect(session.run("point h1 10 10") == ["DONE 4 IN_FRAME"] && browser.count("Input.") == 0)
        }
    }
    // Nothing at the spot.
    for hit in [nil, 0] as [Int?] {
        let (browser, _, session) = pictured()
        browser.hit = hit
        expect(session.run("point h1 10 10") == [hit == nil ? "DONE 4 OBSCURED" : "DONE 4 STALE"] && browser.count("Input.") == 0)
    }
    // Whatever would open a tab, at the spot or anywhere around it, and also through a label or an image map. It is
    // never opened instead, not even a link to the same site.
    let opening = [element("A", 0, ["href", "/more", "target", "_blank"]), element("AREA", 0, ["target", "x"]), element("FORM", 0, ["target", "_blank"]),
                   element("BUTTON", 0, ["formtarget", "_blank"]), element("INPUT", 0, ["type", "submit", "formtarget", "_blank"]),
                   element("INPUT", 0, ["type", "image", "form", "f"]), element("BUTTON", 0, ["form", "elsewhere"]),
                   element("LABEL", 0), element("LABEL", 0, ["for", "x"]), element("IMG", 0, ["usemap", "#m"])]
    for node in opening {
        for place in [70, 7] {
            let (browser, _, session) = pictured()
            browser.nodes[1]["properties"] = [["name": "url", "value": ["value": "https://example.com/more"]]]
            browser.dom[place] = node
            expect(session.run("point h1 10 10") == ["DONE 4 OPENS_TAB"])
            expect(browser.count("Input.") == 0 && browser.count("Target.createTarget") == 0 && !session.over)
        }
    }
    // The same kinds of element that stay in the tab are clicked.
    for node in [element("A", 7, ["href", "/more"]), element("FORM", 7, ["target", "_self"]), element("BUTTON", 7, ["type", "button", "form", "f"]),
                 element("CANVAS", 7), element("IMG", 7)] {
        let (browser, _, session) = pictured()
        browser.dom[7] = node
        expect(session.run("point h1 10 10") == ["CLICKED", "DONE 4 OK"])
    }
    // A spot whose surroundings cannot be followed to the top of the page proves nothing.
    for change in ["broken", "loop", "wrong top", "odd parent", "undescribed"] {
        let (browser, _, session) = pictured()
        switch change {
        case "broken": browser.nodes[1]["parentId"] = "nowhere"
        case "loop": browser.nodes[1]["parentId"] = "20"
        case "wrong top": browser.nodes[1]["parentId"] = nil
        // (The root's own number: only a shape that means "no parent" ends the walk.)
        case "odd parent": (browser.nodes[1]["parentId"], browser.nodes[1]["backendDOMNodeId"]) = (7, 1)
        default: browser.dom[7] = nil
        }
        expect(session.run("point h1 10 10") == ["DONE 4 STALE"])
        expect(browser.count("Input.") == 0 && !session.over)
    }
    // 256 steps are followed, not one more.
    for (steps, reply) in [(256, ["CLICKED", "DONE 4 OK"]), (257, ["DONE 4 OPENS_TAB"])] {
        let (browser, _, session) = pictured()
        for step in 1..<steps { browser.nodes.append(ax("d\(step)", "generic", parent: step == 1 ? "1" : "d\(step - 1)")) }
        browser.nodes.append(ax("deep", "Canvas", backend: 5, parent: "d\(steps - 1)"))
        browser.nodes.removeAll { $0["nodeId"] as? String == "5" }
        browser.hit = 5
        expect(session.run("point h1 10 10") == reply)
    }
    // A document inside the page (a frame's) is not a second page.
    do {
        let (browser, _, session) = plain()
        browser.nodes.insert(ax("99", "RootWebArea", "Framed", backend: 99, parent: "5"), at: 0)
        expect(session.run("picture h1").last == "DONE 3 OK" && session.run("point h1 10 10") == ["CLICKED", "DONE 4 OK"])
    }
    // A node `observe` does not list, because the page hides it from the tree, is still a place on the page.
    do {
        let (browser, _, session) = pictured()
        browser.hit = 5
        expect(session.run("point h1 10 10") == ["CLICKED", "DONE 4 OK"])
    }
    // The tab is proved again right before the mouse: a page that left while it was looked at gets nothing.
    for (change, outcome) in [("left", "LEFT_SITE"), ("closed", "TAB_GONE")] {
        let (browser, _, session) = pictured()
        browser.hooks["DOM.getNodeForLocation"] = { browser, _ in
            if change == "left" { browser.pages["T1"]?.url = "https://other.example/app" } else { browser.pages["T1"] = nil }
        }
        expect(session.run("point h1 10 10") == ["DONE 4 \(outcome)"] && browser.count("Input.") == 0)
    }
    // A closed connection is reported as that, also where a failure alone would be something milder.
    for method in ["DOM.getNodeForLocation", "DOM.describeNode", "Page.getLayoutMetrics"] {
        let (browser, _, session) = pictured()
        browser.hooks[method] = { browser, _ in browser.closed = true }
        expect(session.run("point h1 10 10") == ["DONE 4 CHROME_UNAVAILABLE"] && session.over && browser.count("Input.") == 0)
    }
    // A window that comes after the reply is closed like after any other click.
    do {
        let (browser, seat, session) = pictured()
        expect(session.run("point h1 10 10") == ["CLICKED", "DONE 4 OK"])
        seat.clock = 0.2
        popup(browser)
        seat.front = 45
        session.tick()
        expect(closedTabs(browser) == ["P1"] && seat.activated == [900] && session.over && session.verdict)
    }
}

// A tab whose page holds a frame of another site at 100,50, 300 by 200, taken as h2, listed, and with a picture of
// the tab. The next command is the sixth. The frame's nodes have the same numbers as the page's, as in Chrome.
func framed() -> (Browser, Browser, Seat, Session) {
    let (browser, seat, session) = plain()
    let inner = Browser()
    inner.nodes = [ax("1", "RootWebArea", "Game", backend: 1, parent: nil, children: ["2", "3", "4", "5"]),
                   ax("2", "button", "Go", backend: 7, children: ["20"]), ax("20", "StaticText", "Go", backend: 70, parent: "2"),
                   ax("3", "textbox", "Name", backend: 8), ax("4", "link", "Out", backend: 9, props: ["url": "https://play.example/out"]),
                   ax("5", "Canvas", "Board", backend: 5)]
    inner.dom = [1: element("#document", 1), 5: element("CANVAS", 5), 7: element("BUTTON", 7, [], children: [element("#text", 70)]),
                 8: element("INPUT", 8), 9: element("A", 9, ["target", "_blank"]), 70: element("#text", 70)]
    inner.frameID = "F1"
    inner.size = (300, 200)
    browser.inner = inner
    browser.frames = [["targetId": "F1", "type": "iframe", "url": "https://play.example/game?token=private", "parentFrameId": "T1", "title": "private"]]
    browser.dom[40] = element("IFRAME", 40)
    browser.nodes.append(ax("40", "Iframe", backend: 40))
    browser.hitAt = { x, y in (100..<400).contains(x) && (50..<250).contains(y) ? 40 : 70 }
    expect(session.run("frame h1 https://play.example/") == ["FRAMED h2", "DONE 3 OK"])
    expect(session.run("observe h2") == ["[1] button \"Go\"", "[2] textbox \"Name\"", "[3] link \"Out\"", "drawn canvas \"Board\"", "DONE 4 OK"])
    expect(session.run("picture h1") == ["PICTURE 800 600 /pictures/1.png", "DONE 5 OK"])
    return (browser, inner, seat, session)
}

func frameChecks() {
    func mouse(_ browser: Browser) -> [(String?, Fields)] {
        browser.sent.filter { $0.method == "Input.dispatchMouseEvent" }.map { ($0.session, $0.params) }
    }
    func pressed(_ browser: Browser) -> [Double?] { [mouse(browser).last?.1["x"] as? Double, mouse(browser).last?.1["y"] as? Double] }
    func steps(_ browser: Browser, from start: Int) -> [String] {
        browser.sent.dropFirst(start).map { ($0.session.map { $0 + " " } ?? "") + $0.method }
    }
    func frame(_ id: String, _ url: String, in parent: Any? = "T1", type: String = "iframe") -> Fields {
        var info: Fields = ["targetId": id, "type": type, "url": url]
        if let parent { info["parentFrameId"] = parent }
        return info
    }
    let every = ["observe h2", "click h2 1", "type h2 2 x", "key h2 Tab", "point h2 110 60"]

    // A site's printed name.
    expect(Origin("HTTPS://A.example:443/x?y#z")?.address == "https://a.example/" && Origin("https://a.example:8443/")?.address == "https://a.example:8443/")
    expect(Origin("http://127.0.0.1:8000/x")?.address == "http://127.0.0.1:8000/")

    // `observe` names the frames directly in the page by their site, before the page itself, and nothing else of them.
    do {
        let (browser, _, session) = plain()
        browser.frames = [frame("F2", "https://z.example/secret?private=1"), frame("F1", "https://play.example/private"), frame("F3", "https://z.example/"),
                          frame("F4", "https://nested.example/", in: "F1"), frame("F5", "https://loose.example/", in: nil),
                          frame("F6", "https://odd.example/", in: "T1", type: "other"), frame("F7", "about:blank"), frame("F8", "data:text/html,private")]
        expect(session.run("observe h1").prefix(4) == ["frame \"https://play.example/\"", "frame \"https://z.example/\"", "frame \"https://z.example/\"",
                                                       "[1] button \"Add one\""])
        browser.frames = (1...30).map { frame("F\($0)", "https://a\($0).example/") }
        expect(session.run("observe h1").filter { $0.hasPrefix("frame ") }.count == 20)
        // Frames are no tabs: they are not held by address, and new ones are no windows.
        browser.frames = [frame("F1", "https://play.example/game")]
        expect(session.run("hold https://play.example/game") == ["DONE 5 NOT_FOUND"])
        expect(session.run("click h1 1") == ["CLICKED", "DONE 6 OK"])
        browser.frames.append(["targetId": "F99", "type": "iframe", "url": "https://new.example/", "parentFrameId": "T1", "openerId": "T1"])
        expect(session.run("observe h1").last == "DONE 7 OK" && closedTabs(browser) == [])
    }

    // Taking one: the exchanges, and what is refused.
    do {
        let (browser, _, session) = plain()
        browser.inner = Browser()
        browser.frames = [frame("F1", "https://play.example/game"), frame("F2", "https://twice.example/a"), frame("F3", "https://twice.example/b"),
                          frame("F4", "https://nested.example/", in: "F1"), frame("F5", "https://other.example/", in: "T2"),
                          frame("F6", "https://play.example:8443/")]
        let start = browser.sent.count
        for bad in ["frame h1", "frame h1 https://play.example/game", "frame h1 https://play.example", "frame h1 https://play.example/a/", "frame h1 http://play.example/",
                    "frame h1 https://play.example:8443/", "frame h1 https://play.example/ x", "frame h2 https://play.example/", "frame 1 https://play.example/"] {
            expect(session.run(bad).last?.hasSuffix(" INVALID_REQUEST") == true)
        }
        expect(browser.sent.count == start)
        for (site, reply) in [("nested", "NOT_FOUND"), ("other", "NOT_FOUND"), ("none", "NOT_FOUND"), ("twice", "AMBIGUOUS")] {
            expect(session.run("frame h1 https://\(site).example/").last?.hasSuffix(" \(reply)") == true)
        }
        expect(browser.count("Target.attachToTarget") == 1)
        let took = browser.sent.count
        expect(session.run("frame h1 https://play.example/").first == "FRAMED h2")
        expect(steps(browser, from: took) == ["Target.getTargets", "Target.attachToTarget", "s-F1 Emulation.setFocusEmulationEnabled", "s-F1 Page.enable",
                                              "s-F1 Page.setInterceptFileChooserDialog"])
        expect(browser.last("Target.attachToTarget")?["targetId"] as? String == "F1")
        expect(session.run("frame h1 https://play.example/").last?.hasSuffix(" INVALID_REQUEST") == true)
        // A frame has no frames and no picture of its own.
        browser.frames.append(frame("F7", "https://deep.example/", in: "F1"))
        let after = browser.sent.count
        expect(session.run("frame h2 https://deep.example/").last?.hasSuffix(" INVALID_REQUEST") == true)
        expect(session.run("picture h2").last?.hasSuffix(" INVALID_REQUEST") == true && browser.sent.count == after)
        expect(session.run("observe h2").count == 1)
        // The tab must be there, on its site.
        browser.pages["T1"]?.url = "https://left.example/"
        expect(session.run("frame h1 https://nested.example/").last?.hasSuffix(" LEFT_SITE") == true)
    }
    // Eight handles, frames included.
    do {
        let (browser, _, _, session) = framed()
        for _ in 3...8 { expect(session.run("open https://example.com/n").first?.hasPrefix("OPENED") == true) }
        browser.frames.append(frame("F2", "https://two.example/"))
        expect(session.run("frame h1 https://two.example/") == ["DONE 12 INVALID_REQUEST"])
        expect(session.run("close h2") == ["RELEASED", "DONE 13 OK"] && session.run("frame h1 https://two.example/") == ["FRAMED h9", "DONE 14 OK"])
    }
    // A frame that cannot be set up is let go of, and none of it is kept.
    for method in ["Target.attachToTarget", "Emulation.setFocusEmulationEnabled", "Page.enable", "Page.setInterceptFileChooserDialog"] {
        let (browser, _, session) = plain()
        browser.inner = Browser()
        browser.frames = [frame("F1", "https://play.example/")]
        browser.fail = [method]
        expect(session.run("frame h1 https://play.example/") == ["DONE 3 INCOMPLETE"])
        expect(browser.count("Target.detachFromTarget") == (method == "Target.attachToTarget" ? 0 : 1) && closedTabs(browser) == [])
        browser.fail = []
        expect(session.run("observe h2") == ["DONE 4 INVALID_REQUEST"] && session.run("frame h1 https://play.example/") == ["FRAMED h2", "DONE 5 OK"])
    }

    // Nothing reaches a frame unless it still sits in its tab and both are on the site the operator named.
    for (change, outcome) in [("tab gone", "TAB_GONE"), ("tab left", "LEFT_SITE"), ("frame gone", "TAB_GONE"), ("frame left", "LEFT_SITE"),
                              ("moved", "TAB_GONE"), ("loose", "TAB_GONE"), ("a page", "TAB_GONE")] {
        func apply(_ browser: Browser) {
            switch change {
            case "tab gone": browser.pages["T1"] = nil
            case "tab left": browser.pages["T1"]?.url = "https://left.example/"
            case "frame gone": browser.frames = []
            case "frame left": browser.frames = [frame("F1", "https://left.example/")]
            case "moved": browser.frames = [frame("F1", "https://play.example/", in: "T2")]
            case "loose": browser.frames = [frame("F1", "https://play.example/", in: nil)]
            default: browser.frames = [frame("F1", "https://play.example/", type: "page")]
            }
        }
        for command in every {
            let (browser, _, _, session) = framed()
            apply(browser)
            let start = browser.sent.count
            expect(session.run(command) == ["DONE 6 \(outcome)"] && steps(browser, from: start) == ["Target.getTargets"] && !session.over)
        }
        // Again right before the input, after everything that was looked at.
        for (command, method) in [("click h2 1", "DOM.getFrameOwner"), ("point h2 110 60", "DOM.getFrameOwner"), ("type h2 2 x", "DOM.describeNode")] {
            let (browser, _, _, session) = framed()
            browser.hooks[method] = { browser, _ in apply(browser) }
            expect(session.run(command) == ["DONE 6 \(outcome)"] && browser.count("Input.") == 0)
        }
    }

    // Every command talks to the frame on its own channel; only where it sits is asked of the page.
    do {
        let (browser, inner, _, session) = framed()
        var start = browser.sent.count
        expect(session.run("observe h2").count == 5)
        expect(steps(browser, from: start) == ["Target.getTargets", "s-F1 Accessibility.getFullAXTree"])
        start = browser.sent.count
        expect(session.run("click h2 1") == ["CLICKED", "DONE 7 OK"])
        let place = ["s-T1 DOM.getFrameOwner", "s-T1 DOM.getBoxModel"]
        let above = ["s-F1 DOM.describeNode", "s-F1 DOM.describeNode"]
        let control = ["s-F1 Accessibility.getPartialAXTree", "s-F1 DOM.getContentQuads", "s-F1 Page.getLayoutMetrics", "s-F1 DOM.describeNode"], covered = place + ["s-T1 Page.getLayoutMetrics", "s-T1 DOM.getNodeForLocation"]
        let moved = ["Target.getTargets", "s-F1 Input.dispatchMouseEvent", "Target.getTargets"]
        let pressing = ["Target.getTargets", "s-F1 Input.dispatchMouseEvent", "s-F1 Input.dispatchMouseEvent", "Target.getTargets"]
        let checks = control + above + ["s-F1 DOM.getNodeForLocation"] + covered
        expect(steps(browser, from: start) == ["Target.getTargets", "s-F1 DOM.scrollIntoViewIfNeeded", "Target.getTargets"]
            + checks + moved + checks + pressing)
        expect(pressed(browser) == [30, 20] && browser.last("DOM.getNodeForLocation")?["x"] as? Int == 130 && browser.last("DOM.getNodeForLocation")?["y"] as? Int == 70)
        expect(browser.last("DOM.getFrameOwner")?["frameId"] as? String == "F1" && browser.last("DOM.getBoxModel")?["backendNodeId"] as? Int == 40)
        inner.hit = 5
        start = browser.sent.count
        expect(session.run("point h2 110 65") == ["CLICKED", "DONE 8 OK"])
        // (The first exchange is the window check still owed for the click before. It is the proof as well.)
        let pixel = ["s-T1 Page.getLayoutMetrics", "s-F1 Page.getLayoutMetrics"] + place
            + ["s-T1 Accessibility.getPartialAXTree", "s-F1 DOM.getNodeForLocation", "s-F1 Accessibility.getPartialAXTree"] + above + covered
        expect(steps(browser, from: start) == ["Target.getTargets"] + pixel + moved + pixel + pressing)
        expect(pressed(browser) == [10, 15])
        expect(session.run("type h2 2 hello") == ["TYPED", "DONE 9 OK"] && session.run("key h2 ArrowLeft") == ["PRESSED", "DONE 10 OK"])
        expect(browser.sent.filter { $0.method.hasPrefix("Input.") || $0.method == "DOM.focus" }.allSatisfy { $0.session == "s-F1" })
        // The tab under the frame is a place of its own.
        browser.hooks = [:]
        expect(session.run("point h1 10 10") == ["CLICKED", "DONE 11 OK"] && mouse(browser).last?.0 == "s-T1")
    }
    // Under the tab's name nothing in the frame is clicked, taken or not.
    do {
        let (browser, _, _, session) = framed()
        expect(session.run("point h1 110 60") == ["DONE 6 IN_FRAME"] && browser.count("Input.") == 0)
    }

    // Where a click lands, with the page, the frame or both scrolled, also by parts of a pixel, and on another display.
    for (corner, tab, frame, scale, given, spot, inFrame, onPage) in [
        ((100.0, 50.0), (0.0, 0.0), (0.0, 0.0), 1, (100, 50), (0.0, 0.0), (0, 0), [(100, 50)]),
        ((100, 50), (0, 0), (0, 0), 1, (399, 249), (299, 199), (299, 199), [(399, 249)]),
        ((100, 50), (0, 700), (0, 0), 1, (120, 80), (20, 30), (20, 30), [(120, 780)]),
        ((100, 50), (0, 0), (5, 900), 1, (120, 80), (20, 30), (25, 930), [(120, 80)]),
        ((100, 50), (3, 700), (5, 900), 2, (241, 161), (20, 30), (25, 930), [(123, 780)]),
        ((-40, -20), (40, 20), (0, 0), 1, (0, 0), (40, 20), (40, 20), [(40, 20)]),
        ((100.5, 50), (0, 0), (0, 0), 1, (120, 80), (20, 30), (20, 30), [(120, 80), (121, 80)]),
        ((100, 50.25), (0, 0), (0, 0.5), 1, (120, 80), (20, 30.5), (20, 31), [(120, 80), (120, 81)])] as
        [((Double, Double), (Double, Double), (Double, Double), Int, (Int, Int), (Double, Double), (Int, Int), [(Int, Int)])] {
        let (browser, inner, _, session) = framed()
        browser.box = [corner.0, corner.1, corner.0 + 300, corner.1, corner.0 + 300, corner.1 + 200, corner.0, corner.1 + 200]
        (browser.across, browser.scroll, inner.across, inner.scroll) = (tab.0, tab.1, frame.0, frame.1)
        browser.shot = png(800 * scale, 600 * scale).base64EncodedString()
        browser.hitAt = { _, _ in 40 }
        expect(session.run("picture h1").last == "DONE 6 OK")
        let start = browser.sent.count
        expect(session.run("point h2 \(given.0) \(given.1)") == ["CLICKED", "DONE 7 OK"])
        expect(near(pressed(browser)[0], spot.0) && near(pressed(browser)[1], spot.1))
        let hits = browser.sent.dropFirst(start).filter { $0.method == "DOM.getNodeForLocation" }
        expect(hits.first?.session == "s-F1" && hits.first?.params["x"] as? Int == inFrame.0 && hits.first?.params["y"] as? Int == inFrame.1)
        // (Twice the same: before the pointer goes there, and before the press.)
        let half = hits.count / 2, asked = Set(hits.dropFirst().prefix(half - 1).map { "\($0.params["x"]!) \($0.params["y"]!)" })
        let again = Set(hits.suffix(half - 1).map { "\($0.params["x"]!) \($0.params["y"]!)" })
        expect(half == onPage.count + 1 && hits.count == 2 * half && asked == Set(onPage.map { "\($0.0) \($0.1)" }) && again == asked)
        expect((0..<half).allSatisfy { hits[$0].session == ($0 == 0 ? "s-F1" : "s-T1") && hits[$0].session == hits[$0 + half].session })
    }
    // A pixel of the picture beside the frame is not in it, on any side, also where the frame's own border is drawn.
    for spot in ["99 60", "400 60", "110 49", "110 250"] {
        let (browser, _, _, session) = framed()
        browser.hitAt = { _, _ in 40 }
        expect(session.run("point h2 \(spot)") == ["DONE 6 OBSCURED"] && browser.count("Input.") == 0)
    }

    // The page must show the frame there, itself, upright, at its own size and inside the window.
    let upright = [100.0, 50, 400, 50, 400, 250, 100, 250]
    for (change, box) in [("cover", upright), ("nothing", upright), ("other document", upright), ("no document", upright), ("no owner", upright), ("odd owner", upright), ("no box", upright),
                          ("short", Array(upright.dropLast())), ("zoomed tab", upright), ("zoomed frame", upright), ("unknown zoom", upright), ("pinched tab", upright),
                          ("wider", [100, 50, 401, 50, 401, 250, 100, 250]), ("narrower", [100, 50, 399, 50, 399, 250, 100, 250]),
                          ("taller", [100, 50, 400, 50, 400, 251, 100, 251]), ("lower", [100, 50, 400, 50, 400, 249, 100, 249]),
                          ("scaled", [100, 50, 250, 50, 250, 150, 100, 150]), ("mirrored", [400, 50, 100, 50, 100, 250, 400, 250]),
                          ("turned over", [400, 250, 100, 250, 100, 50, 400, 50]), ("leaning left", [100.5, 50, 400, 50, 400, 250, 100, 250]),
                          ("leaning right", [100, 50, 400, 50, 400.5, 250, 100, 250]), ("leaning top", [100, 50, 400, 50.5, 400, 250, 100, 250]),
                          ("leaning bottom", [100, 50, 400, 50, 400, 250, 100, 250.5]), ("left of the window", [-31, 50, 269, 50, 269, 250, -31, 250]),
                          ("above the window", [100, -21, 400, -21, 400, 179, 100, 179]), ("right of it", [770, 50, 1070, 50, 1070, 250, 770, 250]),
                          ("below it", [100, 580, 400, 580, 400, 780, 100, 780])] {
        // (A place that a click in the frame looks up at 30,20, and a point at 110,60 at 10,10.)
        for command in ["click h2 1", "point h2 110 60"] {
            let beside = ["left of the window", "above the window", "right of it", "below it"].contains(change)
            if beside, command != "click h2 1" { continue }
            let (browser, inner, _, session) = framed()
            browser.hitAt = { _, _ in change == "cover" ? 70 : 40 }
            browser.box = change == "no box" ? nil : box
            switch change {
            case "nothing": (browser.hit, browser.hitAt) = (nil, nil)
            case "other document": browser.frameID = "F1"
            case "no document": browser.frameID = nil
            case "no owner": browser.owner = nil
            case "odd owner": browser.owner = "40"
            case "zoomed tab": browser.view["zoom"] = 1.1
            case "zoomed frame": inner.view["zoom"] = 1.1
            case "unknown zoom": inner.view["zoom"] = nil
            case "pinched tab": browser.view["scale"] = 2
            default: break
            }
            let reply = session.run(command)
            // (A point sees a zoomed page as another view than the picture's.)
            expect(reply == [command != "click h2 1" && change == "zoomed tab" ? "DONE 6 STALE" : "DONE 6 OBSCURED"])
            expect(browser.count("Input.") == 0 && !session.over)
        }
    }
    // Less than a pixel of difference is how Chrome rounds the frame's own size.
    do {
        let (browser, _, _, session) = framed()
        browser.box = [100, 50, 400.9, 50, 400.9, 249.1, 100, 249.1]
        expect(session.run("click h2 1") == ["CLICKED", "DONE 6 OK"])
    }
    // A cover that reaches only one of the pixels around the place is a cover.
    for side in 0..<4 {
        let (browser, _, _, session) = framed()
        browser.box = [100.5, 50.5, 400.5, 50.5, 400.5, 250.5, 100.5, 250.5]
        browser.hitAt = { x, y in (x - 130) + 2 * (y - 70) == side ? 70 : 40 }
        expect(session.run("click h2 1") == ["DONE 6 OBSCURED"] && browser.count("Input.") == 0)
    }

    // Something of another document over a control is a cover, also when its node has a number of the control's own.
    for other in ["F2", "", 7, nil] as [Any?] {
        for command in ["click h2 1", "click h1 1"] {
            let (browser, inner, _, session) = framed()
            if command == "click h2 1" { inner.frameID = other } else { browser.frameID = other }
            let start = browser.sent.count
            expect(session.run("observe h1").last == "DONE 6 OK" && session.run(command) == ["DONE 7 OBSCURED"])
            expect(browser.count("Input.") == 0 && browser.names(from: start).contains("DOM.getNodeForLocation"))
        }
    }

    // Inside the frame the rules of a page hold.
    do {
        let (browser, inner, _, session) = framed()
        inner.hit = 5
        expect(session.run("click h2 1") == ["DONE 6 OBSCURED"])
        // Not even a link to the frame's own site is opened as a tab: its page may have forbidden it to open any.
        expect(session.run("click h2 3") == ["DONE 7 OPENS_TAB"] && browser.count("Target.createTarget") == 0)
        inner.hit = 9
        expect(session.run("point h2 110 60") == ["DONE 8 OPENS_TAB"])
        (inner.hit, inner.frameID) = (5, "F2")
        expect(session.run("point h2 110 60") == ["DONE 9 IN_FRAME"])
        (inner.frameID, inner.dom[5]) = ("F1", element("IFRAME", 5))
        expect(session.run("point h2 110 60") == ["DONE 10 IN_FRAME"])
        inner.dom[8] = element("INPUT", 8, ["type", "password"])
        expect(session.run("type h2 2 x") == ["DONE 11 PROTECTED_FIELD"] && browser.count("Input.") == 0)
    }

    // A point needs the tab's latest picture to show this frame, where and as it is now.
    for change in ["frame scrolled", "tab scrolled", "frame's document", "tab's document", "frame resized", "frame moved", "taken after", "newer picture"] {
        let (browser, inner, _, session) = framed()
        var number = 6
        switch change {
        case "frame scrolled": inner.scroll = 1
        case "tab scrolled": browser.scroll = 1
        case "frame's document": (inner.nodes[0]["backendDOMNodeId"], inner.dom[2]) = (2, element("#document", 2))
        case "tab's document": browser.nodes[0]["backendDOMNodeId"] = 2
        case "frame resized": (inner.size.width, browser.box) = (290, [100, 50, 390, 50, 390, 250, 100, 250])
        case "frame moved": browser.box = [100, 51, 400, 51, 400, 251, 100, 251]
        case "taken after":
            expect(session.run("close h2").first == "RELEASED" && session.run("frame h1 https://play.example/").first == "FRAMED h3")
            number = 8
        default:
            // The frame's own record of the older picture does not count for the new one.
            inner.hooks["Page.getLayoutMetrics"] = { browser, _ in browser.inner!.scroll += 1 }
            expect(session.run("picture h1").last == "DONE 6 OK")
            inner.hooks = [:]
            number = 7
        }
        expect(session.run("point \(change == "taken after" ? "h3" : "h2") 110 60") == ["DONE \(number) STALE"] && browser.count("Input.") == 0)
        // The next picture serves again.
        expect(session.run("picture h1").last?.hasSuffix(" OK") == true)
        expect(session.run("point \(change == "taken after" ? "h3" : "h2") 110 60").first == "CLICKED")
    }
    // A frame that scrolls, moves or loads another document while the picture is taken is only to look at; the page is not.
    for change in ["scrolls", "moves", "reloads", "cannot be placed", "cannot be measured"] {
        let (browser, inner, _, session) = framed()
        browser.hooks["Page.captureScreenshot"] = { browser, _ in
            switch change {
            case "scrolls": inner.scroll = 5
            case "moves": browser.box = [101, 50, 401, 50, 401, 250, 101, 250]
            case "reloads": inner.nodes[0]["backendDOMNodeId"] = 2
            case "cannot be placed": browser.fail = ["DOM.getBoxModel"]
            default: inner.fail = ["Page.getLayoutMetrics"]
            }
        }
        expect(session.run("picture h1") == ["PICTURE 800 600 /pictures/2.png", "DONE 6 OK"])
        browser.fail = []
        inner.fail = []
        expect(session.run("point h2 110 60") == ["DONE 7 STALE"] && session.run("point h1 10 10") == ["CLICKED", "DONE 8 OK"])
    }

    // A picture shows the taken frames too, so what they hide counts, before and after the capture.
    for late in [false, true] {
        let (browser, inner, seat, session) = framed()
        func fill() {
            inner.nodes[3] = ax("3", "textbox", "Name", backend: 8, value: "hunter2")
            inner.dom[8] = element("INPUT", 8, ["type", "password"])
        }
        if late { browser.hooks["Page.captureScreenshot"] = { _, _ in fill() } } else { fill() }
        let start = browser.sent.count
        expect(session.run("picture h1") == ["DONE 6 PROTECTED_FIELD"] && seat.kept.count == 1)
        expect(browser.names(from: start).contains("Page.captureScreenshot") == late)
        expect(browser.sent.last?.session == "s-F1")
    }
    // One that now shows another site is not read; one that cannot be read refuses the picture; one that is gone is not in it.
    do {
        let (browser, inner, seat, session) = framed()
        browser.frames = [frame("F1", "https://left.example/")]
        var start = browser.sent.count
        expect(session.run("picture h1") == ["DONE 6 LEFT_SITE"] && !steps(browser, from: start).contains { $0.hasPrefix("s-F1") })
        browser.frames = [frame("F1", "https://play.example/")]
        inner.fail = ["Accessibility.getFullAXTree"]
        expect(session.run("picture h1") == ["DONE 7 INCOMPLETE"])
        inner.nodes[3] = ax("3", "textbox", "Name", backend: 8, value: "x")
        inner.fail = ["DOM.describeNode"]
        expect(session.run("picture h1") == ["DONE 8 INCOMPLETE"] && seat.kept.count == 1)
        browser.frames = []
        start = browser.sent.count
        expect(session.run("picture h1") == ["PICTURE 800 600 /pictures/2.png", "DONE 9 OK"] && !steps(browser, from: start).contains { $0.hasPrefix("s-F1") })
        inner.fail = []
        browser.frames = [frame("F1", "https://play.example/")]
        expect(session.run("point h2 110 60") == ["DONE 10 STALE"])
    }
    // A tab is not held back by the frames of another.
    do {
        let (browser, inner, _, session) = framed()
        inner.fail = ["Accessibility.getFullAXTree"]
        browser.order.append("T2")
        browser.pages["T2"] = ("https://example.com/two", nil)
        expect(session.run("hold https://example.com/two").first == "HELD h3" && session.run("picture h3").last == "DONE 7 OK")
        // Nor is a frame's picture kept past the eight that are stored.
        inner.fail = []
        for _ in 1...7 { expect(session.run("picture h3").last?.hasSuffix(" OK") == true) }
        expect(session.run("point h2 110 60") == ["DONE 15 STALE"])
    }
    // A closed connection is reported as that, and nothing is stored.
    for method in ["DOM.getFrameOwner", "DOM.getBoxModel"] {
        for command in ["picture h1", "click h2 1", "point h2 110 60"] {
            let (browser, _, seat, session) = framed()
            browser.hooks[method] = { browser, _ in browser.closed = true }
            expect(session.run(command) == ["DONE 6 CHROME_UNAVAILABLE"] && session.over && seat.kept.count == 1 && browser.count("Input.") == 0)
            let (late, _, second, other) = framed()
            late.hooks[method] = { browser, _ in if browser.count(method) == 4 { browser.closed = true } }
            if command == "picture h1" { expect(other.run(command) == ["DONE 6 CHROME_UNAVAILABLE"] && second.kept.count == 1) }
        }
    }

    // A window opened from the frame is closed whichever of the two Chrome names as its opener.
    for (opener, field) in [("F1", "openerId"), ("T1", "openerId"), ("F1", "openerFrameId"), ("T1", "openerFrameId")] {
        for command in ["click h2 1", "key h2 Enter", "type h2 2 x"] {
            let (browser, _, seat, session) = framed()
            expect(session.run(command).last == "DONE 6 OK")
            seat.clock = 0.2
            popup(browser, opener: nil)
            browser.pages["P1"] = nil
            browser.frames.append(["targetId": "P1", "type": "page", "url": "https://ads.example/", field: opener])
            seat.front = 45
            session.tick()
            expect(closedTabs(browser) == ["P1"] && seat.activated == [900] && session.over && session.verdict)
            expect(session.run("observe h2").last == "DONE 7 FOCUS_TAKEN")
        }
    }

    // Letting go: a frame before its tab, whether it answers or not, and nothing goes to it afterwards.
    for fails in [false, true] {
        let (browser, _, _, session) = framed()
        if fails { browser.fail = ["Target.detachFromTarget"] }
        var start = browser.sent.count
        expect(session.run("close h2") == ["RELEASED", "DONE 6 OK"] && steps(browser, from: start) == ["Target.detachFromTarget"])
        expect(browser.last("Target.detachFromTarget")?["sessionId"] as? String == "s-F1" && session.run("observe h2") == ["DONE 7 INVALID_REQUEST"])
        expect(session.run("frame h1 https://play.example/").first == "FRAMED h3")
        start = browser.sent.count
        expect(session.run("close h1") == (fails ? ["DONE 9 INCOMPLETE"] : ["RELEASED", "DONE 9 OK"]))
        expect(browser.sent.dropFirst(start).map { $0.params["sessionId"] as? String } == ["s-F1", "s-T1"])
        expect(session.run("observe h3") == ["DONE 10 INVALID_REQUEST"])
        // (The tab itself is kept when Chrome refuses, without its frame.)
        expect(session.run("observe h1").last == (fails ? "DONE 11 OK" : "DONE 11 INVALID_REQUEST"))
    }
    // The frames of one tab only; and a leave-page prompt of a frame that was let go is nobody's to answer.
    do {
        let (browser, _, _, session) = framed()
        expect(session.run("open https://example.com/n").first == "OPENED h3" && session.run("close h3").first == "CLOSED")
        expect(session.run("observe h2").last == "DONE 8 OK")
        browser.events["Target.detachFromTarget"] = [["method": "Page.javascriptDialogOpening", "sessionId": "s-F1", "params": ["type": "beforeunload"]]]
        expect(session.run("close h2") == ["RELEASED", "DONE 9 OK"] && browser.count("Page.handleJavaScriptDialog") == 0)
    }
    // (Four frames and four tabs: by chance they would hardly ever end in this order.)
    for ending in ["quit", "window"] {
        let (browser, _, seat, session) = framed()
        for number in 2...4 {
            browser.frames.append(frame("F\(number)", "https://f\(number).example/"))
            expect(session.run("frame h1 https://f\(number).example/").last?.hasSuffix(" OK") == true)
            expect(session.run("open https://example.com/n").last?.hasSuffix(" OK") == true)
        }
        browser.fail = ["Target.detachFromTarget"]
        let start = browser.sent.count
        if ending == "quit" { expect(session.run("quit") == ["DONE 12 OK"]) } else {
            expect(session.run("click h2 1") == ["CLICKED", "DONE 12 OK"])
            popup(browser)
            seat.clock = 0.2
            session.tick()
        }
        let ends = browser.sent.dropFirst(start).filter { ["Target.detachFromTarget", "Target.closeTarget"].contains($0.method) }
            .map { ($0.params["sessionId"] ?? $0.params["targetId"]) as! String }.filter { $0 != "P1" }
        expect(Set(ends.prefix(4)) == ["s-F1", "s-F2", "s-F3", "s-F4"] && Set(ends.suffix(4)) == ["s-T1", "N1", "N2", "N3"])
        expect(ends.count == 8 && session.over)
    }
    // On a lost connection it stops at once.
    for command in ["close h2", "close h1", "quit"] {
        let (browser, _, _, session) = framed()
        browser.closed = true
        let start = browser.sent.count
        expect(session.run(command) == ["DONE 6 CHROME_UNAVAILABLE"] && session.over && browser.sent.count == start + 1)
    }
}

func pictureChecks() {
    // The size of a PNG comes from its first chunk, and only from one that is shaped as it must be.
    expect(pngSize(png()).map { [$0.width, $0.height] } == [800, 600] && pngSize(png(20_000, 1, more: 9)) != nil)
    var odd = [png().prefix(32), Data(), Data("hello, this is certainly not a picture".utf8), png(0, 600), png(800, 0), png(20_001, 600), png(800, 20_001)]
    for (at, byte) in [(0, 0x88), (7, 0x0B), (11, 14), (8, 1), (12, 0x4A), (15, 0x54)] as [(Int, UInt8)] {
        var changed = png()
        changed[at] = byte
        odd.append(changed)
    }
    expect(odd.allSatisfy { pngSize($0) == nil })

    // The protected-field rule looks at every node, and counts what it cannot look up as protected.
    var asked = [Int]()
    func rule(_ nodes: [Fields], secret: Set<Int> = []) -> Bool {
        asked = []
        return (try? guarded(nodes) { asked.append($0); return secret.contains($0) }) ?? true
    }
    expect(!rule([]) && !rule([ax("1", "textbox", "Note", backend: 8, value: "x"), ax("2", "button", "Go", backend: 9)]) && asked == [8])
    expect(rule([ax("1", "textbox", "Code", backend: 8, value: "123456")], secret: [8]))
    expect(!rule([ax("1", "textbox", "Code", backend: 8), ax("2", "textbox", "Code", backend: 9, value: "")], secret: [8, 9]) && asked == [])
    // Not listed by `observe`, hidden from it, without a parent, far down the page: all the same here.
    expect(rule([ax("1", "textbox", "Code", backend: 8, value: "1", ignored: true)], secret: [8]))
    expect(rule((1...450).map { (number: Int) in ax("t\(number)", "StaticText", "line") } + [ax("x", "searchbox", "Code", backend: 8, parent: "nowhere", value: "1")], secret: [8]))
    // Whatever role the page gives the field.
    for role in ["textbox", "searchbox", "combobox", "spinbutton", "slider", "button", "listbox", "generic", "Date", ""] {
        expect(rule([ax("1", role, "Field", backend: 8, value: "1")], secret: [8]) && asked == [8])
        expect(rule([ax("1", role, "Field", value: "1")]) && asked == [])
    }
    // A value in a shape that is not understood is still a value. Only no value at all, and the one shape that
    // says "empty" with nothing beside it, are not.
    let deep: [String: Any] = ["type": "string", "value": "", "sources": [["value": ["type": "string", "value": "x"]]]]
    for (value, holds) in [(["type": "string", "value": ["a": 1]], true), (["type": "string", "value": [1]], true), ("loose", true), ("", true),
                           ([1], true), (7, true), (["type": "number", "value": 0], true), (["type": "boolean", "value": false], true),
                           (["type": "string", "value": "x"], true), ([String: Any](), true), (["raw": "x"], true), (["type": 7], true),
                           (["value": ""], true), (["type": "string", "other": "x"], true), (["type": 7, "value": ""], true),
                           (["type": "string", "value": NSNull(), "other": "x"], true), (deep, true),
                           (["type": "string", "value": ""], false), (["type": "string"], false),
                           (["type": "string", "value": NSNull()], false), (NSNull(), false)] as [(Any, Bool)] {
        var node = ax("1", "textbox", "Field", backend: 8)
        node["value"] = value
        expect(rule([node], secret: [8]) == holds && asked == (holds ? [8] : []))
    }
    let many = (1...41).map { (number: Int) in ax("f\(number)", "textbox", "Field", backend: number, value: "v") }
    expect(!rule(Array(many.prefix(40))) && asked.count == 40 && rule(many) && asked.count == 40)
    expect(!rule((1...20_000).map { (number: Int) in ax("n\(number)", "StaticText", "line") })
           && rule((1...20_001).map { (number: Int) in ax("n\(number)", "StaticText", "line") }))
    rejects(.incomplete) { _ = try guarded([ax("1", "textbox", "Note", backend: 8, value: "x")]) { _ in throw Outcome.incomplete } }

    // A picture: the tab and its fields are looked at, the capture is asked for with nothing but the format, both
    // looks are repeated, and only then is it stored. Nothing is sent to the page.
    do {
        let (browser, seat, session) = plain()
        seat.clock = 100
        let start = browser.sent.count
        expect(session.run("picture h1") == ["PICTURE 800 600 /pictures/1.png", "DONE 3 OK"])
        let look = ["Target.getTargets", "Accessibility.getFullAXTree", "DOM.describeNode", "Page.getLayoutMetrics"]
        expect(browser.names(from: start) == look + ["Page.captureScreenshot"] + look)
        let capture = browser.sent[start + 4]
        expect(capture.params.count == 1 && capture.params["format"] as? String == "png" && capture.session == "s-T1")
        expect(seat.kept == [png()] && seat.dropped == [] && session.watchEnd == nil && seat.activated == [])
        // The capture has 5 s; the looks before and after have the command's 15.
        expect(Array(browser.deadlines.suffix(9)) == [115, 115, 115, 115, 105, 115, 115, 115, 115])
    }
    // Near the end of a command's time the capture gets what is left, never more.
    do {
        let (browser, seat, session) = plain()
        seat.clock = 100
        browser.hooks["Accessibility.getFullAXTree"] = { _, _ in if seat.kept.isEmpty, seat.clock == 100 { seat.clock = 112 } }
        expect(session.run("picture h1").last == "DONE 3 OK")
        expect(Array(browser.deadlines.suffix(9)) == [Double](repeating: 115, count: 9))
    }
    // Refused before the capture is asked for: a protected field that holds a value, however it is marked, more
    // fields than are asked about, a field that cannot be asked about.
    for case_ in ["password", "one-time-code", "cc-number", "new-password", "ignored", "many", "no node", "unknown"] {
        let (browser, seat, session) = plain()
        switch case_ {
        case "password": browser.dom[8] = element("INPUT", 8, ["type", "PASSWORD"])
        case "ignored":
            browser.nodes.append(ax("90", "textbox", "Hidden", backend: 90, value: "1", ignored: true))
            browser.dom[90] = element("INPUT", 90, ["autocomplete", "one-time-code"])
        case "many": for extra in 0..<40 { browser.nodes.append(ax("m\(extra)", "textbox", "More", backend: 8, value: "v")) }
        case "no node": browser.nodes.append(ax("90", "textbox", "Loose", value: "1"))
        case "unknown": browser.nodes.append(ax("90", "textbox", "Loose", backend: 90, value: "1"))
        default: browser.dom[8] = element("INPUT", 8, ["type", "text", "autocomplete", "section-a " + case_])
        }
        // (A field Chrome cannot describe is not a stale element here: nobody named one.)
        expect(session.run("picture h1") == [case_ == "unknown" ? "DONE 3 INCOMPLETE" : "DONE 3 PROTECTED_FIELD"])
        expect(browser.count("Page.captureScreenshot") == 0 && seat.kept == [] && !session.over)
    }
    do {
        let (browser, _, session) = held()
        expect(session.run("picture h1") == ["DONE 3 PROTECTED_FIELD"] && browser.count("Page.captureScreenshot") == 0)
        // An empty protected field shows nothing.
        browser.nodes.removeAll { $0["nodeId"] as? String == "11" }
        browser.nodes.append(ax("11", "textbox", "Password", backend: 11))
        expect(session.run("picture h1").last == "DONE 4 OK")
    }
    // Refused after it: what came back is not a picture that can be stored. Nothing is stored, the session goes on.
    let exact = png(more: (16 << 20) - 33).base64EncodedString()
    expect(exact.utf8.count == 22_369_624)
    let wrong: [Any?] = [nil, 7, "", "not base64 at all!", String(png().base64EncodedString().dropLast(4)) + "\n" + "AAAA",
                         Data("hello, this is certainly not a picture".utf8).base64EncodedString(), png().prefix(32).base64EncodedString(),
                         png(0, 600).base64EncodedString(), png(20_001, 600).base64EncodedString(),
                         // One, two and three bytes more than 16 MiB: the first two make text of the same length.
                         png(more: (16 << 20) - 32).base64EncodedString(), png(more: (16 << 20) - 31).base64EncodedString(),
                         png(more: (16 << 20) - 30).base64EncodedString()]
    for shot in wrong {
        let (browser, seat, session) = plain()
        browser.shot = shot
        expect(session.run("picture h1") == ["DONE 3 INCOMPLETE"] && seat.kept == [] && !session.over)
        browser.shot = exact
        expect(session.run("picture h1") == ["PICTURE 800 600 /pictures/1.png", "DONE 4 OK"] && seat.kept.first?.count == 16 << 20)
    }
    for trouble in ["silent", "fail", "garbage"] {
        let (browser, seat, session) = plain()
        if trouble == "silent" { browser.silent = ["Page.captureScreenshot"] }
        if trouble == "fail" { browser.fail = ["Page.captureScreenshot"] }
        if trouble == "garbage" { browser.garbage = ["Page.captureScreenshot"] }
        let start = browser.sent.count
        expect(session.run("picture h1") == ["DONE 3 INCOMPLETE"] && seat.kept == [] && !session.over)
        expect(browser.names(from: start).last == "Page.captureScreenshot")
    }
    // What changed while the picture was taken: a value typed into a protected field, a page that went elsewhere,
    // a tab that closed. The picture is dropped unstored.
    for (change, outcome) in [("typed", "PROTECTED_FIELD"), ("left", "LEFT_SITE"), ("closed", "TAB_GONE")] {
        let (browser, seat, session) = plain()
        browser.hooks["Page.captureScreenshot"] = { browser, _ in
            if change == "typed" { browser.dom[8] = element("INPUT", 8, ["autocomplete", "one-time-code"]) }
            if change == "left" { browser.pages["T1"]?.url = "https://other.example/app" }
            if change == "closed" { browser.pages["T1"] = nil }
        }
        expect(session.run("picture h1") == ["DONE 3 \(outcome)"] && seat.kept == [] && browser.count("Page.captureScreenshot") == 1)
    }
    // A picture that cannot be stored is an answer, not an ending.
    do {
        let (_, seat, session) = plain()
        seat.keeps = false
        expect(session.run("picture h1") == ["DONE 3 UNSAFE_FOLDER"] && !session.over)
        seat.keeps = true
        expect(session.run("picture h1") == ["PICTURE 800 600 /pictures/1.png", "DONE 4 OK"])
    }
    // At most eight are kept: the ninth removes the first, but only once it is stored itself.
    do {
        let (_, seat, session) = plain()
        for _ in 1...8 { expect(session.run("picture h1").last?.hasSuffix("OK") == true) }
        expect(seat.dropped == [])
        seat.keeps = false
        expect(session.run("picture h1") == ["DONE 11 UNSAFE_FOLDER"] && seat.dropped == [])
        seat.keeps = true
        expect(session.run("picture h1").first == "PICTURE 800 600 /pictures/9.png" && seat.dropped == ["/pictures/1.png"])
        expect(session.run("picture h1").first == "PICTURE 800 600 /pictures/10.png" && seat.dropped == ["/pictures/1.png", "/pictures/2.png"])
        // And every ending removes what is left, once.
        expect(session.run("quit") == ["DONE 14 OK"])
        expect(seat.dropped == (1...10).map { "/pictures/\($0).png" })
        expect(session.run("picture h1") == ["DONE 15 CHROME_UNAVAILABLE"] && seat.dropped.count == 10)
    }
    for ending in ["quit", "end", "idle", "undelivered", "gone", "gone idle", "closed", "tick", "lost", "popup", "shutdown gone"] {
        let (browser, seat, session) = plain()
        expect(session.run("picture h1").last == "DONE 3 OK" && session.run("picture h1").last == "DONE 4 OK" && seat.dropped == [])
        switch ending {
        case "quit": expect(session.run("quit") == ["DONE 5 OK"])
        case "end": expect(pump(session, idleLimit: 600, now: { seat.clock }, next: scripted(seat, [{ .end }])))
        case "idle": expect(pump(session, idleLimit: 600, now: { seat.clock }, next: scripted(seat, [])))
        case "undelivered":
            expect(pump(session, idleLimit: 600, now: { seat.clock }, next: scripted(seat, [{ .line("observe h1", answer: { _ in false }) }])))
        case "gone":
            seat.running = false
            expect(session.run("observe h1") == ["DONE 5 CHROME_UNAVAILABLE"])
        case "gone idle": expect(!pump(session, idleLimit: nil, now: { seat.clock }, alive: { false }, next: scripted(seat, [])))
        case "closed":
            browser.closed = true
            expect(session.run("observe h1") == ["DONE 5 CHROME_UNAVAILABLE"])
        case "tick":
            expect(session.run("click h1 1").last == "DONE 5 OK")
            seat.running = false
            session.tick()
        case "lost": expect(!pump(session, idleLimit: nil, now: { seat.clock }, next: scripted(seat, [{ .lost }])))
        case "popup":
            expect(session.run("click h1 1").last == "DONE 5 OK")
            popup(browser)
            session.tick()
        default:
            seat.running = false
            rejects(.identity) { try session.shutdown() }
        }
        expect(session.over && seat.dropped == ["/pictures/1.png", "/pictures/2.png"])
    }
}

// `read` and `script`: one expression in a held page or frame.
func scriptChecks() {
    let tree = "Accessibility.getFullAXTree", list = "Target.getTargets", evaluate = "Runtime.evaluate", describe = "DOM.describeNode"
    func wrapped(_ expression: String, _ site: String = "https://example.com") -> String {
        "(() => { \"use strict\"; if (location.origin !== \"\(site)\") throw \"glide: another site\"; return (\n\(expression)\n) })()"
    }
    func raised(_ exception: Fields) -> Fields { ["result": ["type": "object"], "exceptionDetails": ["text": "Uncaught", "exception": exception]] }
    let secret = ax("11", "textbox", "Password", backend: 11, value: "hunter2")

    // Exactly what is asked of Chrome, between a proof with a look at the fields before and one after.
    for (word, acting) in [("read", false), ("script", true)] {
        let (browser, seat, session) = plain()
        seat.clock = 100
        let start = browser.sent.count
        expect(session.run("\(word) h1 document.title  + ' x'") == ["VALUE \"hi\"", "DONE 3 OK"])
        let look = [list, tree, describe]
        expect(browser.names(from: start) == look + (acting ? [list, evaluate, list] : [evaluate]) + look)
        let sent = browser.sent.first { $0.method == evaluate }!
        expect(sent.session == "s-T1" && Set(sent.params.keys) == ["expression", "returnByValue", "awaitPromise", "throwOnSideEffect", "timeout"])
        expect(sent.params["expression"] as? String == wrapped("document.title  + ' x'"))
        expect(sent.params["returnByValue"] as? Bool == true && sent.params["awaitPromise"] as? Bool == acting)
        expect(sent.params["throwOnSideEffect"] as? Bool == !acting && sent.params["timeout"] as? Int == 5000)
        // The evaluation gets 5 s of the command's 15, and the look after it has the rest again.
        let at = browser.sent.firstIndex { $0.method == evaluate }!
        expect(browser.deadlines[at] == 105 && browser.deadlines.last == 115)
        // Only a script is followed by the window check.
        expect((session.watchEnd != nil) == acting)
        expect(browser.count("Input.") == 0 && seat.activated.isEmpty)
    }
    // Less time left than 5 s: Chrome is told what is left.
    do {
        let (browser, seat, session) = plain()
        browser.hooks[tree] = { _, _ in seat.clock = 12; browser.hooks[tree] = nil }
        expect(session.run("read h1 1").last == "DONE 3 OK" && browser.last(evaluate)?["timeout"] as? Int == 3000)
    }
    // In a frame: its own channel, site and fields; a port that is not the usual one is part of the site.
    do {
        let (browser, inner, _, session) = framed()
        inner.answer = ["result": ["type": "number", "value": 7]]
        for word in ["read", "script"] {
            expect(session.run("\(word) h2 1").first == "VALUE 7")
            expect(browser.sent.last { $0.method == evaluate }.map { $0.session == "s-F1" && $0.params["expression"] as? String == wrapped("1", "https://play.example") } == true)
            inner.nodes.append(secret)
            inner.dom[11] = element("INPUT", 11, ["type", "password"])
            expect(session.run("\(word) h2 1").last?.hasSuffix(" PROTECTED_FIELD") == true)
            expect(session.run("\(word) h1 1").first == "VALUE \"hi\"")
            inner.nodes.removeLast()
        }
        browser.frames[0]["url"] = "https://other.example/"
        let start = browser.count(evaluate)
        expect(session.run("read h2 1").last?.hasSuffix(" LEFT_SITE") == true && session.run("script h2 1").last?.hasSuffix(" LEFT_SITE") == true)
        expect(browser.count(evaluate) == start)
        let (fixture, _, local) = world()
        fixture.pages["T1"] = ("http://127.0.0.1:8000/x/", nil)
        fixture.nodes = []
        expect(local.run("hold http://127.0.0.1:8000/x/").last == "DONE 1 OK" && local.run("read h1 1").last == "DONE 2 OK")
        expect(fixture.last(evaluate)?["expression"] as? String == wrapped("1", "http://127.0.0.1:8000"))
    }

    // Names of the places where sign-ins are kept, in any case, and escapes that could spell them.
    do {
        let (browser, _, session) = plain()
        let start = browser.sent.count
        var number = 2
        for bad in ["document.cookie", "document.COOKIE", "cookieStore.getAll()", "localStorage.length", "window['LocalStorage']", "sessionStorage", "indexedDB.databases()",
                    "caches.keys()", "fetch('/x', {credentials: 'include'})", #"document["\u0063ookie"]"#, #"document["\x63ookie"]"#] {
            for word in ["read", "script"] {
                number += 1
                expect(session.run("\(word) h1 \(bad)") == ["DONE \(number) PROTECTED_STORE"])
            }
        }
        expect(browser.sent.count == start && !namesStore("document.querySelector('.cache').innerText + /\\d+/.source"))
    }

    // The page's own check of where it is counts more than the proof before it, and is told apart from other errors.
    for word in ["read", "script"] {
        let (browser, _, session) = plain()
        browser.answer = raised(["type": "string", "value": "glide: another site"])
        expect(session.run("\(word) h1 1") == ["DONE 3 LEFT_SITE"])
        // The same words as the text of an error are the page's.
        browser.answer = raised(["type": "object", "description": "Error: glide: another site\n    at <anonymous>:3:7"])
        expect(session.run("\(word) h1 1") == ["ERROR \"Error: glide: another site\"", "DONE 4 SCRIPT_FAILED"])
    }

    // A protected value: before it, nothing runs. After it, nothing of the answer is seen, neither value nor error.
    let failed = raised(["type": "object", "description": "Error: hunter2"])
    for (word, acting) in [("read", false), ("script", true)] {
        for answer in [["result": ["type": "string", "value": "hunter2"]], failed] {
            let (browser, _, session) = held()
            browser.answer = answer
            expect(session.run("\(word) h1 1") == ["DONE 3 PROTECTED_FIELD"] && browser.count(evaluate) == 0)
            browser.nodes.removeAll { $0["nodeId"] as? String == "11" }
            browser.hooks[evaluate] = { page, _ in page.nodes.append(secret) }
            let failure = answer["exceptionDetails"] != nil
            expect(session.run("\(word) h1 1") == (!acting ? ["DONE 4 PROTECTED_FIELD"] : failure ? ["ERROR \"withheld\"", "DONE 4 SCRIPT_FAILED"]
                                                            : ["VALUE withheld", "DONE 4 OK"]))
        }
        // The page went elsewhere, is gone, or cannot be read afterwards.
        for (after, outcome) in [({ $0.pages["T1"] = ("https://other.example/", nil) }, "LEFT_SITE"), ({ $0.pages["T1"] = nil }, "TAB_GONE"),
                                 ({ $0.fail = ["Accessibility.getFullAXTree"] }, "INCOMPLETE")] as [((Browser) -> Void, String)] {
            let (browser, _, session) = plain()
            browser.hooks[evaluate] = { page, _ in after(page) }
            expect(session.run("\(word) h1 1") == (acting ? ["VALUE withheld", "DONE 3 OK"] : ["DONE 3 \(outcome)"]))
        }
        // Before it, each of these stops both.
        let (browser, _, session) = plain()
        browser.fail = [tree]
        expect(session.run("\(word) h1 1") == ["DONE 3 INCOMPLETE"] && browser.count(evaluate) == 0)
        browser.fail = []
        browser.pages["T1"] = ("https://other.example/", nil)
        expect(session.run("\(word) h1 1") == ["DONE 4 LEFT_SITE"] && browser.count(evaluate) == 0)
    }
    // The proof is the last exchange before a script: a page that left during the look gets none.
    do {
        let (browser, _, session) = plain()
        browser.hooks[tree] = { page, _ in page.pages["T1"] = ("https://other.example/", nil) }
        expect(session.run("script h1 1") == ["DONE 3 LEFT_SITE"] && browser.count(evaluate) == 0)
    }
    // A lost connection is never a withheld answer.
    for word in ["read", "script"] {
        for method in [evaluate, tree] {
            let (browser, _, session) = plain()
            browser.hooks[evaluate] = { page, _ in if method == evaluate { page.closed = true } else { page.hooks[tree] = { late, _ in late.closed = true } } }
            browser.answer = failed
            expect(session.run("\(word) h1 1") == ["DONE 3 CHROME_UNAVAILABLE"] && session.over)
        }
    }
    // Chrome refuses or does not answer: the session goes on.
    for word in ["read", "script"] {
        let (browser, _, session) = plain()
        browser.fail = [evaluate]
        expect(session.run("\(word) h1 1") == ["DONE 3 INCOMPLETE"])
        browser.fail = []
        browser.silent = [evaluate]
        expect(session.run("\(word) h1 1") == ["DONE 4 INCOMPLETE"])
        browser.silent = []
        expect(session.run("\(word) h1 1") == ["VALUE \"hi\"", "DONE 5 OK"])
        for (number, odd) in ([["result": ["type": "symbol"]], ["result": "x"], [:]] as [Fields]).enumerated() {
            browser.answer = odd
            expect(session.run("\(word) h1 1") == ["DONE \(number + 6) INCOMPLETE"])
        }
    }

    // A window that a script opens: closed, focus handed back, the session over, no answer. The same for one that
    // comes while the fields are looked at.
    for late in [false, true] {
        let (browser, seat, session) = plain()
        let open: (Browser, Fields) -> Void = { page, _ in popup(page); seat.front = chromeID.pid; page.hooks = [:] }
        browser.hooks[evaluate] = late ? { page, _ in page.hooks[tree] = open } : open
        let reply = session.run("script h1 window.open('/x')")
        if late {
            expect(reply.last == "DONE 3 OK")
            session.tick()
            expect(session.run("observe h1") == ["FOCUS RESTORED", "DONE 4 FOCUS_TAKEN"])
        } else {
            expect(reply == ["FOCUS RESTORED", "DONE 3 FOCUS_TAKEN"])
        }
        expect(closedTabs(browser).contains("P1") && seat.activated == [900] && session.over)
    }
    do {
        let (browser, seat, session) = plain()
        browser.hooks[evaluate] = { page, _ in
            var seen = 0
            page.hooks[list] = { page, _ in seen += 1; if seen == 2 { popup(page); seat.front = chromeID.pid } }
        }
        expect(session.run("script h1 1") == ["FOCUS RESTORED", "DONE 3 FOCUS_TAKEN"] && session.over)
    }
    // A prompt that a script shows is dismissed as always.
    do {
        let (browser, _, session) = plain()
        browser.events[evaluate] = [["method": "Page.javascriptDialogOpening", "sessionId": "s-T1", "params": ["type": "confirm"]]]
        expect(session.run("script h1 confirm('x')") == ["VALUE \"hi\"", "DIALOG_DISMISSED", "DONE 3 OK"])
        expect(browser.last("Page.handleJavaScriptDialog")?["accept"] as? Bool == false)
    }

    // Errors: the first line, quoted, without tokens (removed before the cut).
    do {
        let (browser, _, session) = plain()
        let token = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
        let long = String(repeating: "x", count: 100) + " "
        for (number, (exception, line)) in ([(["type": "object", "description": "EvalError: Possible side-effect in debug-evaluate\n    at private"], "EvalError: Possible side-effect in debug-evaluate"),
                                             (["type": "string", "value": "a \"b\"\nDONE 3 OK"], "a \\\"b\\\""), (["type": "number", "value": 3], "exception"), ([:], "exception"), (["description": ""], ""),
                                             (["description": long + token], long + "protected"), (["description": "Bearer abcdefghij0123456789"], "Bearer protected")] as [(Fields, String)]).enumerated() {
            browser.answer = raised(exception)
            expect(session.run("read h1 1") == ["ERROR \"\(line)\"", "DONE \(number + 3) SCRIPT_FAILED"])
        }
        browser.answer = ["exceptionDetails": ["text": "Uncaught"]]
        expect(session.run("script h1 1") == ["ERROR \"exception\"", "DONE 10 SCRIPT_FAILED"])
    }

    // Values, as they come over the wire.
    func value(_ text: String) -> [String]? { shown(try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! Fields) }
    func same(_ text: String, _ printed: String? = nil) { expect(value("{\"type\":\"x\",\"value\":\(text)}") == ["VALUE \(printed ?? text)"]) }
    for text in ["1", "0", "-3", "0.1", "1.5", "true", "false", "null", "\"\"", "\"a/b é 😀\"", "[]", "{}", "[1,[true,null,\"x\"],{\"a\":0.25}]", "9007199254740991",
                 "0.30000000000000004", "[-1234.56,99.9]", "1.7976931348623157e+308"] { same(text) }
    same("5e-324", "4.9406564584124654e-324")
    same("{\"b\":1,\"a\":{\"d\":2,\"c\":3}}", "{\"a\":{\"c\":3,\"d\":2},\"b\":1}")
    for odd in ["NaN", "-0", "Infinity", "-Infinity", "10n", "-10n"] { expect(value("{\"type\":\"x\",\"unserializableValue\":\"\(odd)\"}") == ["VALUE \(odd)"]) }
    for odd in ["", "x", "10", "n", "NaN NaN", "10n\\nDONE 1 OK", "+1n"] { expect(value("{\"type\":\"x\",\"unserializableValue\":\"\(odd)\"}") == nil) }
    expect(shown(["type": "bigint", "unserializableValue": String(repeating: "7", count: 30_000) + "n"]) == ["VALUE " + String(repeating: "7", count: 20_000), "TRUNCATED"])
    expect(value("{\"type\":\"undefined\"}") == ["VALUE undefined"] && value("{\"type\":\"function\"}") == nil && value("{}") == nil)
    // One line, whatever the text holds, and nothing that cannot be seen.
    same("\"a\\nDONE 3 OK\\r\\t\\u2028\\u2029\"", "\"a\\nDONE 3 OK\\r\\t\\u2028\\u2029\"")
    same("\"\\u200b\\u0085\\u007f\\u202e\\udb40\\udc01\"")
    expect(value("{\"value\":{\"\\u202ea\":1}}") == ["VALUE {\"\\u202ea\":1}"])
    // The cut, counted on what is printed, and the limit.
    func long(_ count: Int, _ mark: String = "x") -> [String]? { shown(["value": String(repeating: mark, count: count)]) }
    expect(long(19_998)?.count == 1 && long(19_998)?[0].count == 20_006)
    expect(long(19_999) == ["VALUE \"" + String(repeating: "x", count: 19_999), "TRUNCATED"])
    expect(long(4000, "\u{200B}")?.last == "TRUNCATED" && long(4000, "\u{200B}")?[0].count == 20_006 && long(3000, "\u{200B}")?.count == 1)
    expect(long(100_000, "\u{301}")?.last == "TRUNCATED" && long(100_000, "\u{301}")?[0].unicodeScalars.count == 20_006)
    // However deep a page nests its answer, also through text that is itself JSON, the look for secrets stays shallow.
    func boxed(_ levels: Int, _ inside: Any) -> Any { (0..<levels).reduce(inside) { value, _ in [value] } }
    expect(shown(["value": boxed(100, 1)]) == ["VALUE " + String(repeating: "[", count: 100) + "1" + String(repeating: "]", count: 100)])
    expect(shown(["value": boxed(101, 1)]) == ["VALUE " + String(repeating: "[", count: 100) + "\"protected\"" + String(repeating: "]", count: 100)])
    expect(shown(["value": (0..<101).reduce(1 as Any) { value, _ in ["a": value] }])?[0].contains("{\"a\":\"protected\"}") == true)
    let layers = (0..<3).reduce("1") { text, _ in
        String(decoding: try! JSONSerialization.data(withJSONObject: boxed(40, text)), as: UTF8.self)
    }
    expect(shown(["value": layers])?[0].contains("protected") == true)
    func text(_ levels: Int, _ inside: String) -> String {
        String(repeating: "[", count: levels) + inside + String(repeating: "]", count: levels)
    }
    for deep in [100, 600, 200_000] { expect(shown(["value": text(deep, "{\"password\":\"hunter2\"}")]) == ["VALUE \"protected\""]) }
    expect(shown(["value": text(99, "{\"password\":\"hunter2\"}")])?[0].contains("{\\\"password\\\":\\\"protected\\\"}") == true)
    expect(shown(["value": [text(100, "1")]]) == ["VALUE [\"protected\"]"] && shown(["value": [text(99, "1")]]) == ["VALUE [\"\(text(99, "1"))\"]"])
    // A text that ends in an escaped backslash is over at its quote, and objects count like lists.
    for deep in [99, 600] {
        let objects = String(repeating: "{\"a\":", count: deep) + "{\"password\":\"hunter2\"}" + String(repeating: "}", count: deep)
        expect(shown(["value": "[\"\\\\\",\(objects)]"]) == ["VALUE \"protected\""])
    }
    // Brackets inside quoted text, also after an escaped quote, and side by side do not count.
    let flat = "[\"\\\"" + String(repeating: "[", count: 200) + "\"" + String(repeating: ",[]", count: 200) + "]"
    expect(withoutSecrets(flat) as? String == flat)
    expect(long((4 << 20) - 1) == nil && long((4 << 20) - 2)?.last == "TRUNCATED")

    // What its own name, or its shape, says is a secret.
    let mark = "\"protected\""
    for key in ["password", "userPassword", "passwd", "PASS-PHRASE", "client_secret", "Mnemonic", "seed phrase", "seed.phrase"] {
        same("{\"\(key)\":\"x\"}", "{\"\(key)\":\(mark)}")
        same("{\"\(key)\":1234}", "{\"\(key)\":\(mark)}")
        same("{\"\(key)\":[\"one\",{\"word\":\"two\"}]}", "{\"\(key)\":[\(mark),{\"word\":\(mark)}]}")
        same("{\"\(key)\":true}")
        same("{\"\(key)\":\"\"}")
        same("{\"\(key)\":null}")
    }
    for key in ["accessToken", "token", "Cookie", "sessionId", "session_key", "Authorization", "api-key", "apiKey", "private_key", "csrf", "X-XSRF", "jwt", "bearer"] {
        same("{\"\(key)\":\"0123456789abcdef\"}", "{\"\(key)\":\(mark)}")
        same("{\"\(key)\":\"0123456789abcde\"}")
        same("{\"\(key)\":{\"name\":\"0123456789abcdef\"}}")
        same("{\"\(key)\":1234567890123456}")
    }
    same("{\"key\":\"0123456789abcdef\",\"note\":\"0123456789abcdef\",\"session\":\"0123456789abcdef\"}")
    let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
    same("\"\(jwt)\"", mark)
    same("[\"a \(jwt) b\",\"x_\(jwt)\",\"\(jwt).abc.def\"]", "[\"a protected b\",\(mark),\(mark)]")
    same("{\"\(jwt)\":1}", "{\(mark):1}")
    same("\"eyJhbGciOiJub25lIn0.eyJzdWIiOiIxMjM0In0.\"", mark)
    same("\"play.some-long-name.another-long-name.example eyJ eyJhbGciOiJIUzI1NiJ9\"")
    same("[\"eyJhbGciOiJIUzI1NiJ9.short.dozjgNryP4J3\",\"eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0\",\"abcdefghijkl.abcdefghijkl.abcdefghijkl\"]")
    same("\"authorization: Bearer abcdefghij012345\"", "\"authorization: Bearer protected\"")
    same("\"BEARER:abcdefghij012345==, more\"", "\"BEARER:protected, more\"")
    same("\"bearer of good news, bearer abcdefghij01234\"")
    // Text that is itself JSON, up to four deep; deeper than that it is not shown. Untouched text stays as it was.
    func nested(_ depth: Int, _ inner: String) -> String {
        (0..<depth).reduce(inner) { text, _ in String(decoding: try! JSONSerialization.data(withJSONObject: ["a": text], options: .withoutEscapingSlashes), as: UTF8.self) }
    }
    for depth in 1...6 {
        let shownText = shown(["value": nested(depth, "{\"password\":\"hunter2\"}")])!.joined()
        expect(!shownText.contains("hunter2") && shownText.contains("protected"))
        expect(shown(["value": nested(depth, "{\"note\":\"hunter2\"}")])!.joined().contains("hunter2") == (depth < 4))
    }
    same("\"{ \\\"b\\\": 1,  \\\"a\\\": 2 }\"")
    same("\" [{\\\"token\\\":\\\"0123456789abcdef\\\"}]\"", "\"[{\\\"token\\\":\\\"protected\\\"}]\"")
    same("\"{not json: password}\"")
    // Long text without a break takes no long time, and a token after it is still found.
    let began = ProcessInfo.processInfo.systemUptime
    let run = String(repeating: "eyJx", count: 500_000)
    same("\"\(run) \(jwt)\"".replacingOccurrences(of: run, with: "eyJx.\(jwt)?t=\(jwt)&"), "\"eyJx.protected?t=protected& protected\"")
    same("\"bearer, abcdefghij0123456789 bearer é abcdefghij0123456789\"")
    expect(withoutTokens(run + " " + jwt).hasSuffix("x protected") && withoutTokens(String(repeating: "bearer ", count: 200_000)).hasPrefix("bearer bearer"))
    expect(withoutTokens(String(repeating: "a.", count: 500_000)).count == 1_000_000)
    expect(ProcessInfo.processInfo.systemUptime - began < 20)
}
