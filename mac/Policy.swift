import ApplicationServices
import Foundation
import Security

enum Outcome: String, Error {
    case notFound = "NOT_FOUND"
    case arguments = "INVALID_REQUEST"
    case permission = "ACCESSIBILITY_UNAVAILABLE"
    case changed = "CHROME_RELAUNCH_REQUIRED"
    case identity = "CHROME_UNAVAILABLE"
    case opened = "OPEN_UNCONFIRMED"
    case focus = "FOCUS_CHANGED"
    case interrupted = "INTERRUPTED"
    case incomplete = "INCOMPLETE"
    case web = "WEB_AREA_UNAVAILABLE"
    case ambiguous = "AMBIGUOUS"
    case url = "URL_MISMATCH"
    case title = "TITLE_MISMATCH"
    case window = "WINDOW_MISMATCH"
    case automation = "AUTOMATION_UNAVAILABLE"
    case moved = "TABS_CHANGED"
    case gone = "TAB_GONE"
    case debugging = "DEBUGGING_UNAVAILABLE"
    case running = "ALREADY_RUNNING"
    case noSession = "NO_SESSION"
    case place = "UNSAFE_FOLDER"
    case leftSite = "LEFT_SITE"
    case stale = "STALE"
    case obscured = "OBSCURED"
    case inFrame = "IN_FRAME"
    case opensTab = "OPENS_TAB"
    case protectedField = "PROTECTED_FIELD"
    case notEditable = "NOT_EDITABLE"
    case focusTaken = "FOCUS_TAKEN"
    case protectedStore = "PROTECTED_STORE"
    case scriptFailed = "SCRIPT_FAILED"
    case readInstead = "READ_INSTEAD"
    case chooseOption = "CHOOSE_OPTION"
    case protectedFile = "PROTECTED_FILE"
    case noFileField = "NO_FILE_FIELD"
    case notBooted = "NOT_BOOTED"
    case offScreen = "OFF_SCREEN"
    case differs = "TEXT_DIFFERS"
    case noSimulators = "SIMULATOR_UNAVAILABLE"
}

// One grammar for every route: a public HTTPS page with no query, fragment, port or userinfo.
func publicAddress(_ raw: String) throws -> URL {
    guard raw.utf8.count <= 1024,
          raw.range(of: #"\Ahttps://[a-z0-9.-]+/(?:[a-zA-Z0-9_-]+/)*[a-zA-Z0-9_-]*\z"#,
                    options: .regularExpression) != nil,
          let value = URL(string: raw), value.absoluteString == raw,
          let host = value.host, host.count <= 253, host.contains("."),
          let suffix = host.components(separatedBy: ".").last,
          suffix.count >= 2, suffix.allSatisfy({ $0.isLetter }),
          !["localhost", "internal", "local", "invalid", "test", "onion", "arpa", "home", "lan"].contains(suffix),
          host.components(separatedBy: ".").allSatisfy({
              (1...63).contains($0.count) && !$0.hasPrefix("-") && !$0.hasSuffix("-")
          }) else { throw Outcome.arguments }
    return value
}

func sameAddress(_ address: String?, _ url: URL) -> Bool {
    guard let address else { return false }
    return address.utf8.elementsEqual(url.absoluteString.utf8)
}

struct Request {
    let url: URL
    let title: String
    let open: Bool
    let activate: Bool

    init(_ args: [String]) throws {
        open = args.first == "--open"
        activate = args.first == "--activate"
        let fields = Array(args.dropFirst(open || activate ? 1 : 0))
        guard fields.count == 3, fields[1] == "--title" else { throw Outcome.arguments }
        let label = fields[2]
        let value = try publicAddress(fields[0])
        guard label.unicodeScalars.contains(where: { !$0.properties.isWhitespace }), label.utf8.count <= 160,
              label.unicodeScalars.allSatisfy({ ![.format, .control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) })
        else { throw Outcome.arguments }
        url = value
        title = label
    }

    func accepts(_ address: String?) -> Bool { sameAddress(address, url) }

    func checkDocument(_ initial: String?, _ current: String?) throws {
        if let initial, !accepts(initial) { throw Outcome.url }
        if let current, !accepts(current) { throw Outcome.url }
        guard (initial == nil) == (current == nil) else { throw Outcome.incomplete }
    }

