import CoreGraphics
import Foundation

// Reading and operating the app on the screen of an iOS simulator, from text. Everything that touches a simulator
// is behind `PhoneScreen`, so the tests run all of this.

// One element of the screen, as the simulator's accessibility tells it.
struct Part {
    var key: String             // the element itself: its process and its number there
    var pid: Int32 = 0
    var role: String
    var subrole = ""
    var label = ""
    var value = ""
    var held = 0                // How many characters a protected field holds; never which.
    var id = ""
    var enabled = true
    var selected = false
    var focused = false
    var frame = CGRect.zero
    var spot: CGPoint?          // Where iOS says a touch activates it: a switch is at the end of its row.
}

// How the interface is turned on the panel. Touches are given on the panel.
enum Turn: String {
    case portrait = "Portrait", upsideDown = "Portrait Upside Down", left = "Landscape Left", right = "Landscape Right"

    // A spot of the interface, both sides 0 to 1, on the panel.
    func onPanel(_ spot: CGPoint) -> CGPoint {
        switch self {
        case .portrait: return spot
        case .upsideDown: return CGPoint(x: 1 - spot.x, y: 1 - spot.y)
        case .left: return CGPoint(x: spot.y, y: 1 - spot.x)
        case .right: return CGPoint(x: 1 - spot.y, y: spot.x)
        }
    }
}

enum Contact: UInt64 { case start = 0, position = 1, end = 2 }

protocol PhoneScreen: AnyObject {
    // The app in front, itself first, then everything it tells, in its order. A part that did not answer is an error.
    func parts() throws -> [Part]
    func part(at spot: CGPoint) throws -> Part?
    // The same element as it is now.
    func again(_ part: Part) throws -> Part?
    func turn() throws -> Turn
    func touch(_ spot: CGPoint, _ contact: Contact) throws
    func press(usage: UInt64, shift: Bool) throws
    func home() throws
    func open(_ target: String) throws
    func set(_ text: String, in part: Part) throws
    func picture() throws -> String
}

// One line of the listing. `ref` names the control in later commands.
struct Entry: Hashable {
    let ref: String
    let text: String
}

private let fields: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
private let containers: Set<String> = ["", "AXApplication", "AXGroup", "AXScrollArea", "AXGenericElement", "AXUnknown", "AXWindow"]

private func named(_ part: Part) -> Bool { !(part.label + part.value + part.id).allSatisfy(\.isWhitespace) }

// A container only holds others, unless it says something itself. The app is on the first line of every listing.
private func tells(_ part: Part) -> Bool {
    guard part.role != "AXApplication" else { return false }
    return containers.contains(part.role) || part.role == "AXImage" ? !(part.label + part.value).allSatisfy(\.isWhitespace) : true
}

private func word(_ part: Part) -> String {
    switch (part.role, part.subrole) {
    case (_, "AXSecureTextField"): return "field"
    case (_, "AXSearchField"): return "search field"
    case (_, "AXSwitch"), ("AXCheckBox", _): return "switch"
    case ("AXTextField", _): return "field"
    case ("AXTextArea", _): return "text area"
    case ("AXStaticText", _): return "text"
    case ("AXGenericElement", _): return "element"
    case ("AXRadioButton", _): return "option"
    default: return part.role.hasPrefix("AX") ? String(part.role.dropFirst(2)).lowercased() : part.role.lowercased()
    }
}

// The letters of the on-screen keyboard are one line. A number pad has fewer keys and stays, as an app's own may.
private func withoutKeyboard(_ parts: [Part]) -> (parts: [Part], keyboard: Bool) {
    let letter = { (part: Part) in part.role == "AXButton" && part.label.count == 1 && part.label.allSatisfy(\.isLetter) }
    let letters = parts.filter(letter)
    guard letters.count >= 20 else { return (parts, false) }
    let area = letters.reduce(CGRect.null) { $0.union($1.frame) }.insetBy(dx: -8, dy: 0)
    let keys: Set<String> = ["shift", "delete", "more", "space", "Return", "dictation", "emoji"]
    return (parts.filter { !(letter($0) && area.contains($0.frame)) && !($0.role == "AXButton" && keys.contains($0.id)) }, true)
}

