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
        guard case .findTwetris = try Command(["--find-twetris"]) else { fatalError() }
        for bad in [["--find-twetris", "target"], ["--open", "--find-twetris"], ["--activate", "--find-twetris"]] {
            rejects(.arguments) { _ = try Command(bad) }
        }
        let tw = WindowURL.target
        precondition(WindowURL.matches(tw as CFString) == true)
        precondition(WindowURL.matches(URL(string: tw)! as CFURL) == true)
        precondition(WindowURL.matches(URL(string: "game", relativeTo: URL(string: tw))! as CFURL) == nil)
        for wrong in [tw + "/", tw + "?x", tw + "#", tw.uppercased(), "https://twetch.com@other.org/g/twetris"] {
            precondition(WindowURL.matches(wrong as CFString) == false)
        }
        precondition(WindowURL.matches(nil) == nil)
        precondition(WindowURL.matches("" as CFString) == nil)
        precondition(WindowURL.matches(NSNumber(value: 1)) == nil)
        var hits = WindowMatch<Int>(front: 1, chrome: 2)
        rejects(.notFound) { _ = try hits.result(after: hits) }
        try hits.record(1, matches: true)
        let background = try hits.result(after: hits)
        precondition(background == "FOUND_BACKGROUND")
        var active = hits
        active.front = 2
        rejects(.incomplete) { _ = try active.result(after: active) }
        active.focused = 1
        rejects(.focus) { _ = try active.result(after: hits) }
        let foreground = try active.result(after: active)
        precondition(foreground == "FOUND_FOREGROUND")
        try active.record(2, matches: false)
        active.focused = 2
        let behind = try active.result(after: active)
        precondition(behind == "FOUND_BACKGROUND")
        rejects(.incomplete) { try hits.record(1, matches: true) }
        try hits.record(2, matches: nil)
        rejects(.incomplete) { _ = try hits.result(after: hits) }
        try hits.record(3, matches: true)
        rejects(.ambiguous) { _ = try hits.result(after: hits) }
        precondition(hits.multipleSummary(after: hits) == "BACKGROUND_MATCHES=2 FOREGROUND_MATCHES=0 PARTIAL")
        precondition(hits.multipleSummary(after: active) == nil)
        var duplicate = WindowMatch<Int>(focused: 1, front: 1, chrome: 1)
        try duplicate.record(1, matches: true)
        try duplicate.record(2, matches: true)
        precondition(duplicate.multipleSummary(after: duplicate) == "BACKGROUND_MATCHES=1 FOREGROUND_MATCHES=1")
        duplicate.focused = 3
        precondition(duplicate.multipleSummary(after: duplicate) == nil)
        try duplicate.record(3, matches: false)
        precondition(duplicate.multipleSummary(after: duplicate) == "BACKGROUND_MATCHES=2 FOREGROUND_MATCHES=0")
        var absent = WindowMatch<Int>(front: 1, chrome: 1)
        try absent.record(1, matches: false)
        rejects(.incomplete) { _ = try absent.result(after: absent) }
        absent.focused = 3
        rejects(.incomplete) { _ = try absent.result(after: absent) }
        absent.focused = 1
        rejects(.notFound) { _ = try absent.result(after: absent) }
        precondition(WindowURL.matches(URL(string: tw + "/")! as CFURL) == false)
        duplicate.focused = nil
        precondition(duplicate.multipleSummary(after: duplicate) == nil)
        for id in 4...32 { try hits.record(id, matches: false) }
        rejects(.incomplete) { try hits.record(33, matches: false) }
        guard case .pickTwetris = try Command(["--pick-twetris"]) else { fatalError() }
        rejects(.arguments) { _ = try Command(["--pick-twetris", "--activate"]) }
        rejects(.incomplete) { _ = try duplicate.pick(after: duplicate) }
        duplicate.focused = 1
        let behindActive = try duplicate.pick(after: duplicate)
        precondition(behindActive == 2)
        duplicate.front = 44
        let firstMatch = try duplicate.pick(after: duplicate)
        precondition(firstMatch == 1)
        var reverse = duplicate
        reverse.targets.reverse()
        rejects(.focus) { _ = try reverse.pick(after: duplicate) }
        rejects(.identity) { try requireOwner(.success, owner: 0, expected: 0) }
        for args in [["--open", "--pick-twetris"], ["--activate", "--pick-twetris"], ["--pick-twetris", "target"]] {
            rejects(.arguments) { _ = try Command(args) }
        }
        rejects(.notFound) { _ = try absent.pick(after: absent) }
        absent.targets = [1]
        rejects(.notFound) { _ = try absent.pick(after: absent) }
        absent.partial = true
        rejects(.incomplete) { _ = try absent.pick(after: absent) }
        absent.focused = 99
        rejects(.incomplete) { _ = try absent.pick(after: absent) }
        rejects(.focus) { _ = try reverse.result(after: duplicate) }
        var missing = WindowMatch<Int>(front: 44, chrome: 1)
        try missing.record(1, matches: false)
        rejects(.notFound) { _ = try missing.pick(after: missing) }
        try missing.record(2, matches: nil)
        rejects(.incomplete) { _ = try missing.pick(after: missing) }
        duplicate.partial = true
        duplicate.front = 1
        let partialBehind = try duplicate.pick(after: duplicate)
        precondition(partialBehind == 2)
        duplicate.front = 44
        let partialPick = try duplicate.pick(after: duplicate)
        precondition(partialPick == 1)
        try requireOwner(.success, owner: 4, expected: 4)
        rejects(.identity) { try requireOwner(.success, owner: 3, expected: 4) }
        rejects(.identity) { try requireOwner(.cannotComplete, owner: 4, expected: 4) }
        print("Glide Chrome policy passed")
    }
}
