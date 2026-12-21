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
        precondition(!request.open && opening.open)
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
        for role in ["AXDialog", "AXSheet", "AXMenu", "AXPopover", "AXAlert"] {
            rejects(.interrupted) { _ = try inspectChildren(role: role, subrole: nil) }
        }
        try requireSignature(errSecSuccess)
        rejects(.changed) { try requireSignature(errSecCSStaticCodeChanged) }
        rejects(.identity) { try requireSignature(errSecCSUnsigned) }
        print("Glide Chrome policy passed")
    }
}
