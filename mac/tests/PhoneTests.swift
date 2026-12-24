import CoreGraphics
import Foundation

// A made-up phone: a list of parts, and what a touch or a key does to them.
final class FakePhone: PhoneScreen {
    var app = Part(key: "1/0", pid: 1, role: "AXApplication", label: "Shop", frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    var listed = [Part]()
    var over = [Part]()             // Only a point tells these: a page, or what covers something.
    var sheet: (CGRect, [Part])?    // Another process: its parts tell places within the sheet.
    var turned = Turn.portrait
    var touches = [(CGPoint, Contact)]()
    var did = [String]()
    var onTouch: (CGPoint) -> Void = { _ in }
    var onKey: (UInt64, Bool) -> Void = { _, _ in }
    var broken = false
    var slow = 0.0
    var clock = 0.0
    var onTime: (Double) -> Void = { _ in }

    func parts() throws -> [Part] {
        if broken { throw Outcome.incomplete }
        reads += 1
        return [app] + listed
    }
    var asked = [CGPoint]()
    var reads = 0
    func parts(at spots: [CGPoint]) throws -> [Part?] {
        asked += spots
        return spots.map(what)
    }
    func part(at spot: CGPoint) throws -> Part? { try parts(at: [spot])[0] }
    func what(_ spot: CGPoint) -> Part? {
        clock += slow
        if let (area, parts) = sheet, area.contains(spot),
           let part = parts.first(where: { $0.frame.offsetBy(dx: area.minX, dy: area.minY).contains(spot) }) { return part }
        return over.last { $0.frame.contains(spot) } ?? listed.last { $0.frame.contains(spot) } ?? app
    }
    var pages = [Int32: [Part]]()
    func page(of pid: Int32) throws -> [Part]? { pages[pid] }
    var became: String?         // The key of the element that took the place of the one asked for.
    func again(_ part: Part) throws -> Part? {
        var now = listed.first { $0.key == part.key }
        if let became { now?.key = became }
        if now?.subrole == "AXSecureTextField" { now?.value = "" }
        return now
    }
    func turn() throws -> Turn { turned }
    var drew: Double?
    func drawn() -> TimeInterval? { drew }
    var deaf = 0        // How many texts it still lets go by.
    var readied = 0
    func ready() { readied += 1 }
    func touch(_ spot: CGPoint, _ contact: Contact) throws {
        touches.append((spot, contact))
        if contact == .end { onTouch(spot) }
    }
    func press(usage: UInt64, shift: Bool) throws {
        did.append("key \(usage)\(shift ? " shift" : "")")
        onKey(usage, shift)
    }
    func set(_ text: String, in part: Part) throws {
        did.append("set \(text)")
        if deaf > 0 { deaf -= 1; return }
        guard let place = listed.firstIndex(where: { $0.key == part.key }) else { return }
        if part.subrole == "AXSecureTextField" { listed[place].held = text.count } else { listed[place].value = text }
    }
    func home() throws { did.append("home") }
    func open(_ target: String) throws { did.append("open \(target)") }
    func picture() throws -> String { "400 800 /p.png" }
}

@main
enum PhoneTests {
    static var failed = 0

    static func expect(_ condition: Bool, _ message: String, line: UInt = #line) {
        guard !condition else { return }
        failed += 1
        print("FAILED line \(line): \(message)")
    }

    static func part(_ number: Int, _ role: String, _ label: String, _ x: Double, _ y: Double, _ width: Double = 100,
                     _ height: Double = 40, value: String = "", subrole: String = "", id: String = "", pid: Int32 = 1) -> Part {
        Part(key: "\(pid)/\(number)", pid: pid, role: role, subrole: subrole, label: label, value: value, id: id,
             frame: CGRect(x: x, y: y, width: width, height: height))
    }

    static func phone(_ fake: FakePhone) -> Phone {
        Phone(fake, now: { fake.clock }, pause: { fake.clock += $0; fake.onTime(fake.clock) })
    }

    static func ref(_ words: String, _ phone: Phone) -> String {
        String((phone.run("find " + words).lines.first ?? "").dropFirst().prefix(5))
    }

    static func last(_ command: String, _ phone: Phone) -> String {
        String((phone.run(command).lines.last ?? "").split(separator: " ", maxSplits: 2).last ?? "")
    }

    static func main() {
        reading()
        refs()
        touching()
        typing()
        waiting()
        turning()
        others()
        hollow()
        labels()
        resting()
        if failed > 0 { exit(1) }
        print("ok: Phone")
    }

