import ApplicationServices
import Foundation
import Security

enum Outcome: String, Error {
    case embedded = "EMBEDDED_CONTENT"
    case regions = "MULTIPLE_REGIONS"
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
}

struct Request {
    let url: URL
    let title: String
    let open: Bool
    let activate: Bool
    let checkGame: Bool

    init(_ args: [String]) throws {
        open = args.first == "--open"
        activate = args.first == "--activate"
        checkGame = args == ["--twetris-check"]
        let fields = checkGame ? ["https://twetch.com/g/twetris", "--title", "G/twetris | Twetch"]
                               : Array(args.dropFirst(open || activate ? 1 : 0))
        guard fields.count == 3, fields[1] == "--title" else { throw Outcome.arguments }
        let raw = fields[0]
        let label = fields[2]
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
              }), label.unicodeScalars.contains(where: { !$0.properties.isWhitespace }), label.utf8.count <= 160,
              label.unicodeScalars.allSatisfy({ ![.format, .control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) })
        else { throw Outcome.arguments }
        url = value
        title = label
    }

    func accepts(_ address: String?) -> Bool {
        guard let address else { return false }
        return address.utf8.elementsEqual(url.absoluteString.utf8)
    }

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

enum Clue: String, CaseIterable {
    case practice = "PRACTICE"
    case free = "FREE_PLAY"
    case cost = "COST"
    case reward = "REWARD"
    case wallet = "WALLET"

    static func classify(_ label: String) -> Set<Clue> {
        var result = Set<Clue>()
        let text = label.precomposedStringWithCompatibilityMapping.lowercased()
        if ["practice", "practice mode", "play practice"].contains(text) { result.insert(.practice) }
        if ["free play", "play free", "play for free"].contains(text) { result.insert(.free) }
        if ["$", "¢", "sats", "bsv", "cost", "fee", "paid", "per drop", "buy ", "pay "].contains(where: text.contains) {
            result.insert(.cost)
        }
        if ["win ", "winner", "prize", "payout", "jackpot", "pot ", "reward", "pool"].contains(where: text.contains) {
            result.insert(.reward)
        }
        if ["wallet", "deposit", "balance"].contains(where: text.contains) { result.insert(.wallet) }
        return result
    }
}

enum LabelSource {
    case skip, descend, name, text

    static func source(role: String, subrole: String?) throws -> LabelSource {
        guard try inspectChildren(role: role, subrole: subrole) else { throw Outcome.embedded }
        if subrole == "AXSecureTextField" { return .skip }
        switch role {
        case "AXLink", "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField",
             "AXSecureTextField", "AXImage", "AXMenuButton", "AXSlider": return .skip
        case "AXStaticText": return .text
        case "AXButton", "AXHeading": return .name
        default: return .descend
        }
    }
}

struct Signals: Equatable {
    var regions = 0
    var scoped = Set<Clue>()
    var page = Set<Clue>()

    mutating func region() throws {
        guard regions == 0 else { throw Outcome.regions }
        regions += 1
    }

    mutating func add(_ label: String, inRegion: Bool) {
        let clues = Clue.classify(label)
        page.formUnion(clues)
        if inRegion { scoped.formUnion(clues) }
    }

    var summary: String {
        let hits = regions == 1 ? scoped : page
        return ([regions == 1 ? "REGION_SIGNALS" : "PAGE_SIGNALS_UNSCOPED"] +
                Clue.allCases.filter(hits.contains).map(\.rawValue) + ["PLAY_UNVERIFIED"]).joined(separator: " ")
    }
}