// Five letters or digits that follow from what the control is: its process, role, name and identifier. Controls that
// share all of these also count their place, so one that moved is gone rather than mistaken for its neighbour.
private func shortNames(_ parts: [Part]) -> [String] {
    let plain = parts.map { [String($0.pid), $0.role, $0.subrole, $0.label, $0.id].map { "\($0.utf8.count):\($0)" }.joined() }
    let count = Dictionary(plain.map { ($0, 1) }, uniquingKeysWith: +)
    return zip(parts, plain).map { part, name in
        let frame = part.frame
        let whole = count[name] == 1 ? name : name + "@\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in whole.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        hash ^= hash >> 32
        return String((0..<5).map { Array("abcdefghijkmnpqrstuvwxyz23456789")[Int(hash >> UInt64($0 * 5) & 31)] })
    }
}

struct Reading {
    let app: Part
    let parts: [Part]
    let refs: [String]
    let entries: [Entry]
    let glance: [Entry]     // What a quick look tells, to see whether the screen moves.
    let partly: Bool        // Not every point was asked: the answers came too slowly.
    let blank: Bool         // Most of the screen has nobody to tell what is there: a page still on its way.

    init(_ all: [Part], glance quick: [Part]? = nil, blank: Bool = false, partly: Bool = false) throws {
        guard let app = all.first, app.role == "AXApplication", app.frame.width > 0, app.frame.height > 0
        else { throw Outcome.incomplete }
        self.app = app
        self.blank = blank
        self.partly = partly
        (parts, refs, entries) = Self.list(all, of: app)
        glance = quick.map { Self.list($0, of: app).2 } ?? entries
    }

    private static func list(_ all: [Part], of app: Part) -> ([Part], [String], [Entry]) {
        let (parts, keyboard) = withoutKeyboard(all.filter(tells)), refs = shortNames(parts)
        return (parts, refs, zip(parts, refs).map { part, ref in
            var text = "\(word(part)) \(quoted(part.label, limit: 500))"
            if part.label.allSatisfy(\.isWhitespace), !part.id.isEmpty { text += " id=\(quoted(part.id))" }
            if part.subrole == "AXSecureTextField" { text += " protected" }
            else if word(part) == "switch", ["0", "1"].contains(part.value) { text += part.value == "1" ? " on" : " off" }
            else if !part.value.isEmpty, part.role != "AXHeading" { text += " value=\(quoted(part.value, limit: 500))" }
            if part.selected { text += " selected" }
            if !part.enabled { text += " disabled" }
            // A page tells this of everything in it.
            if part.focused, part.pid == app.pid { text += " focused" }
            return Entry(ref: ref, text: text)
        } + (keyboard ? [Entry(ref: "", text: "keyboard")] : []))
    }

    // An app without a name is iOS itself, which is in front while another one starts.
    var onItsWay: Bool { blank || app.label.allSatisfy(\.isWhitespace) }

    var heading: String { (app.label.allSatisfy(\.isWhitespace) ? "iOS" : "app \(quoted(app.label))") + " \(Int(app.frame.width))x\(Int(app.frame.height))" }

    static func show(_ entry: Entry) -> String { entry.ref.isEmpty ? entry.text : "[\(entry.ref)] \(entry.text)" }
}

final class Phone {
    private let screen: PhoneScreen
    private let now: () -> TimeInterval
    private let pause: (TimeInterval) -> Void
    private var count = 0

    init(_ screen: PhoneScreen, now: @escaping () -> TimeInterval, pause: @escaping (TimeInterval) -> Void) {
        self.screen = screen
        self.now = now
        self.pause = pause
    }

    // One command: its lines, the last one `DONE <number> <outcome>`.
    func run(_ line: String) -> (lines: [String], ok: Bool) {
        count += 1
        var lines = [String](), outcome = "OK"
        do { try answer(line, &lines) }
        catch let reason as Outcome { outcome = reason.rawValue }
        catch { outcome = Outcome.incomplete.rawValue }
        return (lines + ["DONE \(count) \(outcome)"], outcome == "OK")
    }