    static func reading() {
        let fake = FakePhone(), one = phone(fake)
        fake.listed = [part(1, "AXGroup", "", 0, 0, 400, 800), part(2, "AXHeading", "Basket", 0, 60, value: "1"),
                       part(3, "AXButton", "Pay\nnow", 0, 120), part(4, "AXCheckBox", "Gift", 0, 180, value: "1", subrole: "AXSwitch"),
                       part(5, "AXTextField", "Name", 0, 240, value: "Ann"),
                       part(6, "AXTextField", "Code", 0, 300, value: "hunter2", subrole: "AXSecureTextField"),
                       part(7, "AXButton", "", 0, 360, id: "xmark"), part(8, "AXImage", "", 0, 420)]
        let lines = one.run("observe").lines
        expect(lines.first == "app \"Shop\" 400x800", "the app and its size come first: \(lines.first ?? "")")
        expect(lines.last == "DONE 1 OK", "the reply ends")
        let told = lines.dropFirst().dropLast().map { String($0.dropFirst(8)) }
        expect(told == ["heading \"Basket\"", "button \"Pay now\"", "switch \"Gift\" on", "field \"Name\" value=\"Ann\"",
                        "field \"Code\" protected", "button \"\" id=\"xmark\""], "the listing: \(told)")
        expect(!lines.joined().contains("hunter2"), "a protected value is not told")
        expect(one.run("find PAY button").lines.count == 2, "all words, in any case")
        expect(last("find nothing", one) == "NOT_FOUND", "nothing found")
        expect(last("picture", one) == "READ_INSTEAD", "a screen that tells itself is read")
        expect(one.run("picture anyway").lines.first == "PICTURE 400 800 /p.png", "unless it is asked for anyway")
        fake.listed = []
        expect(one.run("picture").ok, "a screen that tells nothing is pictured")

        // The letters of a keyboard are one line; a number pad stays.
        fake.listed = "qwertyuiopasdfghjklzxcvbnm".enumerated().map { part(100 + $0, "AXButton", String($1), Double($0 % 10) * 40, 600 + Double($0 / 10) * 50, 38, 45) }
            + [part(200, "AXButton", "shift", 0, 700, 38, 45, id: "shift")]
        expect(one.run("observe").lines.dropFirst().first == "keyboard", "a keyboard is one line")
        let letters = fake.listed
        fake.listed.append(part(300, "AXButton", "Done", 0, 100))
        fake.onTouch = { _ in fake.listed.removeAll { $0.label != "Done" } }
        var begun = fake.clock
        expect(one.run("tap \"Done\"").lines.first == "- keyboard" && fake.clock - begun < 1.4, "it went away, and nothing else")
        fake.onTouch = { _ in fake.listed += letters }
        begun = fake.clock
        expect(one.run("tap \"Done\"").lines.first == "+ keyboard" && fake.clock - begun < 1.4, "and came back")
        // One of another process that went away before the step is not told as what the step did.
        fake.onTouch = { _ in }
        fake.listed = [part(300, "AXButton", "Done", 0, 100)]
        fake.over = letters.map { var key = $0; (key.pid, key.key) = (2, "2" + key.key); return key }
        expect(one.run("observe").lines.contains("keyboard"), "a keyboard of another process")
        fake.over = []
        fake.clock += 1
        fake.drew = fake.clock
        let done = one.run("tap \"Done\"").lines
        expect(done.first == "NO_CHANGES", "only what the step did: \(done)")
        fake.drew = nil
        fake.listed = (0..<10).map { part(100 + $0, "AXButton", String($0), Double($0 % 3) * 100, 400 + Double($0 / 3) * 60) }
        expect(one.run("observe").lines.count == 12, "a number pad is told")

        // A page in a process of its own is found by asking the points nobody explains.
        fake.listed = [part(1, "AXButton", "Back", 0, 740)]
        fake.over = [part(1, "AXLink", "Terms", 30, 300, 60, 20, pid: 2), part(2, "AXTextField", "Email", 30, 200, 200, 20, pid: 2),
                     part(9, "AXGroup", "Page", 0, 70, 400, 640, pid: 2)].reversed()
        let page = one.run("observe").lines.dropFirst().dropLast().map { String($0.dropFirst(8)) }
        expect(page == ["button \"Back\"", "field \"Email\"", "link \"Terms\""], "the page's parts, from top to bottom: \(page)")
        // A page that names what it shows is asked only there, so that also what is small is found. A link over two lines
        // has nothing in its middle. What the app itself covers is left out.
        let ground = part(9, "AXGroup", "Page", 0, 70, 400, 640, pid: 2), tiny = part(3, "AXLink", "3", 311, 407, 6, 8, pid: 2)
        let wrapped = part(5, "AXLink", "Two lines", 10, 515, 380, 45, pid: 2)
        let gaps = [part(8, "AXGroup", "", 10, 515, 290, 20, pid: 2), part(8, "AXGroup", "", 100, 535, 290, 25, pid: 2)]
        fake.over = [ground, tiny, wrapped] + gaps
        fake.asked = []
        expect(!one.run("observe").lines.contains { $0.contains("\"3\"") }, "too small to be found by points")
        let blind = fake.asked.count
        fake.pages = [2: [tiny, wrapped, part(4, "AXLink", "Under", 10, 745, 40, 20, pid: 2)]]
        fake.asked = []
        let whole = one.run("observe").lines
        expect(whole.contains { $0.contains("\"3\"") } && whole.contains { $0.contains("Two lines") }, "named by the page: \(whole)")
        expect(!whole.contains { $0.contains("Under") }, "not what lies behind the app's own")
        expect(fake.asked.count < blind / 3, "with few questions: \(fake.asked.count), before \(blind)")
        fake.touches = []
        expect(one.run("tap \"Two lines\"").ok && fake.touches[0].0 == CGPoint(x: 16.0 / 400, y: 552.0 / 800), "its last line is touched: \(fake.touches.first?.0 ?? .zero)")
        // A frame within the page tells places of its own: then every point is asked, as without the page's help.
        fake.pages[2]?.append(part(6, "AXButton", "In a frame", 5, 5, 60, 30, pid: 2))
        fake.over.append(part(6, "AXButton", "In a frame", 209, 605, 60, 30, pid: 2))
        expect(one.run("observe").lines.contains { $0.contains("In a frame") }, "what the page does not place is searched for")
        fake.pages = [:]
        // A small control that changes is seen by the quick look before a step.
        fake.over = [ground, tiny, part(2, "AXLink", "Next", 30, 320, 60, 20, pid: 2)]
        fake.pages = [2: [tiny]]
        fake.clock = 10
        _ = one.run("observe")
        fake.drew = 11
        fake.clock = 12
        fake.over[1].label = "4"
        fake.onTouch = { _ in fake.over[1].label = "5" }
        let changes = one.run("tap \"Next\"").lines
        expect(changes.contains { $0.contains("- ") && $0.contains("\"4\"") } && !changes.contains { $0.contains("\"3\"") }, "told since the step, not since before it: \(changes)")
        fake.onTouch = { _ in }
        // Another one that says the same in the same place is not the one that was named.
        let next = ref("Next", one)
        fake.clock += 1
        fake.drew = fake.clock
        fake.over[2] = part(8, "AXLink", "Next", 30, 320, 60, 20, id: "step-2", pid: 2)
        fake.touches = []
        expect(last("tap \(next)", one) == "STALE" && fake.touches.isEmpty, "a control of a page that took the place of one like it")
        fake.drew = nil
        fake.pages = [:]
        // A sheet of another process tells places within itself and lies over an area that fills the screen.
        fake.over = []
        fake.listed = [part(1, "AXGroup", "dismiss popup", 0, 0, 400, 800)]
        fake.sheet = (CGRect(x: 0, y: 500, width: 400, height: 300),
                      [part(1, "AXButton", "Copy", 20, 10, 80, 100, pid: 3), part(2, "AXButton", "More", 220, 10, 80, 100, pid: 3)])
        let sheet = one.run("observe").lines.dropFirst().dropLast().map { String($0.dropFirst(8)) }
        expect(sheet == ["group \"dismiss popup\"", "button \"Copy\"", "button \"More\""], "the sheet's parts: \(sheet)")
        fake.touches = []
        expect(one.run("tap \(ref("More", one))").ok, "one of them is touched")
        let there = fake.touches.first.map { CGPoint(x: $0.0.x * 400, y: $0.0.y * 800) } ?? .zero
        expect(CGRect(x: 230, y: 530, width: 60, height: 60).contains(there), "where it is: \(there)")
        // Look-alikes in it: the quick looks place them less exactly, and it still counts as at rest.
        fake.sheet!.1 += [part(3, "AXButton", "Delete", 20, 140, 80, 100, pid: 3), part(4, "AXButton", "Delete", 220, 140, 80, 100, pid: 3)]
        _ = one.run("observe")
        fake.onTouch = { _ in fake.sheet!.1[0].label = "Copied" }
        let calm = one.run("tap \"More\"").lines
        fake.onTouch = { _ in fake.sheet!.1.removeLast() }
        begun = fake.clock
        let fewer = one.run("tap \"More\"").lines
        expect(fake.clock - begun < 1.4, "a change like any other, not waited for: \(fake.clock - begun)")
        expect(fewer.contains { $0.hasPrefix("- ") && $0.contains("Delete") } && !fewer.contains("STILL_CHANGING"), "one look-alike less: \(fewer)")
        fake.sheet!.1.append(part(4, "AXButton", "Delete", 220, 140, 80, 100, pid: 3))
        expect(calm.contains { $0.contains("Copied") } && !calm.contains("STILL_CHANGING"), "a sheet with look-alikes: \(calm)")
        fake.onTouch = { _ in }
        fake.sheet!.1.removeLast(2)
        fake.sheet!.0.origin = CGPoint(x: -50, y: 350)
        expect(last("tap \(ref("dismiss", one))", one) == "OBSCURED", "what holds others is not touched where one of them is")
        fake.sheet = nil
        // Slow answers: what is large is found, and that not every point was asked is told.
        fake.over = [part(1, "AXButton", "Send", 100, 700, 200, 50, pid: 2), part(9, "AXGroup", "Page", 0, 70, 400, 720, pid: 2)].reversed()
        fake.slow = 0.012
        let slow = one.run("observe").lines
        expect(slow.contains { $0.contains("Send") } && slow.dropLast().last == "PARTLY", "a slow page: \(slow)")
        expect(one.run("tap \(ref("Send", one))").lines.contains("PARTLY"), "told after a step too")
        fake.over.append(part(2, "AXLink", "Late", 57, 583, 16, 13, pid: 2))
        fake.drew = 0
        expect(!one.run("observe").lines.contains { $0.contains("Late") }, "not asked there")
        fake.slow = 0
        expect(one.run("tap \"Late\"").ok, "what was read in part is read again before a step, though nothing was drawn")
        fake.slow = 0.012
        fake.drew = nil
        fake.listed = []
        fake.over = [part(9, "AXGroup", "", 0, 70, 400, 720, pid: 2)]
        expect(last("picture", one) == "INCOMPLETE", "not every point was asked, so it is not known to tell nothing")
        fake.over = []
        fake.slow = 0
        expect(!one.run("observe").lines.contains("PARTLY"), "a quick one is asked everywhere")
        // iOS's own clock is not a page.
        fake.over = [part(1, "AXStaticText", "09:41", 0, 0, 400, 50, pid: 3)]
        expect(one.run("observe").lines.count == 2, "the status bar is left out")

        fake.broken = true
        expect(last("observe", one) == "INCOMPLETE", "a reading that failed is not a listing")
    }

