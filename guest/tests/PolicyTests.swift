import CoreGraphics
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
        var one = Evidence(documents: [url], pages: [url], tabs: 1)
        one.heading(["", target.heading, target.heading])
        precondition(one.inspect("AXRadioButton", "AXTabButton", insidePage: true))
        precondition(one.matches(target))
        for role in ["AXTextArea", "AXComboBox", "AXSearchField"] {
            precondition(!one.inspect(role, nil) && one.matches(target))
        }
        for sub in ["AXSecureTextField", "AXDialog", "AXSystemDialog", "AXApplicationAlert",
                    "AXApplicationDialog", "AXStandardWindowModal"] {
            var issue = one
            precondition(!issue.inspect("AXGroup", sub) && !issue.matches(target))
        }
        one.heading(["wrong", target.heading])
        precondition(!one.matches(target))
        precondition(!one.inspect("AXDrawer", nil))
        let frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let other = frame.offsetBy(dx: 400, dy: 0)
        precondition(unobstructed(frame, candidate: frame, above: [other]))
        precondition(!unobstructed(frame, candidate: other, above: []))
        precondition(!unobstructed(frame, candidate: frame, above: [frame]))
        precondition(Target(url, String(repeating: "é", count: 81)) == nil)
        precondition(Target(url, "X\n") == nil)
        for host in ["a-.org", "example.123", String(repeating: "a", count: 64) + ".org",
                     String(repeating: "a.", count: 130) + "org"] {
            precondition(Target("https://\(host)/", "Test") == nil)
        }
        precondition(isSafariPath("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"))
        precondition(!isSafariPath("/tmp/Safari.app"))
        let nc = "com.apple.notificationcenterui"
        precondition(isSystemPlane(nc, 21, frame, frame))
        precondition(!isSystemPlane(nc, 21, other, frame))
        precondition(!isSystemPlane(nc, 20, frame, frame))
        precondition(!isSystemPlane("other", 21, frame, frame))
        precondition(isEmptyContainer("AXGroup", "AXHostingView"))
        precondition(!isEmptyContainer("AXGroup", "AXNotificationCenterAlert"))
        precondition(!isEmptyContainer("AXButton", nil))
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        var available = [frame]
        precondition(consumeWidget(frame, &available, screen))
        precondition(!consumeWidget(frame, &available, screen))
        available = [other]
        precondition(!consumeWidget(frame, &available, screen))
        available = [frame, frame]
        precondition(!consumeWidget(frame, &available, screen))
        precondition(available == [frame, frame])
        for invalid in [CGRect.zero, .null, .infinite, screen,
                        CGRect(x: -1, y: 0, width: 200, height: 100),
                        CGRect(x: 700, y: 0, width: 200, height: 100),
                        CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10),
                        CGRect(x: CGFloat.infinity, y: 0, width: 10, height: 10),
                        CGRect(x: 0, y: 0, width: -1, height: 4), CGRect(x: 0, y: 0, width: 3, height: 0)] {
            available = [invalid]
            precondition(!consumeWidget(invalid, &available, screen))
            precondition(available.count == 1)
            precondition(available[0].origin.x.bitPattern == invalid.origin.x.bitPattern)
            precondition(available[0].origin.y.bitPattern == invalid.origin.y.bitPattern)
            precondition(available[0].size.width.bitPattern == invalid.size.width.bitPattern)
            precondition(available[0].size.height.bitPattern == invalid.size.height.bitPattern)
        }
        precondition(!supportedHeadingChildren(count: -1, role: nil, text: nil))
        precondition(supportedHeadingChildren(count: 0, role: nil, text: nil))
        precondition(supportedHeadingChildren(count: 1, role: "AXStaticText", text: "A"))
        precondition(!supportedHeadingChildren(count: 2, role: "AXStaticText", text: "A"))
        precondition(!supportedHeadingChildren(count: 1, role: "AXGroup", text: "A"))
        precondition(!supportedHeadingChildren(count: 1, role: "AXStaticText", text: nil))
        print("Observation policy passed")
    }
}