    private func answer(_ line: String, _ lines: inout [String]) throws {
        guard commandLine(line) else { throw Outcome.arguments }
        let words = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let rest = words.count > 1 ? words[1] : ""
        switch words[0] {
        case "observe":
            guard rest.isEmpty || (Int(rest) ?? 0) > 0 else { throw Outcome.arguments }
            let reading = try read()
            lines = [reading.heading] + bounded(reading.entries.map(Reading.show), from: Int(rest) ?? 1, next: true) + partly(reading)
        case "find":
            let wanted = rest.split(separator: " ").map(String.init)
            guard !wanted.isEmpty else { throw Outcome.arguments }
            let reading = try read(), found = reading.entries.map(Reading.show).filter { line in
                wanted.allSatisfy { line.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
            lines = bounded(found) + partly(reading)
            guard !found.isEmpty else { throw Outcome.notFound }
        case "tap":
            let before = try read()
            try tap(try reach(rest, in: before))
            try tell(since: before, &lines)
        case "point":
            // For what is only drawn: a point of the screen, which is also a pixel of `picture`.
            let numbers = rest.split(separator: " ").compactMap { Int($0) }
            guard numbers.count == 2, rest.split(separator: " ").count == 2 else { throw Outcome.arguments }
            let before = try read()
            let spot = CGPoint(x: numbers[0], y: numbers[1])
            guard before.app.frame.contains(spot) else { throw Outcome.offScreen }
            try tap(Target(spot: spot, size: before.app.frame.size))
            try tell(since: before, &lines)
        case "type":
            let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[1].isEmpty else { throw Outcome.arguments }
            try type(parts[1], into: parts[0], &lines)
        case "key":
            let usages: [String: UInt64] = ["Enter": 40, "Escape": 41, "Backspace": 42, "Tab": 43, "Space": 44]
            guard let usage = usages[rest] else { throw Outcome.arguments }
            let before = try read()
            try screen.press(usage: usage, shift: false)
            try tell(since: before, &lines)
        case "scroll":
            let parts = rest.split(separator: " ").map(String.init)
            let ways = ["down": (0.0, -1.0), "up": (0, 1), "right": (-1, 0), "left": (1, 0)]
            guard (1...2).contains(parts.count), let way = ways[parts[0]] else { throw Outcome.arguments }
            let before = try read()
            try scroll(way, over: parts.count == 2 ? try locate(parts[1], in: before).frame : nil, before)
            try tell(since: before, &lines)
        case "home":
            guard rest.isEmpty else { throw Outcome.arguments }
            let before = try read()
            try screen.home()
            try tell(since: before, &lines)
        case "open":
            guard opens(rest) else { throw Outcome.arguments }
            let before = try? read()
            try screen.open(rest)
            try tell(since: before, opening: true, &lines)
        case "picture":
            guard ["", "anyway"].contains(rest) else { throw Outcome.arguments }
            if rest.isEmpty {
                let reading = try read()
                guard reading.entries.isEmpty else { throw Outcome.readInstead }
                guard !reading.partly else { throw Outcome.incomplete }
            }
            lines = ["PICTURE " + (try screen.picture())]
        default: throw Outcome.arguments
        }
    }

    // The app's own telling, and then whatever stands at the places it left unexplained: a web page or another part
    // that runs in a process of its own is not in the app's tree, but answers for a point.
    private func read(quick: Bool = false) throws -> Reading {
        let all = try screen.parts()
        guard let app = all.first else { throw Outcome.incomplete }
        // What only holds others, or fills the screen, does not say what is at a point of it.
        let small = { (part: Part) in !containers.contains(part.role) && part.frame.height < app.frame.height / 2 }
        let told = Set(all.map(\.key))
        var covered = all.filter { tells($0) && small($0) }.map(\.frame), found = [String: Part](), foreign = false, bare = 0, partly = false
        func look(_ stepX: Double, _ stepY: Double) throws {
            let rows = Array(stride(from: app.frame.minY + stepY / 2, to: app.frame.maxY, by: stepY)), begun = now()
            // Every fourth row first, then the ones between: what is large is found even where answers come slowly.
            for y in [0, 2, 1, 3].flatMap({ first in stride(from: first, to: rows.count, by: 4).map { rows[$0] } }) {
                if now() - begun > 3 { partly = true; return }
                for x in stride(from: app.frame.minX + stepX / 2, to: app.frame.maxX, by: stepX) {
                    let spot = CGPoint(x: x, y: y)
                    if covered.contains(where: { $0.contains(spot) }) { continue }
                    guard var part = try screen.part(at: spot) else { bare += 1; continue }
                    // The clock and the way back to another app are iOS's own.
                    if part.pid != app.pid, spot.y <= 62, part.frame.maxY <= 62 { continue }
                    if part.pid != app.pid { foreign = true }
                    guard tells(part), named(part), !containers.contains(part.role) || part.role == "AXGenericElement"
                    else { bare += 1; continue }
                    guard !told.contains(part.key) else { continue }
                    if part.frame.contains(spot) {
                        if small(part) { covered.append(part.frame) }
                    } else {
                        // A sheet or a widget of another process tells places within itself. It is where it answered.
                        let answered = CGRect(x: spot.x - 1, y: spot.y - 1, width: 2, height: 2)
                        part.frame = found[part.key]?.frame.union(answered) ?? answered
                    }
                    found[part.key] = part
                }
            }
        }
        func listed() -> [Part] {
            all + found.values.sorted { ($0.frame.minY, $0.frame.minX, $0.key) < ($1.frame.minY, $1.frame.minX, $1.key) }
        }
        try look(80, 60)
        let glance = listed(), blank = !foreign && Double(bare) > app.frame.width * app.frame.height / 80 / 60 * 0.6
        if foreign, !quick { try look(26, 13) }
        return try Reading(listed(), glance: glance, blank: blank, partly: partly)
    }

    private struct Target {
        let spot: CGPoint
        let size: CGSize
    }

    private func locate(_ ref: String, in reading: Reading) throws -> Part {
        let matches = reading.refs.indices.filter { reading.refs[$0] == ref }
        guard ref.count == 5 else { throw Outcome.arguments }
        guard let first = matches.first else { throw Outcome.stale }
        guard matches.count == 1 else { throw Outcome.ambiguous }
        return reading.parts[first]
    }

    // Where to touch a control: the spot it tells, or the middle of what the screen shows of it, and only when the
    // control or something within it is what is there.
    private func reach(_ ref: String, in reading: Reading) throws -> Target {
        let part = try locate(ref, in: reading), shown = part.frame.intersection(reading.app.frame)
        guard !shown.isNull, shown.width >= 1, shown.height >= 1 else { throw Outcome.offScreen }
        let spot = part.spot.flatMap { shown.contains($0) ? $0 : nil } ?? CGPoint(x: shown.midX, y: shown.midY)
        guard let hit = try screen.part(at: spot) else { throw Outcome.obscured }
        // Another process's part never counts as within: it may as well lie over the control. And what holds others is
        // not touched where one of them is.
        let within = hit.pid == part.pid && part.frame.insetBy(dx: -1, dy: -1).contains(hit.frame) && !containers.contains(part.role)
        guard hit.key == part.key || within else { throw Outcome.obscured }
        return Target(spot: spot, size: reading.app.frame.size)
    }

    private func touch(_ spot: CGPoint, of size: CGSize, _ turn: Turn, _ contact: Contact) throws {
        try screen.touch(turn.onPanel(CGPoint(x: spot.x / size.width, y: spot.y / size.height)), contact)
    }

    private func tap(_ target: Target) throws {
        let turn = try screen.turn()
        try touch(target.spot, of: target.size, turn, .start)
        pause(0.06)
        try touch(target.spot, of: target.size, turn, .end)
    }

    // One drag over less than half of the area, held at its end so that nothing coasts on.
    private func scroll(_ way: (Double, Double), over frame: CGRect?, _ reading: Reading) throws {
        let size = reading.app.frame.size
        // Away from the edges, where a drag belongs to iOS.
        let safe = CGRect(x: size.width * 0.1, y: size.height * 0.15, width: size.width * 0.8, height: size.height * 0.65)
        let area = frame.map { $0.intersection(safe) } ?? safe
        guard !area.isNull, area.width >= 20, area.height >= 20 else { throw Outcome.offScreen }
        let turn = try screen.turn(), reach = 0.4
        let spot = { (part: Double) in
            CGPoint(x: area.midX + way.0 * area.width * reach * (part - 0.5) * 2,
                    y: area.midY + way.1 * area.height * reach * (part - 0.5) * 2)
        }
        try touch(spot(0), of: size, turn, .start)
        for step in 1...20 {
            pause(0.012)
            try touch(spot(Double(step) / 20), of: size, turn, .position)
        }
        for _ in 0..<6 {
            pause(0.016)
            try touch(spot(1), of: size, turn, .position)
        }
        try touch(spot(1), of: size, turn, .end)
    }

    // Replaces what the field holds. Setting the text does not need the focus and an app may not notice it, so an x (a
    // 0 after text without letters, for a field of numbers) is typed after it and taken away again: to the app that is somebody editing, and it shows that keys arrive in this
    // field. A protected field is emptied, and after that typed into key by key; it is never read back.
    private func type(_ text: String, into ref: String, _ lines: inout [String]) throws {
        let before = try read(), part = try locate(ref, in: before)
        guard fields.contains(part.role), part.enabled else { throw Outcome.notEditable }
        let secret = part.subrole == "AXSecureTextField", keys = text.unicodeScalars.map(key)
        guard !secret || keys.allSatisfy({ $0 != nil }) else { throw Outcome.arguments }
        try tap(try reach(ref, in: before))
        pause(0.5)
        // Keys go wherever the focus is, so each one has to arrive in the field before the next is sent.
        func holds(_ check: (Part) -> Bool) throws {
            for _ in 0..<25 {
                // (A page tells the focus of everything in it.)
                if let field = try screen.again(part), field.key == part.key, field.subrole == part.subrole,
                   field.focused || field.pid != before.app.pid, check(field) { return }
                pause(0.02)
            }
            throw Outcome.differs
        }
        try screen.set(secret ? "" : text, in: part)
        try holds { secret ? $0.held == 0 : $0.value == text }
        try screen.press(usage: text.contains(where: \.isLetter) ? 27 : 39, shift: false)
        try holds { secret ? $0.held == 1 : $0.value.count == text.count + 1 && $0.value.hasPrefix(text) }
        try screen.press(usage: 42, shift: false)
        if secret {
            try holds { $0.held == 0 }
            for (count, (usage, shift)) in keys.compactMap({ $0 }).enumerated() {
                try screen.press(usage: usage, shift: shift)
                try holds { $0.held == count + 1 }
            }
        }
        let after = try settled(since: before)
        lines = told(before, after.reading) + partly(before.partly ? before : after.reading) + (after.resting ? [] : ["STILL_CHANGING"])
        if !secret, !after.reading.parts.contains(where: { $0.key == part.key && $0.value == text }) { throw Outcome.differs }
    }

    // Reads until the screen has been the same for 0.3 s. With nothing new it waits 1.5 s, and for something
    // that is being opened until it is there and tells what it is; at most 6 s in all.
    private func settled(since before: Reading?, opening: Bool = false) throws -> (reading: Reading, resting: Bool) {
        let begun = now()
        var last: Reading?, since = begun
        while true {
            let next = try? read(quick: true)
            if next == nil || next?.glance != last?.glance || next?.app.key != last?.app.key { since = now() }
            last = next ?? last
            let same = last?.glance == before?.glance && last?.app.key == before?.app.key
            let quiet = last != nil && now() - since >= 0.3 && (!same || now() - begun >= 1.5 && !opening) && !(opening && last?.onItsWay == true)
            if quiet || now() - begun >= 6 { return (try read(), last != nil && now() - since >= 0.3) }
            pause(0.1)
        }
    }

    private func tell(since before: Reading?, opening: Bool = false, _ lines: inout [String]) throws {
        let (after, resting) = try settled(since: before, opening: opening)
        lines = told(before, after) + partly(before?.partly == true ? before : after) + (resting ? [] : ["STILL_CHANGING"])
    }

    private func partly(_ reading: Reading?) -> [String] { reading?.partly == true ? ["PARTLY"] : [] }

    private func told(_ before: Reading?, _ after: Reading) -> [String] {
        guard let before, before.app.key == after.app.key else { return ["NEW APP", after.heading] + bounded(after.entries.map(Reading.show), next: true) }
        let old = Set(before.entries), new = Set(after.entries)
        let gone = before.entries.filter { !new.contains($0) }, came = after.entries.filter { !old.contains($0) }
        if gone.isEmpty, came.isEmpty { return ["NO_CHANGES"] }
        // Mostly another screen: the whole of it says more than two lists.
        if old.intersection(new).count * 3 < old.count { return ["NEW SCREEN", after.heading] + bounded(after.entries.map(Reading.show), next: true) }
        return bounded(gone.map { "- " + Reading.show($0) } + came.map { "+ " + Reading.show($0) })
    }
}

// An app's bundle identifier or an address with its scheme; nothing that could be read as an option.
func opens(_ target: String) -> Bool {
    target.range(of: #"^[A-Za-z0-9][A-Za-z0-9.-]*$"#, options: .regularExpression) != nil
        || target.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:\S+$"#, options: .regularExpression) != nil
}

// The key of a printable ASCII character on a US keyboard, as a USB usage.
func key(_ scalar: Unicode.Scalar) -> (UInt64, Bool)? {
    switch scalar {
    case "a"..."z": return (UInt64(scalar.value) - 97 + 4, false)
    case "A"..."Z": return (UInt64(scalar.value) - 65 + 4, true)
    case "1"..."9": return (UInt64(scalar.value) - 49 + 30, false)
    default:
        let rows: [(String, UInt64, Bool)] = [("0", 39, false), (" -=[]\\", 44, false), (";'`,./", 51, false),
                                              ("!@#$%^&*()", 30, true), ("_+{}|", 45, true), (":\"~<>?", 51, true)]
        for (row, first, shift) in rows {
            if let place = row.unicodeScalars.firstIndex(of: scalar) {
                return (first + UInt64(row.unicodeScalars.distance(from: row.unicodeScalars.startIndex, to: place)), shift)
            }
        }
        return nil
    }
}