    static func refs() {
        let fake = FakePhone(), one = phone(fake)
        fake.listed = [part(1, "AXButton", "Pay", 0, 100), part(2, "AXButton", "Add", 0, 200), part(3, "AXButton", "Add", 0, 300)]
        let pay = ref("Pay", one)
        let adds = one.run("find Add").lines.dropLast().map { String($0.dropFirst().prefix(5)) }
        expect(pay.count == 5 && Set(adds).count == 2, "look-alikes have names of their own")
        // In the same place, so that only their names tell them apart.
        fake.listed.append(part(4, "AXButton", "a\u{1}", 0, 400, id: "b"))
        fake.listed.append(part(5, "AXButton", "a", 0, 400, id: "\u{1}b"))
        expect(Set(one.run("find button").lines.dropLast().map { $0.prefix(7) }).count == 5, "a name that runs into the identifier")
        fake.listed.removeLast(2)
        fake.listed[0].frame.origin.y = 500
        fake.listed[0].key = "1/77"
        expect(ref("Pay", one) == pay, "a control that moved keeps its name")
        fake.listed.remove(at: 1)
        expect(last("tap \(adds[0])", one) == "STALE" && fake.touches.isEmpty, "a look-alike that went is not its neighbour")
        fake.listed[0].label = "Pay all"
        expect(last("tap \(pay)", one) == "STALE", "a renamed control is another one")
        fake.listed = [part(1, "AXButton", "Pay", 0, 100), part(2, "AXButton", "Pay", 0, 100)]
        expect(last("tap \(ref("Pay", one))", one) == "AMBIGUOUS", "two of the same in the same place")
        expect(last("tap 1", one) == "INVALID_REQUEST", "not a name")
    }