    func verify(areas: Int, page: String?, document: String?, landmark: String?, window: String?) throws {
        guard areas != 0 else { throw Outcome.web }
        guard areas == 1 else { throw Outcome.ambiguous }
        guard accepts(page), document == nil || accepts(document) else { throw Outcome.url }
        guard let landmark, landmark.utf8.elementsEqual(title.utf8) else { throw Outcome.title }
        guard let window else { throw Outcome.window }
        if [title, title + " - Google Chrome", title + " – Google Chrome"].contains(where: {
            window.utf8.elementsEqual($0.utf8)
        }) { return }
        // Chrome appends a profile label in multi-profile windows. Never emit it.
        let prefix = title + " - Google Chrome - "
        let bytes = window.utf8.dropFirst(prefix.utf8.count)
        guard window.utf8.starts(with: prefix.utf8), (1...80).contains(bytes.count),
              let suffix = String(bytes: bytes, encoding: .utf8),
              suffix.unicodeScalars.allSatisfy({ scalar in
                  if scalar.properties.isDefaultIgnorableCodePoint { return false }
                  switch scalar.properties.generalCategory {
                  case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter, .decimalNumber: return true
                  default: return " _-.".unicodeScalars.contains(scalar)
                  }
              }),
              suffix.contains(where: { $0.isLetter || $0.isNumber }) else { throw Outcome.window }
    }
}

func inspectChildren(role: String, subrole: String?) throws -> Bool {
    if ["AXSheet", "AXDialog", "AXMenu", "AXPopover", "AXDrawer", "AXAlert"].contains(role)
        || ["AXDialog", "AXSystemDialog", "AXApplicationAlert", "AXApplicationDialog", "AXFloatingWindow", "AXSystemFloatingWindow"].contains(subrole ?? "") {
        throw Outcome.interrupted
    }
    return role != "AXWebArea"
}

func requireSignature(_ result: OSStatus) throws {
    if result == errSecCSStaticCodeChanged { throw Outcome.changed }
    if result != errSecSuccess { throw Outcome.identity }
}


func checkedChildren(_ list: CFArray, expected count: Int) throws -> [AXUIElement] {
    guard (0...1024).contains(count), CFArrayGetCount(list) == count else { throw Outcome.incomplete }
    return try (0..<count).map { index in
        guard let pointer = CFArrayGetValueAtIndex(list, index) else { throw Outcome.incomplete }
        let object = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        guard CFGetTypeID(object) == AXUIElementGetTypeID() else { throw Outcome.incomplete }
        return object as! AXUIElement
    }
}

func requireStillEmpty(_ status: AXError, _ count: Int) throws {
    guard status == .success, count == 0 else { throw Outcome.incomplete }
}

func activateOnce(terminated: Bool, activate: () -> Bool) throws {
    guard !terminated, activate() else { throw Outcome.focus }
}

struct ProcessIdentity: Equatable {
    let pid: pid_t
    let launch: Date
    let bundle: URL

    func accepts(_ candidate: ProcessIdentity, sameInstance: Bool, terminated: Bool) -> Bool {
        sameInstance && !terminated && self == candidate
    }
}

enum Command {
    case tabs(URL)
    case tab(TabRef, URL)
    case observe(Request)
    case session
    case serve
    case send

    init(_ args: [String]) throws {
        switch args.first {
        case "session", "serve", "send":
            // `send` takes its command from standard input: arguments are visible to every local process.
            guard args.count == 1 else { throw Outcome.arguments }
            self = args[0] == "session" ? .session : args[0] == "serve" ? .serve : .send
        case "tabs":
            guard args.count == 2 else { throw Outcome.arguments }
            self = .tabs(try publicAddress(args[1]))
        case "tab":
            guard args.count == 3 else { throw Outcome.arguments }
            self = .tab(try TabRef(args[1]), try publicAddress(args[2]))
        default: self = .observe(try Request(args))
        }
    }

    var url: URL? {
        switch self {
        case let .tabs(url), let .tab(_, url): return url
        case let .observe(request): return request.url
        case .session, .serve, .send: return nil
        }
    }
}

