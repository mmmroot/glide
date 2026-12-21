import Foundation

@main
enum PolicyTests {
    static func main() {
        let url = "https://example.org/g/demo"
        let target = Target(url, "Résumé")!
        for invalid in ["http://example.org/", "https://127.0.0.1/", "https://user@example.org/",
                        "https://example.org:443/", "https://example.org./", "https://-example.org/",
                        "https://example..org/", "https://EXAMPLE.org/", "https://example.org/../",
                        url + "?token", url + "#x", url + "%2F", url + "\n", url + "//"] {
            precondition(Target(invalid, "Test") == nil)
        }
        precondition(Target(url, "") == nil)
        var evidence = Evidence(documents: [url], pages: [url], headings: ["Re\u{301}sume\u{301}"])
        precondition(!evidence.matches(target))
        precondition(evidence.inspect("AXRadioButton", "AXTabButton"))
        precondition(evidence.matches(target))
        for key in [\Evidence.documents, \.pages, \.headings] {
            var changed = evidence
            changed[keyPath: key] += changed[keyPath: key]
            precondition(!changed.matches(target))
            changed[keyPath: key] = ["different"]
            precondition(!changed.matches(target))
            changed[keyPath: key] = []
            precondition(!changed.matches(target))
        }
        for role in ["AXSheet", "AXPopover", "AXMenu", "AXDialog", "AXAlert"] {
            var modal = evidence
            precondition(!modal.inspect(role, nil) && !modal.matches(target))
        }
        precondition(!evidence.inspect("AXTextField", nil))
        precondition(evidence.inspect("AXRadioButton", "AXTabButton"))
        precondition(!evidence.matches(target))
        print("Observation policy passed")
    }
}