    static func touching() {
        let fake = FakePhone(), one = phone(fake)
        fake.listed = [part(1, "AXButton", "Pay", 100, 200), part(2, "AXCheckBox", "Gift", 0, 400, 400, 40, value: "0", subrole: "AXSwitch"),
                       part(3, "AXButton", "Far", 0, 900)]
        fake.listed[1].spot = CGPoint(x: 360, y: 420)
        fake.onTouch = { _ in fake.listed[1].value = "1" }
        let lines = one.run("tap \(ref("Gift", one))").lines
        expect(fake.touches.map(\.1) == [.start, .end], "a touch is put down and lifted")
        expect(fake.touches[0].0 == CGPoint(x: 0.9, y: 0.525), "at the spot the switch tells: \(fake.touches[0].0)")
        expect(lines.count == 3 && lines[0].hasPrefix("- ") && lines[0].hasSuffix("off") && lines[1].hasPrefix("+ ") && lines[1].hasSuffix("on"),
               "what changed is told: \(lines)")
        fake.touches = []
        expect(one.run("tap \(ref("Pay", one))").lines.first == "NO_CHANGES", "or that nothing did")
        expect(fake.touches[0].0 == CGPoint(x: 0.375, y: 0.275), "without a spot it is the middle")
        fake.touches = []
        expect(last("tap \(ref("Far", one))", one) == "OFF_SCREEN", "below the screen")
        fake.over = [part(9, "AXButton", "Accept", 0, 150, 400, 200)]
        expect(last("tap \(ref("Pay", one))", one) == "OBSCURED", "covered")
        fake.over = [part(9, "AXButton", "Accept", 0, 150, 400, 200, pid: 5)]
        expect(last("tap \(ref("Pay", one))", one) == "OBSCURED", "covered by another process")
        fake.over = [part(9, "AXButton", "Accept", 120, 205, 50, 30, pid: 5)]
        expect(last("tap \(ref("Pay button", one))", one) == "OBSCURED", "covered by something smaller of another process")
        expect(fake.touches.isEmpty, "none of these touched anything")
        fake.over = [part(9, "AXStaticText", "Pay", 110, 210, 50, 20)]
        expect(one.run("tap \(ref("Pay button", one))").ok, "its own label does not cover it")
        fake.touches = []
        expect(one.run("point 100 400").ok && fake.touches[0].0 == CGPoint(x: 0.25, y: 0.5), "a point")
        expect(last("point 400 10", one) == "OFF_SCREEN", "a point beside the screen")
        expect(last("point 1 2 3", one) == "INVALID_REQUEST", "not a point")
    }

