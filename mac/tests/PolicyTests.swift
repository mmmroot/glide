import ApplicationServices
import Foundation
import Security

func rejects(_ expected: Outcome, file: StaticString = #fileID, line: UInt = #line, _ test: () throws -> Void) {
    do { try test(); fatalError("accepted invalid evidence, \(file):\(line)") }
    catch let reason as Outcome { precondition(reason == expected, "\(file):\(line)") }
    catch { fatalError("unexpected error, \(file):\(line)") }
}

func expect(_ holds: Bool, file: StaticString = #fileID, line: UInt = #line) { precondition(holds, "\(file):\(line)") }

// A scripted Chrome for the tabs sequence. `change` runs once, just before closure call number `at`.
final class World {
    var identity = 1
    var failure: Outcome?
    var order: [UInt64] = [10, 20]
    var tabs: [UInt64: [UInt64: String]]
    var active: [UInt64: UInt64] = [10: 1, 20: 3]
    var calls = 0
    var at = -1
    var change: (World) -> Void = { _ in }
    let url: URL

    init(_ url: URL) {
        self.url = url
        let other = "https://example.org/other"
        // Window 10 holds a selected match and a different-case near miss; window 20 holds a background match.
        tabs = [10: [1: url.absoluteString, 2: url.absoluteString.uppercased()],
                20: [3: other, 4: url.absoluteString]]
    }

    private func tick() {
        if calls == at { change(self) }
        calls += 1
    }

    var truth: [TabState] {
        order.flatMap { window in
            (tabs[window] ?? [:]).filter { $0.value == url.absoluteString }
                .map { TabState(tab: $0.key, selected: active[window] == $0.key) }
        }.sorted { $0.tab < $1.tab }
    }

    func run() throws -> (Int, [TabState]) {
        try stableTabs(
            stamp: { self.tick(); if let failure = self.failure { throw failure }; return self.identity },
            windows: { _ in self.tick(); return self.order },
            matches: { _, window in
                self.tick()
                guard let open = self.tabs[window] else { throw Outcome.moved }
                // Chrome's own test ignores letter case; the exact check must remove the near miss.
                let loose = open.filter { $0.value.lowercased() == self.url.absoluteString.lowercased() }.keys.sorted()
                return try exactMatches(loose, url: self.url) { tab in
                    self.tick()
                    guard let address = self.tabs[window]?[tab] else { throw Outcome.moved }
                    return address
                }
            },
            selected: { _, window in
                self.tick()
                guard let tab = self.active[window] else { throw Outcome.moved }
                return tab
            },
            pause: { self.tick() })
    }
}

func reply(_ value: NSAppleEventDescriptor?, error: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
    let code = ChromeEvent.code
    let event = NSAppleEventDescriptor(eventClass: code("aevt"), eventID: code("ansr"), targetDescriptor: nil,
                                       returnID: AEReturnID(kAutoGenerateReturnID),
                                       transactionID: AETransactionID(kAnyTransactionID))
    if let value { event.setParam(value, forKeyword: code("----")) }
    if let error { event.setParam(error, forKeyword: code("errn")) }
    return event
}

func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
    let list = NSAppleEventDescriptor.list()
    for item in items { list.insert(item, at: 0) }
    return list
}

func field(_ specifier: NSAppleEventDescriptor?, _ key: String) -> NSAppleEventDescriptor? {
    specifier?.coerce(toDescriptorType: ChromeEvent.code("reco"))?.forKeyword(ChromeEvent.code(key))
}

