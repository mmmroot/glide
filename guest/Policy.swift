import CoreGraphics
import Foundation

struct Target {
    let url: String
    let heading: String

    init?(_ url: String, _ heading: String) {
        guard url.utf8.count <= 1024, !heading.isEmpty, heading.utf8.count <= 160,
              heading.rangeOfCharacter(from: .controlCharacters) == nil,
              url.range(of: #"\Ahttps://[a-z0-9.-]+/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-]*\z"#,
                        options: .regularExpression) != nil,
              let host = URL(string: url)?.host, host.count <= 253, host.contains("."),
              let suffix = host.split(separator: ".").last, suffix.allSatisfy({ $0.isLetter }),
              host.components(separatedBy: ".").allSatisfy({
                  !$0.isEmpty && $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-")
              }) else { return nil }
        self.url = url
        self.heading = heading
    }
}

struct Evidence {
    var documents = [String]()
    var pages = [String]()
    var headings = [String]()
    var tabs = 0
    var blocked = false

    mutating func heading(_ labels: [String]) {
        let values = Set(labels.filter { !$0.isEmpty })
        if values.count > 1 { blocked = true }
        if values.count == 1, let value = values.first { headings.append(value) }
    }

    mutating func inspect(_ role: String, _ subrole: String?, insidePage: Bool = false) -> Bool {
        if ["AXSheet", "AXDialog", "AXPopover", "AXMenu", "AXDrawer", "AXAlert"].contains(role)
            || ["AXDialog", "AXSystemDialog", "AXSecureTextField", "AXApplicationAlert",
                "AXApplicationDialog", "AXStandardWindowModal"].contains(subrole ?? "") {
            blocked = true
        }
        if !insidePage && role == "AXRadioButton" && subrole == "AXTabButton" { tabs += 1 }
        return !blocked && !["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
    }

    func matches(_ target: Target) -> Bool {
        !blocked && tabs == 1 && documents == [target.url] && pages == [target.url]
            && headings.filter { $0 == target.heading }.count == 1
    }
}

func unobstructed(_ frame: CGRect, candidate: CGRect, above: [CGRect]) -> Bool {
    !frame.isEmpty && frame == candidate && !above.contains { $0.intersects(frame) }
}

// Tahoe's two compositor surfaces cover the display even with no UI presented.
func isSystemPlane(_ bundle: String, _ layer: Int, _ bounds: CGRect, _ screen: CGRect) -> Bool {
    bounds == screen && ((layer == 20 && bundle == "com.apple.dock")
        || (layer == 21 && bundle == "com.apple.notificationcenterui"))
}

func isEmptyContainer(_ role: String?, _ subrole: String?) -> Bool {
    (role == "AXGroup" || role == "AXScrollArea") && (subrole == nil || subrole == "AXHostingView")
}

func isSafariPath(_ path: String) -> Bool {
    ["/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
     "/Applications/Safari.app", "/System/Cryptexes/App/System/Applications/Safari.app",
     "/System/Cryptexes/App/Applications/Safari.app"].contains(path)
}

func supportedHeadingChildren(count: Int, role: String?, text: String?) -> Bool {
    count == 0 || (count == 1 && role == "AXStaticText" && text != nil)
}

func consumeWidget(_ frame: CGRect, _ background: inout [CGRect], _ screen: CGRect) -> Bool {
    guard frame.origin.x.isFinite, frame.origin.y.isFinite,
          frame.size.width.isFinite, frame.size.height.isFinite,
          !frame.isNull, !frame.isInfinite, frame.size.width > 0, frame.size.height > 0,
          screen.contains(frame), frame != screen,
          let index = background.firstIndex(of: frame), background.lastIndex(of: frame) == index
    else { return false }
    background.remove(at: index)
    return true
}