    static func typing() {
        let fake = FakePhone(), one = phone(fake)
        fake.listed = [part(1, "AXTextField", "Name", 0, 100, value: "old"), part(2, "AXTextField", "Other", 0, 200, value: "SAME"),
                       part(3, "AXTextField", "Code", 0, 300, subrole: "AXSecureTextField"), part(4, "AXButton", "Pay", 0, 400)]
        // Keys go to the field with the focus, and a touch gives it.
        var focus: Int? = nil
        let onTouch = { (spot: CGPoint) in
            focus = fake.listed.firstIndex { $0.frame.contains(CGPoint(x: spot.x * 400, y: spot.y * 800)) }
            for place in fake.listed.indices { fake.listed[place].focused = place == focus }
        }
        let onKey = { (usage: UInt64, _: Bool) in
            guard let focus else { return }
            let removes = usage == 42, field = fake.listed[focus]
            if field.subrole == "AXSecureTextField" { fake.listed[focus].held = removes ? 0 : field.held + 1 }
            else { fake.listed[focus].value = removes ? String(field.value.dropLast()) : field.value + "x" }
        }
        fake.onTouch = onTouch
        fake.onKey = onKey
        let name = ref("Name", one), code = ref("Code", one)
        expect(one.run("type \(name) Zoë  O'Neil").ok && fake.listed[0].value == "Zoë  O'Neil", "text replaces what was there, spaces kept")
        expect(fake.did == ["set Zoë  O'Neil", "key 27", "key 42"], "set, and edited by a key: \(fake.did)")
        expect(last("type \(ref("Pay", one)) x", one) == "NOT_EDITABLE", "a button is not a field")
        expect(last("type \(name)", one) == "INVALID_REQUEST", "nothing to type")
        fake.onKey = { usage, shift in
            onKey(usage, shift)
            if usage == 42 { fake.listed[0].value = "SAME".lowercased() }
        }
        expect(last("type \(name) SAME", one) == "TEXT_DIFFERS", "a field that made something else of it, though another one holds the text")
        fake.onKey = onKey

        // An app that lets the text go by gets it again; one where something happened does not.
        for deaf in [1, 2] {
            (fake.did, fake.deaf, fake.listed[0].value) = ([], deaf, "Name")
            expect(one.run("type \(name) Ann").ok && fake.did == Array(repeating: "set Ann", count: deaf + 1) + ["key 27", "key 42"], "a text that went by: \(fake.did)")
        }
        (fake.did, fake.deaf, fake.listed[0].value) = ([], 9, "Name")
        expect(last("type \(name) Ann", one) == "TEXT_DIFFERS" && fake.did == ["set Ann", "set Ann", "set Ann"], "again twice at most: \(fake.did)")
        (fake.did, fake.deaf, fake.listed[0].value) = ([], 9, "Name")
        expect(last("type \(name) 1234", one) == "TEXT_DIFFERS" && fake.did == ["set 1234"], "a code only once: \(fake.did)")
        (fake.did, fake.deaf, fake.listed[2].held) = ([], 9, 3)
        expect(last("type \(code) aB1!", one) == "TEXT_DIFFERS" && fake.did == ["set "], "a protected field only once: \(fake.did)")
        fake.listed[2].held = 0
        // Not when the focus left, the field is gone or became another kind, another element took its place, or the field is one of a web page.
        for change in [{ fake.listed[0].focused = false }, { fake.listed[0].enabled = false }, { fake.listed[0].role = "AXStaticText" },
                       { fake.listed[0].subrole = "AXSecureTextField" }, { fake.listed.removeFirst() }, { fake.became = "1/98" }] as [() -> Void] {
            fake.listed[0].value = ""
            let listed = fake.listed
            (fake.did, fake.deaf) = ([], 9)
            fake.onTime = { _ in if fake.did == ["set Ann"], fake.listed.count == listed.count { change() } }
            expect(last("type \(name) Ann", one) == "TEXT_DIFFERS" && fake.did == ["set Ann"], "not set again: \(fake.did)")
            (fake.onTime, fake.became, fake.listed) = ({ _ in }, nil, listed)
        }
        let own = fake.listed[0]
        (fake.did, fake.deaf, fake.listed[0]) = ([], 9, part(1, "AXTextField", "Name", 0, 100, value: "old", pid: 2))
        expect(last("type \"Name\" Ann", one) == "TEXT_DIFFERS" && fake.did == ["set Ann"], "nor in a web page: \(fake.did)")
        fake.listed[0] = own
        (fake.did, fake.deaf, fake.listed[0].value) = ([], 0, "")
        var full: Double?
        fake.onTime = { if fake.listed[0].value == "Full", full == nil { full = $0 }; if let full, $0 > full + 0.05 { fake.listed[0].value = "" } }
        expect(last("type \(name) Full", one) == "TEXT_DIFFERS" && fake.did.filter { $0 == "set Full" }.count == 1, "a field that sent itself off: \(fake.did)")
        fake.onTime = { _ in }

        // A field that takes no other key, one that writes capitals, and one of numbers.
        fake.did = []
        fake.onKey = { _, _ in }
        expect(last("type \(name) Ann", one) == "TEXT_DIFFERS" && fake.did == ["set Ann", "key 27"], "nothing is taken away where nothing arrived: \(fake.did)")
        fake.onKey = { usage, shift in onKey(usage, shift); if usage == 27 { fake.listed[0].value = "AnnX" } }
        expect(one.run("type \(name) Ann").ok && fake.listed[0].value == "Ann", "a capital of the trial key")
        fake.onKey = { usage, _ in fake.listed[0].value = usage == 42 ? String(fake.listed[0].value.dropFirst()) : "x" + fake.listed[0].value }
        expect(one.run("type \(name) Ann").ok && fake.listed[0].value == "Ann", "the cursor before the text: \(fake.listed[0].value)")
        fake.onKey = { usage, shift in if usage == 42 { onKey(usage, shift) } else { fake.listed[0].value = "Axnn" } }
        fake.did = []
        expect(last("type \(name) Ann", one) == "TEXT_DIFFERS" && fake.did == ["set Ann", "key 27"], "the key amid the text: \(fake.did)")
        fake.did = []
        fake.onKey = { usage, shift in if usage == 39 || usage == 42 { onKey(usage, shift) } }
        expect(one.run("type \(name) 12.50").ok && fake.did == ["set 12.50", "key 39", "key 42"], "a field of numbers: \(fake.did)")
        fake.onKey = onKey
        fake.became = "1/99"
        fake.did = []
        expect(last("type \(code) aB1!", one) == "TEXT_DIFFERS" && fake.did == ["set "], "another element in its place: \(fake.did)")
        fake.became = nil
        fake.onKey = { usage, shift in if usage != 42 { onKey(usage, shift) } }
        fake.did = []
        expect(last("type \(code) aB1!", one) == "TEXT_DIFFERS" && fake.did == ["set ", "key 27", "key 42"], "the trial key stayed: \(fake.did)")
        fake.onKey = onKey

        fake.listed[2].held = 3
        fake.did = []
        let lines = one.run("type \(code) aB1!").lines
        let start = ["set ", "key 27", "key 42"]
        expect(lines.last?.hasSuffix(" OK") == true && fake.listed[2].held == 4, "a protected field holds as many characters: \(lines)")
        expect(fake.did == start + ["key 4", "key 5 shift", "key 30", "key 30 shift"], "a protected field gets keys: \(fake.did)")
        expect(!lines.joined().contains("aB1!"), "and is not told")
        // In the app and in a page, whose fields tell no focus of their own.
        for pid in [1, 2] as [Int32] {
            fake.listed[2].pid = pid
            let code = ref("Code", one)
            // The focus goes to another field right after the touch, or never comes.
            for other in [1, nil] as [Int?] {
                fake.listed[1].value = "SAME"
                fake.onTouch = { onTouch($0); focus = other; if pid == 1 { fake.listed[2].focused = false } }
                fake.did = []
                let missed = one.run("type \(code) aB1!").lines
                expect(missed.count == 1 && missed[0].hasSuffix("TEXT_DIFFERS"), "keys that do not arrive: \(missed)")
                expect(fake.did == (pid == 1 ? ["set "] : ["set ", "key 27"]), "none of the text's own is sent: \(fake.did)")
            }
            // It goes away after the second key: the third is not sent.
            fake.onTouch = onTouch
            fake.onKey = { usage, shift in
                onKey(usage, shift)
                if usage == 5 { focus = 1; if pid == 1 { fake.listed[2].focused = false } }
            }
            fake.did = []
            expect(last("type \(code) aB1!", one) == "TEXT_DIFFERS", "the focus left")
            expect(fake.did == start + ["key 4", "key 5 shift"] + (pid == 1 ? [] : ["key 30"]), "keys after the focus left: \(fake.did)")
            // The field starts to show its text.
            fake.onKey = { usage, shift in onKey(usage, shift); if usage == 4 { fake.listed[2].subrole = "" } }
            fake.did = []
            expect(last("type \(code) aB1!", one) == "TEXT_DIFFERS" && fake.did == start + ["key 4"], "a field that is no longer protected: \(fake.did)")
            fake.listed[2].subrole = "AXSecureTextField"
            fake.onKey = onKey
        }
        fake.listed[0].enabled = false
        expect(last("type \(name) x", one) == "NOT_EDITABLE", "a disabled field")
        fake.did = []
        expect(last("type \(ref("Code", one)) ä", one) == "INVALID_REQUEST" && fake.did.isEmpty, "a character without a key is refused before anything is typed")
        expect(key("~")! == (53, true) && key("0")! == (39, false) && key("?")! == (56, true) && key("\\")! == (49, false)
               && key("_")! == (45, true) && key(":")! == (51, true) && key(" ")! == (44, false) && key("|")! == (49, true), "the keys")
    }