func tabChecks() throws {
    let raw = "https://example.org/g/Demo"
    let url = try publicAddress(raw)
    let time = Date(timeIntervalSinceReferenceDate: 788_000_000.25)
    let chrome = ProcessIdentity(pid: 45, launch: time, bundle: URL(fileURLWithPath: "/test.app"))

    // Commands are exclusive and share the public address grammar.
    guard case let .tabs(asked) = try Command(["tabs", raw]), asked == url else { fatalError("tabs") }
    let ref = TabRef(chrome, tab: 4)
    precondition(ref.text == "g1-45-41c77bf680200000-4")
    guard case let .tab(parsed, again) = try Command(["tab", ref.text, raw]),
          parsed == ref, again == url else { fatalError("tab") }
    guard case .observe = try Command([raw, "--title", "Game"]) else { fatalError("observe") }
    for bad in [["tabs"], ["tabs", raw, raw], ["tabs", "--open", raw], ["tabs", raw + "?q"], ["tabs", "http://example.org/"],
                ["tabs", "https://example.org/a\"b"], ["tab", ref.text], ["tab", raw, raw], ["tab", ref.text, raw, "--title"],
                ["--open", "tabs", raw], ["tab", ref.text, raw + "#x"], ["--tabs", raw]] {
        rejects(.arguments) { _ = try Command(bad) }
    }
    for bad in ["", "g1-45-41c77bf680200000", "g2-45-41c77bf680200000-4", "g1-045-41c77bf680200000-4",
                "g1-0-41c77bf680200000-4", "g1-45-41C77BF680200000-4", "g1-45-41c77bf68020000-4",
                "g1-45-41c77bf680200000-04", "g1-45-41c77bf680200000-1234567890123456789",
                "g1-99999999999-41c77bf680200000-4", "g1-45-41c77bf680200000-4-1", " g1-45-41c77bf680200000-4",
                "g1-45-41c77bf680200000-4\n", "g1--45-41c77bf680200000-4"] {
        rejects(.arguments) { _ = try TabRef(bad) }
    }
    expect(try TabRef(ref.text) == ref && TabRef("g1-45-0000000000000000-0").text == "g1-45-0000000000000000-0")
    for (text, value) in [("0", UInt64(0)), ("7", 7), ("123456789012345678", 123_456_789_012_345_678)] {
        precondition(canonicalID(text) == value)
    }
    for text in ["", "01", "-1", "1.0", "1 ", "+1", "١", "1234567890123456789", "true"] {
        precondition(canonicalID(text) == nil)
    }

    // The only event is a read addressed to one process, sent without interaction or layer switching.
    let code = ChromeEvent.code
    let event = ChromeEvent.get(ChromeEvent.candidates(window: 10, url: url), pid: 45)
    precondition(event.eventClass == code("core") && event.eventID == code("getd"))
    let target = event.attributeDescriptor(forKeyword: code("addr"))
    precondition(target?.descriptorType == code("kpid")
                 && target?.data.withUnsafeBytes { $0.loadUnaligned(as: pid_t.self) } == 45)
    precondition(ChromeEvent.options == [.waitForReply, .neverInteract] && !ChromeEvent.options.contains(.canSwitchLayer))
    let ids = event.paramDescriptor(forKeyword: code("----"))
    precondition(field(ids, "want")?.typeCodeValue == code("prop") && field(ids, "seld")?.typeCodeValue == code("ID  "))
    let tabs = field(ids, "from")
    precondition(field(tabs, "want")?.typeCodeValue == code("CrTb") && field(tabs, "form")?.enumCodeValue == code("test"))
    let test = field(tabs, "seld")
    precondition(field(test, "relo")?.enumCodeValue == code("=   ") && field(test, "obj2")?.stringValue == raw)
    precondition(field(field(test, "obj1"), "seld")?.typeCodeValue == code("URL ")
                 && field(field(test, "obj1"), "from")?.descriptorType == code("exmn"))
    let window = field(tabs, "from")
    precondition(field(window, "want")?.typeCodeValue == code("cwin") && field(window, "form")?.enumCodeValue == code("ID  ")
                 && field(window, "seld")?.descriptorType == code("utxt") && field(window, "seld")?.stringValue == "10"
                 && field(window, "from")?.descriptorType == code("null"))
    let every = field(ChromeEvent.windows(), "from")
    precondition(field(every, "form")?.enumCodeValue == code("indx") && field(every, "seld")?.descriptorType == code("abso"))
    let active = field(ChromeEvent.selected(window: 10), "from")
    precondition(field(active, "seld")?.typeCodeValue == code("acTa"))
    let address = ChromeEvent.address(tab: 4, window: 10)
    precondition(field(address, "seld")?.typeCodeValue == code("URL ")
                 && field(field(address, "from"), "form")?.enumCodeValue == code("ID  ")
                 && field(field(address, "from"), "seld")?.stringValue == "4")

    // Replies: text ids only, canonical, bounded; a list where a list is asked and exactly one where one is.
    let text = NSAppleEventDescriptor.init(string:)
    expect(try ChromeEvent.ids(reply(list([text("7"), text("12")]))) == [7, 12])
    expect(try ChromeEvent.ids(reply(list([]))).isEmpty)
    expect(try ChromeEvent.id(reply(text("7"))) == 7 && ChromeEvent.text(reply(text(raw))) == raw)
    let many = list((1...257).map { text(String($0)) })
    for invalid in [reply(text("7")), reply(list([text("07")])), reply(list([text("x")])), reply(list([.init(int32: 7)])),
                    reply(list([.init(boolean: true)])), reply(list([text("1234567890123456789")])), reply(many),
                    reply(list([text("7")]), error: .init(int32: -1700)), reply(nil),
                    reply(list([text("7")]), error: text("error")), reply(list([text("7")]), error: .null())] {
        rejects(.incomplete) { _ = try ChromeEvent.ids(invalid) }
    }
    for invalid in [reply(list([text("7")])), reply(list([])), reply(.init(int32: 7)), reply(.null()), reply(text("07")),
                    reply(text("7"), error: .init(int32: -10000)), reply(nil), reply(text("7"), error: text("0"))] {
        rejects(.incomplete) { _ = try ChromeEvent.id(invalid) }
    }
    rejects(.incomplete) { _ = try ChromeEvent.text(reply(text(String(repeating: "a", count: 4097)))) }
    rejects(.moved) { _ = try ChromeEvent.ids(reply(list([]), error: .init(int32: -1728))) }
    rejects(.moved) { _ = try ChromeEvent.id(reply(text("7"), error: .init(int32: -1728))) }
    expect(try ChromeEvent.ids(reply(list([text("7")]), error: .init(int32: 0))) == [7])
    // Only a whole 32-bit error is read; a short or truncated one must not pass as "no error".
    var short = Int16(0)
    for malformed in [NSAppleEventDescriptor(descriptorType: code("shor"), bytes: &short, length: 2),
                      NSAppleEventDescriptor(descriptorType: code("long"), bytes: &short, length: 2),
                      NSAppleEventDescriptor(descriptorType: code("long"), bytes: nil, length: 0)] {
        rejects(.incomplete) { _ = try ChromeEvent.ids(reply(list([text("7")]), error: malformed)) }
        rejects(.incomplete) { _ = try ChromeEvent.id(reply(text("7"), error: malformed)) }
    }
    for denied in [-1743, -1744] as [Int32] {
        rejects(.automation) { _ = try ChromeEvent.ids(reply(list([text("7")]), error: .init(int32: denied))) }
        precondition(sendFailure(Int(denied)) == .automation)
    }
    rejects(.identity) { _ = try ChromeEvent.id(reply(text("7"), error: .init(int32: -600))) }
    precondition(sendFailure(-600) == .identity && sendFailure(-1728) == .moved && sendFailure(-1712) == .incomplete)
    try requireAutomation(noErr)
    rejects(.identity) { try requireAutomation(-600) }
    for denied in [-1743, -1744, -1] as [OSStatus] { rejects(.automation) { try requireAutomation(denied) } }

    // Chrome's case-blind candidates are confirmed byte for byte.
    expect(try exactMatches([1, 2], url: url) { $0 == 1 ? raw : raw.uppercased() } == [1])
    rejects(.moved) { _ = try exactMatches([1], url: url) { _ in throw Outcome.moved } }

    // A clean run reports both matches and never the near miss.
    let clean = World(url)
    let expected = [TabState(tab: 1, selected: true), TabState(tab: 4, selected: false)]
    let (stamp, found) = try clean.run()
    let total = clean.calls
    precondition(stamp == 1 && found == expected && clean.truth == expected && total > 20)
    expect(try tabsReport(chrome, found) == ["TAB g1-45-41c77bf680200000-1 SELECTED",
                                                  "TAB g1-45-41c77bf680200000-4 BACKGROUND", "MATCHES=2"])
    rejects(.notFound) { _ = try tabsReport(chrome, []) }
    expect(try heldReport(ref, chrome, found) == "HELD BACKGROUND")
    expect(try heldReport(TabRef(chrome, tab: 1), chrome, found) == "HELD SELECTED")
    let relaunched = ProcessIdentity(pid: 45, launch: time.addingTimeInterval(1), bundle: chrome.bundle)
    let moved = ProcessIdentity(pid: 46, launch: time, bundle: chrome.bundle)
    for (other, tab) in [(relaunched, UInt64(4)), (moved, 4), (chrome, 2), (chrome, 3)] {
        rejects(.gone) { _ = try heldReport(TabRef(other, tab: tab), chrome, found) }
    }

    // Sweep: change the world before every single call and require an error or one real state, never a blend.
    func sweep(_ change: @escaping (World) -> Void, _ check: (Int, Result<(Int, [TabState]), Error>, [TabState]) -> Void) {
        for step in 0...total {
            let world = World(url)
            world.at = step
            world.change = change
            let after = World(url)
            change(after)
            check(step, Result { try world.run() }, after.truth)
        }
    }
    // Chrome is replaced: fine before anything was read, fatal at every later step up to the final stamp.
    sweep({ $0.identity = 2 }) { step, result, _ in
        switch (step, result) {
        case (0, .success((2, expected))), (total, .success((1, expected))): break
        case (1..<total, .failure(Outcome.identity)): break
        default: fatalError("identity replaced at step \(step)")
        }
    }
    // Chrome quits, needs a relaunch, or consent is withdrawn: never a result while a stamp is still due.
    for failure in [Outcome.identity, .changed, .automation] {
        sweep({ $0.failure = failure }) { step, result, _ in
            if step == total, case .success((1, expected)) = result { return }
            guard step < total, case let .failure(reason as Outcome) = result, reason == failure
            else { fatalError("\(failure) at step \(step)") }
        }
    }
    let changes: [(String, (World) -> Void)] = [
        ("window closes", { $0.order = [10]; $0.tabs[20] = nil; $0.active[20] = nil }),
        ("window opens", { $0.order = [30, 10, 20]; $0.tabs[30] = [9: raw]; $0.active[30] = 9 }),
        ("match navigates away", { $0.tabs[20]?[4] = "https://example.org/elsewhere" }),
        ("near miss becomes exact", { $0.tabs[10]?[2] = raw }),
        ("match moves to the first window", { $0.tabs[20]?[4] = nil; $0.tabs[10]?[4] = raw }),
        ("match moves to the last window", { $0.tabs[10]?[1] = nil; $0.active[10] = 2; $0.tabs[20]?[1] = raw }),
        ("selection changes", { $0.active[20] = 4 }),
        ("windows reorder", { $0.order = [20, 10] }),
    ]
    for (name, change) in changes {
        var errors = 0
        sweep(change) { step, result, after in
            switch result {
            case let .success((1, tabs)):
                precondition(tabs == expected || tabs == after, "\(name): blended result at step \(step)")
                if step == 0 { precondition(tabs == after, name) }
                if step == total { precondition(tabs == expected, name) }
            case .failure(Outcome.moved), .failure(Outcome.incomplete): errors += 1
            default: fatalError("\(name): unexpected outcome at step \(step)")
            }
        }
        // A reorder alone must never fail; every real change must be caught at some step.
        precondition(name == "windows reorder" ? errors == 0 : errors > 0, name)
    }

    // Bounds and impossible replies.
    func once(_ windows: [UInt64], _ matches: @escaping (UInt64) -> [UInt64]) throws -> [TabState] {
        try sampleTabs(stamp: { 1 }, windows: { _ in windows }, matches: { matches($1) }, selected: { _, _ in 1 }).1
    }
    expect(try once(Array(1...64)) { $0 == 1 ? [1] : [] } == [TabState(tab: 1, selected: true)])
    rejects(.incomplete) { _ = try once(Array(1...65)) { _ in [] } }
    rejects(.incomplete) { _ = try once([1, 1]) { _ in [] } }
    rejects(.incomplete) { _ = try once([1]) { _ in Array(1...65) } }
    rejects(.moved) { _ = try once([1, 2]) { _ in [7] } }
    // The window list is read again after the tabs: a set change is caught, a new order is not an error.
    func relisted(_ later: [UInt64]) throws -> [TabState] {
        var lists = [[1, 2], later]
        return try sampleTabs(stamp: { 1 }, windows: { _ in lists.removeFirst() }, matches: { _, _ in [] },
                              selected: { _, _ in 1 }).1
    }
    expect(try relisted([2, 1]).isEmpty)
    for later in [[1], [1, 2, 3], [1, 3]] as [[UInt64]] { rejects(.moved) { _ = try relisted(later) } }
    rejects(.incomplete) { _ = try relisted([1, 2, 2]) }
    var reads = 0
    _ = try sampleTabs(stamp: { 1 }, windows: { _ in [1, 2, 3] }, matches: { $1 == 2 ? [5] : [] },
                       selected: { _, window in reads += 1; precondition(window == 2); return 5 })
    precondition(reads == 1)
    let late = World(url)
    rejects(.incomplete) {
        _ = try stableTabs(stamp: { 1 }, windows: { _ in late.order }, matches: { _, _ in [] }, selected: { _, _ in 1 },
                           pause: { throw Outcome.incomplete })
    }
}

