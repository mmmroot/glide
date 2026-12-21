import ApplicationServices
import Foundation
import Security

func rejects(_ expected: Outcome, _ test: () throws -> Void) {
    do { try test(); fatalError("accepted invalid evidence") }
    catch let reason as Outcome { precondition(reason == expected) }
    catch { fatalError("unexpected error") }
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
        let game = try Request(["--twetris-check"])
        precondition(game.checkGame && !game.open && !game.activate)
        precondition(game.url.absoluteString == "https://twetch.com/g/twetris")
        for fields in [["--open", "--twetris-check"], ["--activate", "--twetris-check"],
                       ["--twetris-check"] + args, ["--twetris-practice"]] {
            rejects(.arguments) { _ = try Request(fields) }
        }
        for role in ["AXTextField", "AXComboBox", "AXSearchField", "AXTextArea", "AXLink", "AXSecureTextField"] {
            let source = try LabelSource.source(role: role, subrole: nil)
            precondition(source == .skip)
        }
        rejects(.embedded) { _ = try LabelSource.source(role: "AXWebArea", subrole: nil) }
        rejects(.interrupted) { _ = try LabelSource.source(role: "AXSheet", subrole: nil) }
        precondition(Clue.classify("free play").contains(.free))
        precondition(Clue.classify("Free play for $1") == [.cost])
        precondition(Clue.classify("practice mode") == [.practice])
        precondition(Clue.classify("WIN $1") == [.cost, .reward])
        precondition(Clue.classify("paid drop") == [.cost])
        var signals = Signals()
        signals.add("Wallet", inRegion: false)
        precondition(signals.summary == "PAGE_SIGNALS_UNSCOPED WALLET PLAY_UNVERIFIED")
        try signals.region()
        rejects(.regions) { try signals.region() }
        signals.add("practice", inRegion: true)
        signals.add("Prize pool", inRegion: true)
        precondition(signals.summary == "REGION_SIGNALS PRACTICE REWARD PLAY_UNVERIFIED")
        print("Glide Chrome policy passed")
    }
}