    static func waiting() {
        let fake = FakePhone(), one = phone(fake)
        fake.listed = [part(1, "AXButton", "Pay", 0, 100), part(2, "AXButton", "Add", 0, 200), part(3, "AXButton", "Help", 0, 300)]
        // The answer comes a second after the touch.
        fake.onTouch = { _ in
            let due = fake.clock + 1
            fake.onTime = { if $0 >= due { fake.listed[0].label = "Paid" } }
        }
        expect(one.run("tap \(ref("Pay", one))").lines.contains { $0.hasPrefix("+ ") && $0.contains("Paid") }, "a late answer is waited for")
        fake.onTouch = { _ in fake.onTime = { fake.listed[1].label = "Add \($0)" } }
        expect(one.run("tap \(ref("Help", one))").lines.contains("STILL_CHANGING"), "a screen that never rests is told")
        fake.onTime = { _ in }
        fake.onTouch = { _ in fake.listed = [part(9, "AXHeading", "Done", 0, 100)] }
        let screen = one.run("tap \(ref("Help", one))").lines
        expect(screen.first == "NEW SCREEN" && screen.contains { $0.contains("Done") }, "another screen is told whole: \(screen)")
        // An alert that fades away: for a moment nothing is told, neither it nor the app under it.
        fake.onTouch = { _ in
            let due = fake.clock + 1
            fake.listed = []
            fake.onTime = { if $0 >= due { fake.listed = [part(10, "AXButton", "New", 0, 100)] } }
        }
        let under = one.run("tap \(ref("Done", one))").lines
        expect(under.contains { $0.contains("New\"") }, "what is under the alert: \(under)")
        fake.onTime = { _ in }
        // The same when what comes is found only by its points, all of it.
        fake.onTouch = { _ in
            let due = fake.clock + 1
            fake.listed = []
            fake.onTime = {
                if $0 >= due { fake.over = [part(20, "AXButton", "Pay", 0, 200, 200, 90, pid: 2)] }
                if $0 >= due + 0.2, fake.over.count == 1 { fake.over.append(part(21, "AXButton", "Later", 0, 400, 200, 90, pid: 2)) }
            }
        }
        let page = one.run("tap \(ref("New", one))").lines
        expect(page.contains { $0.contains("Pay\"") } && page.contains { $0.contains("Later\"") }, "a page under the alert: \(page)")
        fake.onTime = { _ in }
        (fake.over, fake.listed) = ([], [part(10, "AXButton", "New", 0, 100)])
        fake.onTouch = { _ in fake.listed = [] }
        var begun = fake.clock
        let none = one.run("tap \(ref("New", one))").lines
        expect(none.first == "NEW SCREEN" && fake.clock - begun < 3, "a screen that tells nothing is told as that, soon: \(none) \(fake.clock - begun)")
        begun = fake.clock
        expect(one.run("point 10 10").ok && fake.clock - begun < 2, "and is not waited for again: \(fake.clock - begun)")
        // Opening an app passes over iOS itself, and a page that comes late is waited for.
        let due = fake.clock + 3
        fake.app.label = " "
        fake.listed = []
        fake.onTime = {
            if $0 >= due - 1 { fake.app = part(0, "AXApplication", "Mail", 0, 0, 400, 800, pid: 4) }
            if $0 >= due { fake.listed = [part(1, "AXStaticText", "Inbox", 0, 100, 400, 600, pid: 4)] }
        }
        let opened = one.run("open com.example.mail").lines
        expect(fake.did == ["open com.example.mail"] && opened.first == "NEW APP" && opened.contains { $0.contains("Inbox") }, "opened: \(opened)")
        for bad in ["-x", "", "a b", "https:", "http://x y"] {
            expect(last("open \(bad)", one) == "INVALID_REQUEST", "not to be opened: \(bad)")
        }
        expect(opens("https://example.org/a?b=c") && opens("myapp://x"), "addresses")
    }

    static func turning() {
        let spot = CGPoint(x: 0.25, y: 0.1)
        expect(Turn.portrait.onPanel(spot) == spot, "upright")
        expect(Turn.upsideDown.onPanel(spot) == CGPoint(x: 0.75, y: 0.9), "upside down")
        // Measured on a simulator: a page told where it was touched.
        expect(Turn.right.onPanel(spot) == CGPoint(x: 0.9, y: 0.25), "landscape right")
        expect(Turn.left.onPanel(spot) == CGPoint(x: 0.1, y: 0.75), "landscape left")
        let fake = FakePhone(), one = phone(fake)
        fake.app.frame = CGRect(x: 0, y: 0, width: 800, height: 400)
        fake.turned = .right
        fake.listed = [part(1, "AXButton", "Pay", 150, 20)]
        _ = one.run("tap \(ref("Pay", one))")
        expect(fake.touches[0].0 == CGPoint(x: 0.9, y: 0.25), "a tap in landscape")
    }