@main
enum Tests {
    static func main() throws {
        let url = "https://example.org/g/demo"
        let args = [url, "--title", "Game"]
        let request = try Request(args)
        let opening = try Request(["--open"] + args)
        let activating = try Request(["--activate"] + args)
        precondition(!request.open && !request.activate && opening.open && !opening.activate)
        precondition(activating.activate && !activating.open)
        rejects(.arguments) { _ = try Request(["--activate", "--open"] + args) }
        for input in [[], [url], ["--other"] + args, args + ["extra"], [url, "--heading", "Game"],
                      [url, "--title", " "], [url, "--title", "Game\u{202e}"], [url, "--title", String(repeating: "a", count: 161)]] {
            rejects(.arguments) { _ = try Request(input) }
        }
        for bad in ["http://example.org/", "https://127.0.0.1/", "https://localhost/", "https://a.local/",
                    "https://a-.org/", "https://a..org/", "https://a.org:443/", "https://x@y.org/",
                    "https://a.org/../", url+"?", url+"#x", url+"%20", url+"\n", url+"//", url+"\\"] {
            rejects(.arguments) { _ = try Request([bad, "--title", "Game"]) }
        }
        func check(_ count: Int = 1, _ page: String? = url, _ document: String? = nil,
                   _ landmark: String? = "Game", _ window: String? = "Game - Google Chrome") throws {
            try request.verify(areas: count, page: page, document: document, landmark: landmark, window: window)
        }
        try check()
        try check(1, url, url)
        rejects(.web) { try check(0) }
        rejects(.ambiguous) { try check(2) }
        rejects(.url) { try check(1, nil) }
        rejects(.url) { try check(1, url, url + "#") }
        rejects(.url) { try check(1, url + "/") }
        rejects(.title) { try check(1, url, nil, "Game\u{200b}") }
        rejects(.title) { try check(1, url, nil, nil) }
        rejects(.window) { try check(1, url, nil, "Game", "Other") }
        let descend = try inspectChildren(role: "AXWebArea", subrole: nil)
        precondition(!descend)
        for role in ["AXDialog", "AXSheet", "AXMenu", "AXPopover", "AXDrawer", "AXAlert"] {
            rejects(.interrupted) { _ = try inspectChildren(role: role, subrole: nil) }
        }
        for subrole in ["AXDialog", "AXSystemDialog", "AXApplicationAlert", "AXApplicationDialog",
                        "AXFloatingWindow", "AXSystemFloatingWindow"] {
            rejects(.interrupted) { _ = try inspectChildren(role: "AXWindow", subrole: subrole) }
        }
        for suffix in ["", " – Google Chrome"] { try check(1, url, url, "Game", "Game" + suffix) }
        for suffix in [" - ", " - A\n", " (Incognito)"] {
            rejects(.window) { try check(1, url, nil, "Game", "Game - Google Chrome" + suffix) }
        }
        let latin = "https://example.org/K"
        let kelvin = "https://example.org/\u{212a}"
        let exact = try Request([latin, "--title", "Game"])
        for (page, document) in [(latin, kelvin), (kelvin, latin)] {
            rejects(.url) { try exact.verify(areas: 1, page: page, document: document, landmark: "Game", window: "Game") }
        }
        for title in ["\u{00a0}", "\u{3000}", "a\n", "a\u{2028}", "a\u{2029}", String(repeating: "é", count: 81)] {
            rejects(.arguments) { _ = try Request([url, "--title", title]) }
        }
        for bad in ["https://.example.org/", "https://example.org./", url + String(repeating: "a", count: 1025)] {
            rejects(.arguments) { _ = try Request([bad, "--title", "Game"]) }
        }
        try check(1, url, url, "Game", "Game - Google Chrome - Personal")
        try request.checkDocument(nil, nil)
        try request.checkDocument(url, url)
        rejects(.url) { try request.checkDocument(nil, "wrong") }
        rejects(.incomplete) { try request.checkDocument(url, nil) }
        rejects(.incomplete) { try request.checkDocument(nil, url) }
        let wrong = ["test"] as CFArray
        rejects(.incomplete) { _ = try checkedChildren(wrong, expected: 1) }
        rejects(.incomplete) { _ = try checkedChildren(wrong, expected: 0) }
        let nodes = try checkedChildren([] as CFArray, expected: 0)
        precondition(nodes.isEmpty)
        rejects(.title) { try exact.verify(areas: 1, page: latin, document: nil, landmark: "K", window: "Game") }
        let k = try Request([latin, "--title", "K"])
        rejects(.title) { try k.verify(areas: 1, page: latin, document: nil, landmark: "K", window: "K") }
        rejects(.window) { try k.verify(areas: 1, page: latin, document: nil, landmark: "K", window: "K") }
        rejects(.arguments) { _ = try Request(["--open", "--activate"] + args) }
        rejects(.url) { try request.checkDocument("wrong", nil) }
        rejects(.url) { try request.checkDocument("wrong", url) }
        for n in [-1, 1, 1025] {
            rejects(.incomplete) { _ = try checkedChildren(["a", "b"] as CFArray, expected: n) }
        }
        let prefix = "Game - Google Chrome - "
        let full = String(repeating: "é", count: 40)
        try check(1, url, url, "Game", prefix + full)
        for bad in ["\u{200d}Name", "\u{301}Name", "\u{e0001}Name", "\u{3164}A", full + "1",
                    "---", "...", String(repeating: "x", count: 81), "A/B", "Name\u{200d}"] {
            rejects(.window) { try check(1, url, url, "Game", prefix + bad) }
        }
        try requireSignature(errSecSuccess)
        rejects(.changed) { try requireSignature(errSecCSStaticCodeChanged) }
        rejects(.identity) { try requireSignature(errSecCSUnsigned) }
        try requireStillEmpty(.success, 0)
        rejects(.incomplete) { try requireStillEmpty(.success, 1) }
        rejects(.incomplete) { try requireStillEmpty(.cannotComplete, 0) }
        var attempts = 0
        rejects(.focus) { try activateOnce(terminated: true) { attempts += 1; return true } }
        precondition(attempts == 0)
        rejects(.focus) { try activateOnce(terminated: false) { attempts += 1; return false } }
        precondition(attempts == 1)
        try activateOnce(terminated: false) { attempts += 1; return true }
        precondition(attempts == 2)
        let time = Date(timeIntervalSince1970: 123)
        let path = URL(fileURLWithPath: "/test.app")
        let pinned = ProcessIdentity(pid: 45, launch: time, bundle: path)
        precondition(pinned.accepts(pinned, sameInstance: true, terminated: false))
        precondition(!pinned.accepts(pinned, sameInstance: false, terminated: false))
        precondition(!pinned.accepts(pinned, sameInstance: true, terminated: true))
        for other in [ProcessIdentity(pid: 46, launch: time, bundle: path),
                      ProcessIdentity(pid: 45, launch: time.addingTimeInterval(1), bundle: path),
                      ProcessIdentity(pid: 45, launch: time, bundle: path.appendingPathComponent("other"))] {
            precondition(!pinned.accepts(other, sameInstance: true, terminated: false))
        }
        try tabChecks()
        try sessionChecks()
        try serveChecks()
        print("Glide Chrome policy passed")
    }
}