// Chrome's ids arrive as text. Only canonical decimals are accepted, so "01" can never alias "1".
func canonicalID(_ text: String) -> UInt64? {
    guard text.range(of: #"\A(?:0|[1-9][0-9]{0,17})\z"#, options: .regularExpression) != nil else { return nil }
    return UInt64(text)
}

// A reference names one tab of one Chrome launch. It is a claim to re-prove, never a cached fact.
struct TabRef: Equatable {
    let pid: pid_t
    let launch: UInt64
    let tab: UInt64

    init(_ identity: ProcessIdentity, tab: UInt64) {
        pid = identity.pid
        launch = identity.launch.timeIntervalSinceReferenceDate.bitPattern
        self.tab = tab
    }

    init(_ raw: String) throws {
        let fields = raw.components(separatedBy: "-")
        guard raw.range(of: #"\Ag1-[1-9][0-9]{0,9}-[0-9a-f]{16}-(?:0|[1-9][0-9]{0,17})\z"#,
                        options: .regularExpression) != nil, fields.count == 4,
              let process = pid_t(fields[1]), process > 0, let time = UInt64(fields[2], radix: 16),
              let id = canonicalID(fields[3]) else { throw Outcome.arguments }
        pid = process
        launch = time
        tab = id
    }

    var text: String {
        let hex = String(launch, radix: 16)
        return "g1-\(pid)-\(String(repeating: "0", count: 16 - hex.count))\(hex)-\(tab)"
    }
}

struct TabState: Equatable {
    let tab: UInt64
    let selected: Bool
    var label: String { selected ? "SELECTED" : "BACKGROUND" }
}

func requireAutomation(_ status: OSStatus) throws {
    if status == OSStatus(procNotFound) { throw Outcome.identity }
    if status != noErr { throw Outcome.automation }
}

// Read-only Apple events for Chrome's own scripting interface. `get` is the only event this tool builds.
enum ChromeEvent {
    typealias Descriptor = NSAppleEventDescriptor
    static let options: Descriptor.SendOptions = [.waitForReply, .neverInteract]
    static let missingObject = -1728

    static func code(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

    private static func specifier(_ want: String, _ form: String, _ selector: Descriptor,
                                  from container: Descriptor = .null()) -> Descriptor {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: code(want)), forKeyword: code("want"))
        record.setDescriptor(Descriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(selector, forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj "))!
    }

    private static func property(_ name: String, of container: Descriptor) -> Descriptor {
        specifier("prop", "prop", Descriptor(typeCode: code(name)), from: container)
    }

    private static func window(_ id: UInt64) -> Descriptor { specifier("cwin", "ID  ", Descriptor(string: String(id))) }

    static func windows() -> Descriptor {
        var every = code("all ")
        let all = Descriptor(descriptorType: code("abso"), bytes: &every, length: MemoryLayout<FourCharCode>.size)!
        return property("ID  ", of: specifier("cwin", "indx", all))
    }

    // Chrome evaluates the test, so other tabs' addresses never reach this process. Chrome ignores
    // letter case here; callers must confirm each candidate with `address` and `exactMatches`.
    static func candidates(window id: UInt64, url: URL) -> Descriptor {
        let examined = Descriptor(descriptorType: code("exmn"), bytes: nil, length: 0)!
        let test = Descriptor.record()
        test.setDescriptor(Descriptor(enumCode: code("=   ")), forKeyword: code("relo"))
        test.setDescriptor(property("URL ", of: examined), forKeyword: code("obj1"))
        test.setDescriptor(Descriptor(string: url.absoluteString), forKeyword: code("obj2"))
        let tabs = specifier("CrTb", "test", test.coerce(toDescriptorType: code("cmpd"))!, from: window(id))
        return property("ID  ", of: tabs)
    }

    static func selected(window id: UInt64) -> Descriptor { property("ID  ", of: property("acTa", of: window(id))) }

    static func address(tab: UInt64, window id: UInt64) -> Descriptor {
        property("URL ", of: specifier("CrTb", "ID  ", Descriptor(string: String(tab)), from: window(id)))
    }

    static func get(_ object: Descriptor, pid: pid_t) -> Descriptor {
        let event = Descriptor(eventClass: code("core"), eventID: code("getd"),
                               targetDescriptor: Descriptor(processIdentifier: pid),
                               returnID: AEReturnID(kAutoGenerateReturnID),
                               transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(object, forKeyword: code("----"))
        return event
    }

    private static func result(_ reply: Descriptor) throws -> Descriptor {
        if let error = reply.paramDescriptor(forKeyword: code("errn")) {
            guard error.descriptorType == code("long"), error.data.count == MemoryLayout<Int32>.size
            else { throw Outcome.incomplete }
            if error.int32Value != 0 { throw sendFailure(Int(error.int32Value)) }
        }
        guard let value = reply.paramDescriptor(forKeyword: code("----")) else { throw Outcome.incomplete }
        return value
    }

    static func text(_ reply: Descriptor) throws -> String {
        let value = try result(reply)
        guard value.descriptorType == code("utxt"), let text = value.stringValue,
              text.utf8.count <= 4096 else { throw Outcome.incomplete }
        return text
    }

    static func id(_ reply: Descriptor) throws -> UInt64 {
        guard let id = canonicalID(try text(reply)) else { throw Outcome.incomplete }
        return id
    }

    static func ids(_ reply: Descriptor) throws -> [UInt64] {
        let list = try result(reply)
        guard list.descriptorType == code("list"), (0...256).contains(list.numberOfItems) else { throw Outcome.incomplete }
        return try (0..<list.numberOfItems).map { index in
            guard let item = list.atIndex(index + 1), item.descriptorType == code("utxt"),
                  let id = item.stringValue.flatMap(canonicalID) else { throw Outcome.incomplete }
            return id
        }
    }
}

func sendFailure(_ code: Int) -> Outcome {
    switch code {
    case Int(procNotFound): return .identity
    case ChromeEvent.missingObject: return .moved
    case Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent): return .automation
    default: return .incomplete
    }
}

func exactMatches(_ candidates: [UInt64], url: URL, address: (UInt64) throws -> String) throws -> [UInt64] {
    try candidates.filter { sameAddress(try address($0), url) }
}

// One sample between two equal identity stamps. Every read is addressed with the opening stamp.
func sampleTabs<Stamp: Equatable>(stamp: () throws -> Stamp, windows: (Stamp) throws -> [UInt64],
                                  matches: (Stamp, UInt64) throws -> [UInt64],
                                  selected: (Stamp, UInt64) throws -> UInt64) throws -> (Stamp, [TabState]) {
    let before = try stamp()
    let ids = try windows(before)
    guard ids.count <= 64, Set(ids).count == ids.count else { throw Outcome.incomplete }
    var found = [TabState]()
    for window in ids {
        let tabs = try matches(before, window)
        guard !tabs.isEmpty else { continue }
        let active = try selected(before, window)
        found += tabs.map { TabState(tab: $0, selected: $0 == active) }
        guard found.count <= 64 else { throw Outcome.incomplete }
    }
    let after = try windows(before)
    guard Set(after).count == after.count else { throw Outcome.incomplete }
    guard Set(after) == Set(ids), Set(found.map(\.tab)).count == found.count else { throw Outcome.moved }
    guard try stamp() == before else { throw Outcome.identity }
    return (before, found.sorted { $0.tab < $1.tab })
}

// Two samples must agree. The result describes those samples and nothing after the last stamp.
func stableTabs<Stamp: Equatable>(stamp: () throws -> Stamp, windows: (Stamp) throws -> [UInt64],
                                  matches: (Stamp, UInt64) throws -> [UInt64],
                                  selected: (Stamp, UInt64) throws -> UInt64,
                                  pause: () throws -> Void) throws -> (Stamp, [TabState]) {
    let first = try sampleTabs(stamp: stamp, windows: windows, matches: matches, selected: selected)
    try pause()
    let second = try sampleTabs(stamp: stamp, windows: windows, matches: matches, selected: selected)
    guard first.0 == second.0 else { throw Outcome.identity }
    guard first.1 == second.1 else { throw Outcome.moved }
    return second
}

func tabsReport(_ identity: ProcessIdentity, _ tabs: [TabState]) throws -> [String] {
    guard !tabs.isEmpty else { throw Outcome.notFound }
    return tabs.map { "TAB \(TabRef(identity, tab: $0.tab).text) \($0.label)" } + ["MATCHES=\(tabs.count)"]
}

func heldReport(_ ref: TabRef, _ identity: ProcessIdentity, _ tabs: [TabState]) throws -> String {
    guard let state = tabs.first(where: { TabRef(identity, tab: $0.tab) == ref }) else { throw Outcome.gone }
    return "HELD \(state.label)"
}