    // A bar and a row of days that hold buttons and name none, behind a heading that reaches under the bar.
    static func hollow() {
        let fake = FakePhone(), one = phone(fake)
        var bar = part(1, "AXGroup", "", 0, 60, 400, 54), days = part(2, "AXGroup", "Which days?", 20, 262, 360, 44)
        var tabs = part(3, "AXGroup", "Tab Bar", 0, 720, 400, 80), page = part(4, "AXGroup", "", 0, 0, 400, 800)
        (bar.leaf, days.leaf, tabs.leaf, page.leaf) = (true, true, true, true)
        fake.listed = [page, bar, days, tabs, part(5, "AXHeading", "Two to go", 0, -5, 400, 320)]
        fake.over = (0..<7).map { part(10 + $0, "AXButton", "Day \($0)", 20 + Double($0) * 52, 262, 46, 44) }
            + (0..<4).map { part(20 + $0, "AXRadioButton", "Tab \($0)", 22 + Double($0) * 83, 724, 104, 54) }
            + [part(30, "AXButton", "Account", 16, 66, 36, 36), part(31, "AXButton", "New", 346, 66, 35, 36)]
        let lines = one.run("observe").lines.joined(separator: "\n")
        for wanted in (0..<7).map({ "Day \($0)" }) + (0..<4).map({ "Tab \($0)" }) + ["Account", "New"] {
            expect(lines.contains("\"\(wanted)\""), "\(wanted) is listed")
        }
        expect(fake.asked.count < 500, "an area that fills the screen is not searched finely: \(fake.asked.count)")
        fake.onTouch = { _ in fake.over[1].selected = true }
        let begun = fake.clock
        expect(one.run("tap \"Day 1\"").lines.contains { $0.hasPrefix("+ ") && $0.contains("selected") }, "a change of one of them is told")
        expect(fake.clock - begun < 1, "and noticed at once: \(fake.clock - begun)")
        // Off the screen there is nothing to ask.
        fake.asked = []
        fake.listed[2].frame.origin.y = 900
        _ = one.run("observe")
        expect(fake.asked.allSatisfy { $0.y < 800 }, "only the screen is asked")
        // Slow answers: a row is not looked into without an end.
        fake.listed = (0..<9).map { var row = part(40 + $0, "AXGroup", "", 0, Double($0) * 80, 400, 80); row.leaf = true; return row }
        fake.slow = 0.05
        expect(one.run("observe").lines.contains("PARTLY"), "told when it was cut short")
    }

    static func labels() {
        let fake = FakePhone(), one = phone(fake)
        fake.listed = [part(1, "AXHeading", "Pay", 0, 40), part(2, "AXButton", "Pay", 0, 100), part(3, "AXButton", "Pay later", 0, 200),
                       part(4, "AXTextField", "Full name", 0, 300), part(5, "AXButton", "Add", 0, 400), part(6, "AXButton", "Add", 0, 500),
                       part(7, "AXButton", "Say \"hi\"", 0, 600), part(8, "AXStaticText", "Terms", 0, 700)]
        fake.onTouch = { spot in fake.listed[3].focused = CGRect(x: 0, y: 300, width: 100, height: 40).contains(CGPoint(x: spot.x * 400, y: spot.y * 800)) }
        fake.onKey = { usage, _ in fake.listed[3].value = usage == 42 ? String(fake.listed[3].value.dropLast()) : fake.listed[3].value + "x" }
        func touched(_ command: String) -> Double { fake.touches = []; _ = one.run(command); return ((fake.touches.first?.0.y ?? 0) * 800).rounded() }
        expect(touched("tap \"Pay\"") == 120, "the control with the whole label, not the heading and not a longer one")
        expect(touched("tap \"Pay l\"") == 220, "the start of only one label")
        expect(touched("tap \"Say \\\"hi\\\"\"") == 620, "a label written as it is listed")
        expect(last("tap \"Ad\"", one) == "AMBIGUOUS" && last("tap \"Add\"", one) == "AMBIGUOUS", "two that fit")
        expect(last("tap \"Buy\"", one) == "NOT_FOUND" && last("tap \"Term\"", one) == "NOT_FOUND", "none, or only the start of a text")
        expect(touched("tap \"Terms\"") == 720, "a text that no control shares its label with")
        expect(last("tap \"\"", one) == "INVALID_REQUEST", "no label")
        expect(one.run("type \"Full name\" Ann Lee").ok && fake.listed[3].value == "Ann Lee", "a field by its label: \(fake.listed[3].value)")
        expect(last("type \"Full name\"", one) == "INVALID_REQUEST", "a label and nothing to type")
        fake.listed[3].label = "Size 6\" tall"
        expect(one.run("type \"Size 6\\\" tall\" 72 cm").ok && fake.listed[3].value == "72 cm", "a label with a quotation mark and a space: \(fake.listed[3].value)")
        fake.listed[3].label = "Full name"
        // An empty field without a label shows a word of its own, which is its value.
        let named = fake.listed
        (fake.listed[3].label, fake.listed[3].value) = ("", "Title")
        expect(one.run("type \"Title\" Tea").ok && fake.listed[3].value == "Tea", "a field by the word it shows: \(fake.listed[3].value)")
        expect(last("type \"Te\" Tea", one) == "NOT_FOUND", "not by a part of it")
        fake.listed[3].value = "Pay l"
        expect(touched("tap \"Pay l\"") == 320, "what a field shows whole, before the start of another label")
        fake.listed[3].value = "Terms"
        expect(touched("tap \"Terms\"") == 720, "what has the label, before what a field shows")
        for change in [{ $0.subrole = "AXSecureTextField" }, { $0.label = "Full name" }, { $0.role = "AXSlider" }] as [(inout Part) -> Void] {
            let kept = fake.listed[3]
            fake.listed[3].value = "Title"
            change(&fake.listed[3])
            expect(last("tap \"Title\"", one) == "NOT_FOUND", "not a protected field, one with a label, or another control")
            fake.listed[3] = kept
        }
        fake.listed = named
        // An identifier that comes late changes the name, not the control.
        let early = ref("later", one)
        fake.listed[2].id = "pay.later"
        fake.touches = []
        expect(one.run("tap \(early)").ok && fake.touches.first?.0.y == 0.275, "the name from before the identifier")
        expect(ref("later", one) != early, "which has another name now")
        fake.listed[2].frame.origin.y = 240
        expect(last("tap \(early)", one) == "STALE", "not in another place")
        fake.listed[2].frame.origin.y = 200
        fake.listed[2].key = "1/99"
        expect(last("tap \(early)", one) == "STALE", "not another element")
        fake.listed[2].key = "1/3"
        for change in [{ $0.label = "Pay never" }, { $0.role = "AXLink" }, { $0.subrole = "AXToggle" }] as [(inout Part) -> Void] {
            let kept = fake.listed[2]
            change(&fake.listed[2])
            expect(last("tap \(early)", one) == "STALE", "not one that is something else now")
            fake.listed[2] = kept
        }
        // Two that cannot be told apart share a name; it never becomes one of them.
        let whole = fake.listed
        fake.listed[2].id = ""
        let alone = ref("later", one)
        fake.listed.append(fake.listed[2])
        fake.listed[fake.listed.count - 1].key = "1/98"
        let shared = ref("later", one)
        expect(shared != alone && last("tap \(shared)", one) == "AMBIGUOUS", "two of one name")
        expect(last("tap \(alone)", one) == "STALE", "a name that changed because of the other one, not of an identifier")
        for place in [2, fake.listed.count - 1] { fake.listed[place].id = "pay.\(place)" }
        expect(last("tap \(shared)", one) == "STALE", "neither of the two")
        fake.listed = whole
        expect(last("scroll down \"Full name\"", one) == "OK", "a scroll over a label with a space")
    }

    // While the display draws nothing, the screen of the last step is the screen of the next.
    static func resting() {
        let fake = FakePhone(), one = phone(fake)
        fake.listed = [part(1, "AXButton", "Pay", 0, 100), part(2, "AXButton", "Add", 0, 200)]
        fake.drew = -1
        _ = one.run("observe")
        func reads(_ command: String) -> Int { fake.reads = 0; fake.onTouch = { _ in fake.did.append("\(fake.reads)") }; fake.did = []; _ = one.run(command); return Int(fake.did.first ?? "") ?? -1 }
        expect(reads("tap \"Pay\"") == 0, "not read again before the touch")
        expect(reads("tap \"Add\"") == 0, "nor after a step")
        fake.clock += 1
        fake.drew = fake.clock
        expect(reads("tap \"Pay\"") == 1, "looked at again once something was drawn")
        fake.clock += 1
        fake.drew = fake.clock
        fake.listed[0].frame.origin.y = 300
        fake.touches = []
        expect(one.run("tap \"Pay\"").ok && fake.touches[0].0.y == 0.4, "a control that moved is touched where it is now")
        fake.listed[0].frame.origin.y = 100
        // Another element that tells the same is touched as the one that is there now.
        fake.listed[0].key = "1/77"
        fake.clock += 1
        fake.drew = fake.clock
        expect(one.run("tap \"Pay\"").ok, "an element that took the place of one like it")
        // A bar without a name came: what it holds is found before the step.
        var bar = part(30, "AXGroup", "", 0, 640, 400, 60)
        bar.leaf = true
        fake.listed.append(bar)
        fake.over = [part(31, "AXButton", "Tiny", 207, 662, 20, 20)]
        fake.clock += 1
        fake.drew = fake.clock
        expect(one.run("tap \"Tiny\"").ok, "a bar that came since the last look")
        fake.listed.removeLast()
        // A quick look that did not get round proves nothing.
        fake.over = [part(1, "AXButton", "Send", 100, 600, 200, 50, pid: 2)]
        _ = one.run("observe")
        fake.clock += 1
        fake.drew = fake.clock
        fake.slow = 0.09
        expect(reads("tap \"Pay\"") == 2, "read again when the quick look was cut short")
        (fake.slow, fake.over) = (0, [])
        _ = one.run("observe")
        fake.drew = nil
        expect(reads("tap \"Pay\"") == 1, "and while it is not known")
        fake.drew = -1
        _ = one.run("observe")
        fake.over = [part(9, "AXButton", "Accept", 0, 90, 400, 60)]
        fake.touches = []
        expect(last("tap \"Pay\"", one) == "OBSCURED" && fake.touches.isEmpty, "what is at the spot is asked all the same")
        fake.over = []
        fake.listed[0].label = "Paid"
        fake.reads = 0
        _ = one.run("observe")
        expect(fake.reads == 1 && last("tap \"Paid\"", one) == "OK", "`observe` always reads")
        fake.readied = 0
        _ = one.run("observe")
        expect(fake.readied == 0, "looking sends nothing")
        _ = one.run("tap \"Paid\"")
        expect(fake.readied > 0, "a step connects")
    }

    static func others() {
        let fake = FakePhone(), one = phone(fake)
        fake.listed = [part(1, "AXButton", "Pay", 0, 100)]
        expect(one.run("scroll down").ok, "scrolls")
        let ys = fake.touches.map(\.0.y)
        expect(fake.touches.first?.1 == .start && fake.touches.last?.1 == .end && ys.first! > ys.last!, "down moves the finger up")
        expect(ys.allSatisfy { $0 > 0.1 && $0 < 0.9 }, "away from the edges")
        let moves = zip(ys, ys.dropFirst()).map { $0 - $1 }.filter { $0 > 0 }
        expect(moves.last! < moves.first! / 100, "the finger rests before it is lifted, so that the page does not run on: \(moves.last! / moves.first!)")
        expect(last("scroll sideways", one) == "INVALID_REQUEST", "a direction")
        expect(one.run("key Enter").ok && fake.did == ["key 40"], "a key")
        expect(last("key F5", one) == "INVALID_REQUEST", "not a key")
        expect(one.run("home").ok && fake.did.last == "home", "home")
        for bad in ["", "tap", "dance", "observe 0", "observe x", "find", "home now", "picture now", "tap \u{7}"] {
            expect(last(bad, one) == "INVALID_REQUEST", "refused: \(bad)")
        }
    }
}
