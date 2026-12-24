import Foundation

// The only protocol methods the session route can name.
enum Method: String, CaseIterable {
    case targets = "Target.getTargets"
    case attach = "Target.attachToTarget"
    case detach = "Target.detachFromTarget"
    case create = "Target.createTarget"
    case shut = "Target.closeTarget"
    case tree = "Accessibility.getFullAXTree"
    case branch = "Accessibility.getPartialAXTree"
    case describe = "DOM.describeNode"
    case scroll = "DOM.scrollIntoViewIfNeeded"
    case quads = "DOM.getContentQuads"
    case hit = "DOM.getNodeForLocation"
    case focus = "DOM.focus"
    case mouse = "Input.dispatchMouseEvent"
    case key = "Input.dispatchKeyEvent"
    case insert = "Input.insertText"
    case emulateFocus = "Emulation.setFocusEmulationEnabled"
    case pageEvents = "Page.enable"
    case interceptFiles = "Page.setInterceptFileChooserDialog"
    case dialog = "Page.handleJavaScriptDialog"
    case layout = "Page.getLayoutMetrics"
    case capture = "Page.captureScreenshot"
    case owner = "DOM.getFrameOwner"
    case box = "DOM.getBoxModel"
    case evaluate = "Runtime.evaluate"
    case resolve = "DOM.resolveNode"
    case callOn = "Runtime.callFunctionOn"
    case files = "DOM.setFileInputFiles"
    case interceptDrags = "Input.setInterceptDrags"
    case drag = "Input.dispatchDragEvent"

    // What changes nothing in Chrome or a page. Only these are sent while the identity check of a command still runs.
    var reads: Bool { [.targets, .tree, .branch, .describe, .quads, .hit, .layout, .owner, .box].contains(self) }
}

typealias Fields = [String: Any]

struct Origin: Equatable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ raw: String) {
        guard let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        self.scheme = scheme
        self.host = host
        port = parts.port ?? (scheme == "https" ? 443 : 80)
    }

    // The address that names this site.
    var address: String {
        "\(scheme)://\(host)" + (port == (scheme == "https" ? 443 : 80) ? "/" : ":\(port)/")
    }
}

// A session address is a public HTTPS page, or the one loopback form used for offline fixtures.
func sessionAddress(_ raw: String, debugPort: Int) throws -> Origin {
    if raw.range(of: #"\Ahttp://127\.0\.0\.1:[1-9][0-9]{3,4}/(?:[a-zA-Z0-9_-]+/)*[a-zA-Z0-9_-]*\z"#,
                 options: .regularExpression) != nil, raw.utf8.count <= 1024,
       let origin = Origin(raw), (1024...65535).contains(origin.port), origin.port != debugPort {
        return origin
    }
    guard let origin = Origin(try publicAddress(raw).absoluteString) else { throw Outcome.arguments }
    return origin
}

// Chrome's own record of its debugging endpoint: a port line and a browser path line.
// How long the session loop may sleep: not at all once the idle limit has passed, and only briefly while a window
// check is still owed.
func nextWait(now: TimeInterval, watchEnd: TimeInterval?, idleDeadline: TimeInterval) -> TimeInterval? {
    guard now < idleDeadline else { return nil }
    // Without a watch the loop still wakes every four minutes, to see whether Chrome is there (a kept session).
    guard let watchEnd else { return min(240, idleDeadline - now) }
    return min(max(0.01, min(0.05, watchEnd - now)), idleDeadline - now)
}

// macOS can answer that an application is not running for a moment after another program starts (measured: back
// within 8 ms). Only that answer is tried again, for a short time, and every try is the whole check.
func retrying<T>(until limit: TimeInterval, now: () -> TimeInterval, turn: () -> Void, _ check: () throws -> T) throws -> T {
    var attempt = 0
    while true {
        attempt += 1
        do { return try check() } catch Outcome.identity where attempt < 200 && now() < limit { turn() }
    }
}

// The re-check of a running session looks for the instance it validated at the start. Other processes that carry
// Chrome's bundle id are not that instance and are ignored: the connection goes to a port that instance owns.
final class Asked<T>: @unchecked Sendable {
    let lock = NSLock()
    var value: T?
    var withdrawn = false
}

// Puts a question on a run loop and waits for the answer. One that does not come in time is nil, and the question
// is withdrawn: it is never asked later, when nobody is waiting for it any more.
func asked<T>(on loop: CFRunLoop, within limit: TimeInterval, _ ask: @escaping () -> T) -> T? {
    let answer = Asked<T>(), done = DispatchSemaphore(value: 0)
    CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
        answer.lock.lock()
        defer { answer.lock.unlock() }
        guard !answer.withdrawn else { return }
        answer.value = ask()
        done.signal()
    }
    CFRunLoopWakeUp(loop)
    _ = done.wait(timeout: .now() + limit)
    // Taking the lock waits for a question that is being answered right now, so its answer is not lost.
    answer.lock.lock()
    defer { answer.lock.unlock() }
    answer.withdrawn = true
    return answer.value
}

// How a send ended. An error means the connection is gone, whether or not the reading side has heard of it yet,
// and also when it arrives just after the wait for it ended. No completion in time is the step's time running out.
func sendOutcome(completed: Bool, failed: Bool) -> Outcome? {
    failed ? .identity : !completed ? .incomplete : nil
}

func validatedInstance<T>(among candidates: [T], _ isValidated: (T) -> Bool) throws -> T {
    let same = candidates.filter(isValidated)
    guard same.count == 1 else { throw Outcome.identity }
    return same[0]
}

func debugEndpoint(_ text: String) throws -> (port: Int, path: String) {
    let body = text.hasSuffix("\n") ? String(text.dropLast()) : text
    let lines = body.components(separatedBy: "\n")
    guard lines.count == 2, lines[0].range(of: #"\A[1-9][0-9]{3,4}\z"#, options: .regularExpression) != nil,
          let port = Int(lines[0]), (1024...65535).contains(port),
          lines[1].range(of: #"\A/devtools/browser/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z"#,
                         options: .regularExpression) != nil else { throw Outcome.debugging }
    return (port, lines[1])
}

// Reads through one descriptor that is checked after opening, so a link or pipe cannot be swapped in.
func ownedSmallFile(_ path: String) throws -> String {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Outcome.debugging }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
          info.st_mode & 0o022 == 0, (1...256).contains(info.st_size) else { throw Outcome.debugging }
    var bytes = [UInt8](repeating: 0, count: 257)
    let count = read(fd, &bytes, bytes.count)
    guard count == Int(info.st_size), let text = String(bytes: bytes.prefix(count), encoding: .utf8)
    else { throw Outcome.debugging }
    return text
}

// The file `upload` may hand to a page, by its true path: an ordinary file of this user, not below a hidden folder, not
// hidden itself and not in the user's Library, where keys, browser profiles and the data of apps are.
func uploadable(_ raw: String, home: String = NSHomeDirectory(), owner: uid_t = getuid()) throws -> String {
    guard raw.hasPrefix("/") else { throw Outcome.arguments }
    let fd = open(raw, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw Outcome.notFound }
    defer { close(fd) }
    var info = stat(), library = stat(), room = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == owner, fcntl(fd, F_GETPATH, &room) == 0,
          let path = String(bytes: room.prefix { $0 != 0 }, encoding: .utf8), path.hasPrefix("/") else { throw Outcome.notFound }
    guard stat(home + "/Library", &library) == 0, !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
    else { throw Outcome.protectedFile }
    // (By the folder itself, not by its name: a path can be spelled in more than one way.)
    var folder = path as NSString
    while folder.length > 1 {
        folder = folder.deletingLastPathComponent as NSString
        guard stat(folder as String, &info) == 0, info.st_dev != library.st_dev || info.st_ino != library.st_ino
        else { throw Outcome.protectedFile }
    }
    return path
}

// True when the given process itself listens for TCP connections on 127.0.0.1 at the port.
func listens(_ pid: pid_t, on port: Int) -> Bool {
    let stride = MemoryLayout<proc_fdinfo>.stride
    let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard size > 0 else { return false }
    var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 64)
    let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))
    for file in files.prefix(max(0, Int(used)) / stride) where file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
        var info = socket_fdinfo()
        let length = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDSOCKETINFO, &info, length) == length,
              info.psi.soi_kind == SOCKINFO_TCP else { continue }
        let tcp = info.psi.soi_proto.pri_tcp
        if tcp.tcpsi_state == TSI_S_LISTEN, Int32(tcp.tcpsi_ini.insi_vflag) & INI_IPV4 != 0,
           tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr == INADDR_LOOPBACK.bigEndian,
           Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))) == port { return true }
    }
    return false
}

protocol Wire: AnyObject {
    func send(_ text: String, until deadline: TimeInterval) throws
    func receive(until deadline: TimeInterval) throws -> String
}

// One request at a time over the wire; events that arrive meanwhile are handled here and nowhere else.
final class Link {
    private let wire: Wire
    private var last = 0
    var managed = Set<String>()
    var notes = [String]()
    var leaving: String?
    // The channels on which a running `upload` expects a file chooser and a running `drag` a drag, and the first that
    // Chrome reported there since. Nothing of it outlives the command.
    var expectingChooser: String? { didSet { chooser = nil } }
    var expectingDrag: String? { didSet { dragged = nil } }
    private(set) var chooser: Fields?
    private(set) var dragged: Fields?
    // Set when the wire says the connection is closed. From then on nothing is sent, and every call fails the same
    // way, also where the caller ignores the failure of a single call.
    private(set) var closed = false
    private let now: () -> TimeInterval

    init(_ wire: Wire, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.wire = wire
        self.now = now
    }

    // The identity check of the running command. It is waited for before anything is sent that is no read, the answer to
    // a dialog included, and it throws `identity` when it fails.
    var gate: (() throws -> Void)?
    // Counts what was sent and received: while it is the same, nothing has happened on the connection.
    private(set) var traffic = 0

    private func allow(_ method: Method, _ deadline: TimeInterval) throws {
        if !method.reads { try gate?() }
        // A step that ran out of time sends nothing more.
        guard now() < deadline else { throw Outcome.incomplete }
    }

    private func post(_ method: Method, _ params: Fields, _ session: String?, _ deadline: TimeInterval) throws -> Int {
        last += 1
        traffic += 1
        var frame: Fields = ["id": last, "method": method.rawValue, "params": params]
        if let session { frame["sessionId"] = session }
        guard let data = try? JSONSerialization.data(withJSONObject: frame),
              let text = String(data: data, encoding: .utf8) else { throw Outcome.incomplete }
        try wire.send(text, until: deadline)
        return last
    }

    func call(_ method: Method, _ params: Fields = [:], on session: String? = nil,
              until deadline: TimeInterval) throws -> Fields {
        try calls([(method, params)], on: session, until: deadline)[0].get()
    }

    // Several requests at once and an answer to each: Chrome handles those of one channel in their order, and the time
    // for the way there and back is spent only once. Only for requests of which none depends on another's answer.
    func calls(_ asked: [(Method, Fields)], on session: String? = nil, until deadline: TimeInterval) throws -> [Result<Fields, Error>] {
        guard !closed else { throw Outcome.identity }
        do { return try exchange(asked, session, deadline) } catch Outcome.identity {
            closed = true
            throw Outcome.identity
        }
    }

    private func exchange(_ asked: [(Method, Fields)], _ session: String?, _ deadline: TimeInterval) throws -> [Result<Fields, Error>] {
        var answers = [Result<Fields, Error>](repeating: .failure(Outcome.incomplete), count: asked.count), open = [Int: Int]()
        for (method, _) in asked { try allow(method, deadline) }
        do {
            for (index, (method, params)) in asked.enumerated() {
                // An input that follows another is sent even if the time runs out in between: a button that went down goes
                // up. Of questions the rest is left out then.
                if index > 0, method.reads, now() >= deadline { break }
                open[try post(method, params, session, index == 0 || method.reads ? deadline : max(deadline, now() + 1))] = index
            }
            while !open.isEmpty {
                let text = try wire.receive(until: deadline)
                traffic += 1
                guard let reply = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? Fields
                else { throw Outcome.incomplete }
                if let id = reply["id"] as? Int {
                    if let index = open.removeValue(forKey: id), reply["error"] == nil, let result = reply["result"] as? Fields {
                        answers[index] = .success(result)
                    }
                } else { try handle(reply, deadline) }
            }
        } catch Outcome.incomplete {}  // What has no answer by now is incomplete.
        return answers
    }

    private func handle(_ reply: Fields, _ deadline: TimeInterval) throws {
        guard let event = reply["method"] as? String, let from = reply["sessionId"] as? String, managed.contains(from) else { return }
        if event == "Page.javascriptDialogOpening" {
            let kind = (reply["params"] as? Fields)?["type"] as? String
            let accept = from == leaving && kind == "beforeunload"
            try allow(.dialog, deadline)
            _ = try post(.dialog, ["accept": accept], from, deadline)
            if !accept { notes.append("DIALOG_DISMISSED") }
        } else if event == "Page.fileChooserOpened" {
            if from == expectingChooser, chooser == nil { chooser = reply["params"] as? Fields ?? [:] } else { notes.append("FILE_PICKER_BLOCKED") }
        } else if event == "Input.dragIntercepted", from == expectingDrag, dragged == nil,
                  let data = (reply["params"] as? Fields)?["data"] as? Fields,
                  let items = data["items"] as? [Fields], let mask = data["dragOperationsMask"] as? Int {
            // Files the page may have put into it are left out.
            dragged = ["items": items, "dragOperationsMask": mask]
        }
    }
}

struct Desk {
    var identity: () throws -> ProcessIdentity
    // Begins the same check and answers how to wait for its result. Without it, the check runs when it is waited for.
    var start: (() -> () throws -> ProcessIdentity)?
    var front: () -> pid_t?
    var activate: (pid_t) -> Bool
    var now: () -> TimeInterval
    var pause: (TimeInterval) -> Void
    // Stores a picture and answers where it is; removes one it stored.
    var keep: (Data) throws -> String = { _ in throw Outcome.place }
    var drop: (String) -> Void = { _ in }
}

struct Element: Hashable {
    let backend: Int
    let role: String
    let name: String
}

private let interactive: Set<String> = ["button", "link", "textbox", "searchbox", "combobox", "checkbox", "radio",
                                        "switch", "tab", "menuitem", "option", "slider", "spinbutton"]
private let editable: Set<String> = ["textbox", "searchbox", "combobox", "spinbutton"]

// One line of a page's listing, without the number of its control.
struct Line: Hashable {
    let text: String
    var element: Element?
}

// What a page draws and no text tells.
func draws(_ node: Fields) -> Bool {
    node["ignored"] as? Bool != true && ["canvas", "video", "embeddedobject", "pluginobject"].contains(text(node, "role").lowercased())
}

private func text(_ node: Fields, _ key: String) -> String {
    guard let value = (node[key] as? Fields)?["value"] else { return "" }
    return value as? String ?? (value as? NSNumber)?.stringValue ?? ""
}

private func flag(_ node: Fields, _ name: String) -> Bool {
    (node["properties"] as? [Fields] ?? []).contains {
        $0["name"] as? String == name && (($0["value"] as? Fields)?["value"] as? Bool) == true
    }
}

// The states a person would see on a control. Chrome gives some as text and some as true or false.
private func states(_ node: Fields) -> String {
    let words = ["checked": ["true": "checked", "false": "unchecked", "mixed": "mixed"],
                 "pressed": ["true": "pressed", "false": "unpressed", "mixed": "mixed"],
                 "expanded": ["true": "expanded", "false": "collapsed"], "selected": ["true": "selected"],
                 "invalid": ["true": "invalid", "grammar": "invalid", "spelling": "invalid"]]
    var said = [String: String]()
    for property in node["properties"] as? [Fields] ?? [] {
        guard let name = property["name"] as? String, let value = (property["value"] as? Fields)?["value"] else { continue }
        said[name] = words[name]?[value as? String ?? ((value as? Bool).map { $0 ? "true" : "false" } ?? "")]
    }
    return ["checked", "pressed", "expanded", "selected", "invalid"].compactMap { said[$0].map { " " + $0 } }.joined()
}

private func attributes(_ node: Fields) -> [String: String] {
    let flat = node["attributes"] as? [String] ?? []
    var result = [String: String]()
    for index in stride(from: 0, to: flat.count - 1, by: 2) { result[flat[index].lowercased()] = flat[index + 1] }
    return result
}

// Elements that hold another document.
private let frameOwners: Set<String> = ["IFRAME", "FRAME", "OBJECT", "EMBED", "FENCEDFRAME", "PORTAL"]

// A closed drop-down: a click on it opens a menu of the system, on the screen.
private func dropDown(_ name: String, _ attributes: [String: String]) -> Bool {
    name == "SELECT" && attributes["multiple"] == nil && (Int(attributes["size"] ?? "") ?? 1) <= 1
}

// The one script Glide adds itself, called on an option of a drop-down. It holds no text of the page or the operator.
let chooseScript = """
    function() {
      const menu = this.closest("select");
      if (!this.isConnected || !menu) return "stale";
      if (this.matches(":disabled") || menu.matches(":disabled")) return "disabled";
      if (!this.selected) {
        this.selected = true;
        for (const kind of ["input", "change"]) menu.dispatchEvent(new Event(kind, {bubbles: true}));
      }
      return "chosen";
    }
    """

// Whether activating this node opens another tab or window. `control` is the node that takes the click itself.
private func opensTab(_ name: String, _ attributes: [String: String], control: Bool) -> Bool {
    func elsewhere(_ target: String?) -> Bool { !["", "_self", "_parent", "_top"].contains((target ?? "").lowercased()) }
    if ["A", "AREA", "FORM"].contains(name), elsewhere(attributes["target"]) { return true }
    guard control else { return false }
    if let own = attributes["formtarget"] { return elsewhere(own) }
    // A submit control tied to a form elsewhere in the page takes that form's target, which is not looked up.
    let kind = (attributes["type"] ?? "").lowercased()
    let submits = name == "BUTTON" ? !["button", "reset"].contains(kind) : name == "INPUT" && ["submit", "image"].contains(kind)
    return submits && attributes["form"] != nil
}

// Page-supplied text is data: one line, bounded, with nothing that could break the reply framing.
func quoted(_ raw: String, limit: Int = 120) -> String {
    let clean = String(String.UnicodeScalarView(raw.unicodeScalars.prefix(limit).map {
        [.format, .control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) ? " " : $0
    }))
    return "\"" + clean.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

func protected(_ attributes: [String: String]) -> Bool {
    let kind = attributes["type"]?.lowercased() ?? ""
    let hints = (attributes["autocomplete"]?.lowercased() ?? "").split(whereSeparator: \.isWhitespace)
    return kind == "password" || hints.contains { $0.contains("password") || $0 == "one-time-code" || $0.hasPrefix("cc-") }
}

private func topmost(_ node: Fields) -> Bool { node["parentId"] == nil || node["parentId"] is NSNull }

// The page's document: the one node at the top of the tree. None or several name no document, and none is ever the
// same as another.
func root(_ nodes: [Fields]) -> Int? {
    let tops = nodes.filter { topmost($0) && text($0, "role") == "RootWebArea" }
    return tops.count == 1 ? tops[0]["backendDOMNodeId"] as? Int : nil
}

// Everything the page names, in its order: controls, headings, texts, named images, and that something is drawn.
func outline(_ nodes: [Fields], secret: (Int) throws -> Bool) throws -> [Line] {
    var byID = [String: Fields]()
    for node in nodes { if let id = node["nodeId"] as? String, byID[id] == nil { byID[id] = node } }
    guard let root = nodes.first(where: topmost)?["nodeId"] as? String else { return [] }
    var lines = [Line](), seen = Set<String>(), asked = 0
    var stack = [(root, false)]
    while let (id, inside) = stack.popLast() {
        guard seen.insert(id).inserted, seen.count <= 20_000, let node = byID[id] else { continue }
        var within = inside
        if node["ignored"] as? Bool != true {
            let role = text(node, "role"), raw = text(node, "name"), name = quoted(raw, limit: 500)
            let blank = raw.allSatisfy(\.isWhitespace)
            if interactive.contains(role), let backend = node["backendDOMNodeId"] as? Int {
                var entry = "\(role) \(name)"
                let value = text(node, "value")
                if editable.contains(role) || role == "slider", !value.isEmpty {
                    asked += 1
                    entry += asked > 40 ? " value not shown" : try secret(backend) ? " protected" : " value=\(quoted(value, limit: 500))"
                }
                entry += states(node)
                if flag(node, "disabled") { entry += " disabled" }
                if flag(node, "focused") { entry += " focused" }  // The last word: `changes` looks for it there.
                lines.append(Line(text: entry, element: Element(backend: backend, role: role, name: raw)))
                within = true
            } else if role == "heading" {
                lines.append(Line(text: "heading \(name)"))
                within = true
            } else if draws(node) {
                lines.append(Line(text: "drawn \(role.lowercased()) \(name)"))
            } else if ["image", "img"].contains(role), !inside, !blank {
                lines.append(Line(text: "image \(name)"))
            } else if role == "StaticText", !inside, !blank {
                lines.append(Line(text: "text \(name)"))
            }
        }
        for child in (node["childIds"] as? [String] ?? []).reversed() { stack.append((child, within)) }
    }
    return lines
}

// What fits into one reply. `next` tells the operator where the rest begins, for a listing that can be continued.
func bounded(_ lines: [String], from start: Int = 1, next: Bool = false) -> [String] {
    var reply = [String](), left = 20_000
    for index in lines.indices.dropFirst(start - 1) {
        left -= lines[index].unicodeScalars.count
        guard reply.count < 400, left >= 0 || reply.isEmpty else {
            return reply + ["TRUNCATED" + (next ? " \(index + 1) \(lines.count)" : "")]
        }
        reply.append(lines[index])
    }
    return reply
}

// The lines of `lines` that `others` does not have, or has fewer of, in their order.
func missing(_ lines: [Line], in others: [Line]) -> [Line] {
    var left = Dictionary(others.map { ($0, 1) }, uniquingKeysWith: +)
    return lines.filter {
        guard let count = left[$0], count > 0 else { return true }
        left[$0] = count - 1
        return false
    }
}

// Whether a picture of this page could show what `observe` never prints: a password, one-time-code or card field
// that holds a value. Every node of the tree that holds a value counts, whatever its role and listed by `observe`
// or not, and what cannot be looked up counts as protected: a value without a node to ask about, more values than
// are asked about, a tree too large.
func guarded(_ nodes: [Fields], secret: (Int) throws -> Bool) throws -> Bool {
    // A node holds no value only when it has none at all, or one in the single shape that says "empty": a type
    // and, at most, a value that is null or an empty text, with nothing else beside them. Every other shape counts.
    func valued(_ node: Fields) -> Bool {
        guard let raw = node["value"], !(raw is NSNull) else { return false }
        guard let fields = raw as? Fields, fields["type"] is String,
              fields.keys.allSatisfy({ $0 == "type" || $0 == "value" }) else { return true }
        guard let inner = fields["value"], !(inner is NSNull) else { return false }
        return inner as? String != ""
    }
    guard nodes.count <= 20_000 else { return true }
    var asked = 0
    for node in nodes {
        guard valued(node) else { continue }
        asked += 1
        guard asked <= 40, let backend = node["backendDOMNodeId"] as? Int else { return true }
        if try secret(backend) { return true }
    }
    return false
}

// Whether an expression names a place where a site keeps sign-ins, or holds an escape that could spell such a name.
// It stops mistakes. It is no sandbox: whoever builds the name from pieces gets past it.
func namesStore(_ expression: String) -> Bool {
    let text = expression.lowercased()
    return ["cookie", "localstorage", "sessionstorage", "indexeddb", "caches", "credentials", "\\u", "\\x"].contains(where: text.contains)
}

// Goes once through the runs of token characters in a text. `swap` gets a run, the run before it and what stands
// between the two, and answers what is printed instead of the run, or nil. (Not a regular expression: on a very long
// run the system's gives up without a word, and nothing would be replaced.)
private func runs(_ text: String, with marks: String,
                  _ swap: (ArraySlice<UInt8>, ArraySlice<UInt8>, ArraySlice<UInt8>) -> [UInt8]?) -> String {
    let bytes = Array(text.utf8)
    var part = [Bool](repeating: false, count: 256), clean = [UInt8](), at = 0, last = bytes[0..<0]
    for byte in Array(48...57) + Array(65...90) + Array(97...122) + Array(marks.utf8) as [UInt8] { part[Int(byte)] = true }
    while at < bytes.count {
        let start = bytes[at...].firstIndex { part[Int($0)] } ?? bytes.count
        let end = bytes[start...].firstIndex { !part[Int($0)] } ?? bytes.count
        clean += bytes[at..<start]
        if let other = swap(bytes[start..<end], last, bytes[at..<start]) { clean += other } else { clean += bytes[start..<end] }
        last = bytes[start..<end]
        at = end
    }
    return String(decoding: clean, as: UTF8.self)
}

// Text without what is shaped like a JSON Web Token or follows the word Bearer.
func withoutTokens(_ text: String) -> String {
    let word = Array("protected".utf8)
    let rest = runs(text, with: "-_.") { run, _, _ in
        let parts = run.split(separator: 46, omittingEmptySubsequences: false)
        let first = parts.indices.dropLast(2).first {
            parts[$0].count >= 10 && parts[$0 + 1].count >= 10 && String(decoding: parts[$0], as: UTF8.self).contains("eyJ")
        }
        return first.map { Array(run[..<parts[$0].startIndex]) + word }
    }
    return runs(rest, with: "-_.~+/=") { run, last, gap in
        run.count >= 16 && String(decoding: last.suffix(6), as: UTF8.self).lowercased() == "bearer"
            && gap.allSatisfy { [9, 10, 13, 32, 58].contains($0) } ? word : nil
    }
}

// How many lists and objects a JSON text opens in each other. Asked before the text is parsed: the system's parser either
// gives up on very deep text, and nothing in it would be looked at, or calls itself as deep as the page likes.
private func levels(_ text: String) -> Int {
    var open = 0, most = 0, quoted = false, escaped = false
    for byte in text.utf8 {
        if escaped { escaped = false } else if quoted, byte == 92 { escaped = true } else if byte == 34 { quoted.toggle() }
        else if !quoted, byte == 91 || byte == 123 { open += 1; most = max(most, open) }
        else if !quoted, byte == 93 || byte == 125 { open -= 1 }
    }
    return most
}

// A value from a page without what its own names say is a secret, also inside text that is itself JSON. `nesting` counts
// lists and objects in each other, through such text too: a page must not decide how deep this calls itself.
func withoutSecrets(_ value: Any, named name: String = "", secret: Bool = false, depth: Int = 0, nesting: Int = 0) -> Any {
    if nesting >= 100, value is Fields || value is [Any] { return "protected" }
    let key = name.lowercased().filter { !"_-. ".contains($0) }
    let secret = secret || ["password", "passwd", "passphrase", "secret", "mnemonic", "seedphrase"].contains(where: key.contains)
    if let fields = value as? Fields {
        return fields.reduce(into: Fields()) {
            $0[withoutTokens($1.key)] = withoutSecrets($1.value, named: $1.key, secret: secret, depth: depth, nesting: nesting + 1)
        }
    }
    if let list = value as? [Any] { return list.map { withoutSecrets($0, secret: secret, depth: depth, nesting: nesting + 1) } }
    guard let text = value as? String else {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return value }
        return secret ? "protected" : depth == 0 ? short(number) : number
    }
    let token = ["token", "cookie", "sessionid", "sessionkey", "authorization", "apikey", "privatekey", "csrf", "xsrf", "jwt", "bearer"]
        .contains(where: key.contains)
    if !text.isEmpty, secret || token && text.count >= 16 { return "protected" }
    if let first = text.first(where: { !$0.isWhitespace }), "{[".contains(first) {
        guard nesting + levels(text) <= 100 else { return "protected" }
        if let inner = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
            guard depth < 4 else { return "protected" }
            let clean = withoutSecrets(inner, depth: depth + 1, nesting: nesting)
            if !(clean as AnyObject).isEqual(inner) { return json(clean).map { String(decoding: $0, as: UTF8.self) } ?? "protected" }
        }
    }
    return withoutTokens(text)
}

// The same number, written as short as it can be: 0.1, where the system's JSON has 0.10000000000000001.
private func short(_ number: NSNumber) -> NSNumber {
    guard CFNumberIsFloatType(number), !(number is NSDecimalNumber), let decimal = Decimal(string: "\(number.doubleValue)"),
          !decimal.isNaN else { return number }
    let exact = NSDecimalNumber(decimal: decimal)
    return Double(exact.stringValue) == number.doubleValue ? exact : number
}

private func json(_ value: Any) -> Data? {
    try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
}

// What `read` and `script` print of the object Chrome answers with: one line of JSON, or one of the few values JSON
// does not have. Nil for anything else and for more than 4 MiB.
func shown(_ object: Fields) -> [String]? {
    let line: String
    if let odd = object["unserializableValue"] as? String {
        guard odd.range(of: #"\A(NaN|-0|-?Infinity|-?[0-9]+n)\z"#, options: .regularExpression) != nil else { return nil }
        line = odd
    } else if let value = object["value"] {
        guard let whole = json(value), whole.count <= 4 << 20, let clean = json(withoutSecrets(value)) else { return nil }
        line = String(decoding: clean, as: UTF8.self)
    } else {
        guard object["type"] as? String == "undefined" else { return nil }
        line = "undefined"
    }
    // Nothing a page says can break the line or hide in it. (Counted in scalars: one Character can hold any number.)
    let scalars = line.unicodeScalars, start = scalars.prefix(20_000), plain = start.map {
        [.format, .control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
            ? String($0).utf16.map { String(format: "\\u%04x", $0) }.joined() : String($0)
    }.joined().unicodeScalars
    return ["VALUE \(String(plain.prefix(20_000)))"] + (start.endIndex < scalars.endIndex || plain.count > 20_000 ? ["TRUNCATED"] : [])
}

// The pixel size of a PNG, read from its first chunk. Nil for anything that does not begin as a PNG must.
func pngSize(_ data: Data) -> (width: Int, height: Int)? {
    let bytes = [UInt8](data.prefix(33))
    // The signature, then a 13-byte chunk named IHDR (with its checksum that makes 33 bytes).
    guard bytes.count == 33, bytes[..<16].elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
                                                         0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]) else { return nil }
    func number(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
    let width = number(16), height = number(20)
    guard (1...20_000).contains(width), (1...20_000).contains(height) else { return nil }
    return (width, height)
}

private let keys: [String: Fields] = {
    func plain(_ key: String, _ code: Int) -> Fields { ["key": key, "code": key, "windowsVirtualKeyCode": code] }
    var table = ["Tab": plain("Tab", 9), "Escape": plain("Escape", 27), "Backspace": plain("Backspace", 8),
                 "ArrowLeft": plain("ArrowLeft", 37), "ArrowUp": plain("ArrowUp", 38),
                 "ArrowRight": plain("ArrowRight", 39), "ArrowDown": plain("ArrowDown", 40),
                 "PageUp": plain("PageUp", 33), "PageDown": plain("PageDown", 34),
                 "End": plain("End", 35), "Home": plain("Home", 36)]
    table["Enter"] = ["key": "Enter", "code": "Enter", "windowsVirtualKeyCode": 13, "text": "\r"]
    table["Space"] = ["key": " ", "code": "Space", "windowsVirtualKeyCode": 32, "text": " "]
    return table
}()

final class Session {
    private struct Handle {
        let target: String
        let channel: String
        let origin: Origin
        let owned: Bool
        // For a frame taken with `frame`: the handle of the tab it sits in.
        var tab: Int?
        // Every control listed so far in this document, by its number. A number is never given twice.
        var elements = [Int: Element]()
        var numbers = [Element: Int]()
        var issued = 0
        var reading: Reading?
        var view: View?
    }

    // What the page said when it was last looked at: its document, and all its lines.
    private struct Reading: Equatable {
        let root: Int?
        let lines: [Line]
    }

    // Which part of the page the window shows, in the page's own pixels.
    private struct Sight: Equatable {
        let width, height, left, down: Double
        let zoom: Double?
    }

    // What the latest stored picture shows: its size, the part of the page, and the document (its root node). A
    // frame's is about the latest picture of its tab, and has the frame's place in the window as well.
    private struct View {
        let path: String
        let width, height: Int
        let sight: Sight
        let root: Int
        let corner: [Double]
    }

    // A tab, or a frame that Chrome runs apart from the page it is in (another site's, or a sandboxed one).
    private struct Tab {
        let id: String
        let url: String
        let page: Bool
        let parent: String?
        let openers: [String]
    }

    private let link: Link
    private let desk: Desk
    private let chrome: ProcessIdentity
    private let debugPort: Int
    private var handles = [Int: Handle]()
    private var issued = 0
    private var commands = 0
    private var deadline: TimeInterval = 0
    // What the window check compares against: the app in front when the last input command began, every tab seen
    // so far (nothing until the first tab list), and for each held tab that got a step that ran page script, the
    // time the 0.4 s after that step end.
    private var before: pid_t?
    private var known = Set<String>()
    private var watched = [String: TimeInterval]()
    // The tab list that `sweep` read, when it was asked for, and the traffic up to it. Never kept for the next command.
    private var seen: (tabs: [Tab], traffic: Int, at: TimeInterval)?
    // The control the latest input of this session clicked, and where: the pointer still rests there.
    private var rests: Rest?
    // The pictures this session stored and has not removed yet, oldest first.
    private var pictures = [String]()
    // The loop found a window while no command was running and ended the session; the next command carries the news.
    private(set) var verdict = false
    private(set) var over = false
    var watchEnd: TimeInterval? { watched.values.max() }

    init(link: Link, desk: Desk, chrome: ProcessIdentity, debugPort: Int) {
        self.link = link
        self.desk = desk
        self.chrome = chrome
        self.debugPort = debugPort
    }

    // The first exchange is the one that waits for the owner's Allow.
    func ready(within seconds: TimeInterval) throws {
        do { _ = try link.call(.targets, until: desk.now() + seconds) } catch { throw Outcome.debugging }
        // The wait can be long: it must still be the same Chrome.
        guard (try? desk.identity()) == chrome else { over = true; throw Outcome.identity }
    }

    func run(_ line: String) -> [String] {
        commands += 1
        owed = false
        deadline = desk.now() + 15
        seen = nil
        let noted = link.notes
        var reply = [String]()
        var outcome = "OK"
        if verdict {
            verdict = false
            outcome = Outcome.focusTaken.rawValue
        } else if over {
            abandon()
            outcome = Outcome.identity.rawValue
        } else {
            // The check of Chrome runs beside the command's first reads. Nothing else is sent before it has passed, and
            // no reply is given.
            let wait = desk.start?() ?? desk.identity
            var checked: Bool?
            func genuine() -> Bool {
                let known = checked ?? ((try? wait()) == chrome)
                checked = known
                return known
            }
            link.gate = { guard genuine() else { throw Outcome.identity } }
            defer { link.gate = nil }
            do {
                // Whatever an earlier step caused is dealt with first. `quit` tries as well: its cleanup must not
                // depend on a tab list, but a Chrome that is gone is told nothing more.
                if line == "quit" {
                    do { try sweep() } catch Outcome.identity { throw Outcome.identity } catch {}
                } else {
                    try sweep()
                }
                reply = try step(line)
            } catch {
                reply = []
                let reason = (error as? Outcome) ?? .incomplete
                // A closed connection or another Chrome cannot be recovered from inside this session.
                if reason == .identity { abandon() }
                outcome = reason.rawValue
            }
            // A step may take a closed connection for something milder; the session is over all the same. And whatever
            // another Chrome answered is no answer.
            if link.closed || !genuine() {
                if !genuine() { link.notes = noted }
                abandon()
                reply = []
                outcome = Outcome.identity.rawValue
            }
        }
        // Notes are taken here and not emptied earlier, so one made between commands is not lost.
        let notes = link.notes
        link.notes = []
        return reply + notes + ["DONE \(commands) \(outcome)"]
    }

    // The loop's own check ended the session and no command has reported it yet: a window that was found, or a
    // Chrome or connection that is gone. The session loop goes on for the one command that reports it.
    private(set) var owed = false

    // The session ended because Chrome or the connection to it is gone.
    private(set) var lost = false

    // The session loop calls this when it wakes with nothing to read while a window check is still owed.
    func tick() {
        guard !over, !watched.isEmpty else { return }
        deadline = desk.now() + 2
        defer { owed = over }
        guard (try? desk.identity()) == chrome else { return abandon() }
        do { try sweep() } catch Outcome.focusTaken { verdict = true } catch Outcome.identity { abandon() } catch {}
    }

    // Chrome is no longer the validated one: nothing more is sent to it.
    func abandon() {
        finish()
        lost = true
    }

    // Every ending passes here, and none leaves a picture behind.
    private func finish() {
        handles = [:]
        watched = [:]
        over = true
        pictures.forEach(desk.drop)
        pictures = []
    }

    // Releases every tab, but nothing is sent into a Chrome that is no longer the validated one, and a closed
    // connection ends it at once: the caller hears of both.
    func shutdown() throws {
        deadline = desk.now() + 5
        defer {
            link.leaving = nil
            finish()
        }
        do {
            guard (try? desk.identity()) == chrome else { throw Outcome.identity }
            for id in handles.keys where handles[id]?.tab != nil { release(id) }
            for handle in handles.values {
                link.leaving = handle.owned ? handle.channel : nil
                do {
                    _ = handle.owned ? try link.call(.shut, ["targetId": handle.target], until: deadline)
                                     : try link.call(.detach, ["sessionId": handle.channel], until: deadline)
                } catch Outcome.identity { throw Outcome.identity } catch {}
            }
        } catch {
            lost = true
            throw error
        }
    }

    private func step(_ line: String) throws -> [String] {
        guard commandLine(line) else { throw Outcome.arguments }
        let fields = line.components(separatedBy: " ")
        switch (fields[0], fields.count) {
        case ("quit", 1):
            try shutdown()
            return []
        case ("hold", 2):
            let origin = try sessionAddress(fields[1], debugPort: debugPort)
            guard handles.count < 8 else { throw Outcome.arguments }
            let found = try tabs().filter { $0.page && $0.url.utf8.elementsEqual(fields[1].utf8) }
            guard let tab = found.first else { throw Outcome.notFound }
            guard found.count == 1 else { throw Outcome.ambiguous }
            guard !handles.values.contains(where: { $0.target == tab.id }) else { throw Outcome.arguments }
            return ["HELD h\(try adopt(tab.id, origin, owned: false))"]
        case ("open", 2):
            let origin = try sessionAddress(fields[1], debugPort: debugPort)
            guard handles.count < 8 else { throw Outcome.arguments }
            // The new tab must be told apart from the ones that exist, so those are read first.
            _ = try tabs()
            return ["OPENED h\(try create(fields[1], origin))"]
        case ("frame", 3):
            let (id, tab) = try held(fields[1])
            let origin = try sessionAddress(fields[2], debugPort: debugPort)
            guard URLComponents(string: fields[2])?.path == "/", tab.tab == nil, handles.count < 8 else { throw Outcome.arguments }
            let found = try prove(tab).filter { $0.parent == tab.target && Origin($0.url) == origin }
            guard let frame = found.first else { throw Outcome.notFound }
            guard found.count == 1 else { throw Outcome.ambiguous }
            guard !handles.values.contains(where: { $0.target == frame.id }) else { throw Outcome.arguments }
            return ["FRAMED h\(try adopt(frame.id, origin, owned: false, tab: id))"]
        case ("observe", 2), ("observe", 3):
            let (id, handle) = try held(fields[1])
            guard let start = fields.count == 2 ? 1 : canonicalID(fields[2]).map({ Int($0) }), start > 0 else { throw Outcome.arguments }
            return bounded(remember(try look(handle), of: id), from: start, next: true)
        case ("find", 3...):
            let found = try find(fields)
            guard !found.isEmpty else { throw Outcome.notFound }
            return bounded(found)
        case ("wait", 3...): return try wait(fields)
        case ("changes", 2): return try changes(fields[1])
        case ("picture", 3) where fields[2] == "anyway": return [try picture(fields[1], anyway: true)]
        case ("picture", 2): return [try picture(fields[1])]
        case ("point", 4): return try point(fields[1], fields[2], fields[3])
        case ("click", 3): return try click(fields[1], fields[2])
        case ("hover", 3): return try hover(fields[1], fields[2])
        case ("drag", 4): return try drag(fields[1], fields[2], fields[3])
        case ("upload", 4...): return try upload(fields[1], fields[2], fields.dropFirst(3).joined(separator: " "))
        case ("type", 4...): return try type(fields[1], fields[2], fields.dropFirst(3).joined(separator: " "))
        case ("read", 3...): return try evaluate(fields[1], fields.dropFirst(2).joined(separator: " "), acting: false)
        case ("script", 3...): return try evaluate(fields[1], fields.dropFirst(2).joined(separator: " "), acting: true)
        case ("key", 3):
            let (_, handle) = try held(fields[1])
            guard let key = keys[fields[2]] else { throw Outcome.arguments }
            begin()
            try send(handle, waiting: true) { try self.press(key, handle) }
            return ["PRESSED"]
        case ("close", 2):
            let (id, handle) = try held(fields[1])
            guard handle.tab == nil else {
                release(id)
                return ["RELEASED"]
            }
            for (frame, inner) in handles where inner.tab == id { release(frame) }
            link.leaving = handle.owned ? handle.channel : nil
            defer { link.leaving = nil }
            if handle.owned {
                guard try link.call(.shut, ["targetId": handle.target], until: deadline)["success"] as? Bool == true
                else { throw Outcome.incomplete }
            } else { _ = try link.call(.detach, ["sessionId": handle.channel], until: deadline) }
            link.managed.remove(handle.channel)
            handles[id] = nil
            return [handle.owned ? "CLOSED" : "RELEASED"]
        default: throw Outcome.arguments
        }
    }

    // One reading of a page or frame, with the proof right before it. Frames directly in a tab's page are told by
    // their site only: the operator decides which one to take.
    private func look(_ handle: Handle) throws -> Reading {
        let frames = try prove(handle).filter { handle.tab == nil && $0.parent == handle.target }
            .compactMap { Origin($0.url)?.address }.sorted().prefix(20).map { Line(text: "frame \(quoted($0))") }
        let nodes = try tree(handle)
        return Reading(root: root(nodes), lines: frames + (try outline(nodes, secret: secrets(nodes, handle))))
    }

    // Answers whether a field is a protected one. Those that hold a value are asked about together, ahead; one that has no
    // answer then is an error only when it is needed. `outline` and `guarded` decide which are, in their order.
    private func secrets(_ nodes: [Fields], _ part: Handle) throws -> (Int) throws -> Bool {
        let fields = Array(nodes.lazy.filter { !text($0, "value").isEmpty }.compactMap { $0["backendDOMNodeId"] as? Int }.prefix(40))
        let answers = try fields.isEmpty ? [] : link.calls(fields.map { about($0) }, on: part.channel, until: deadline)
        let told = Dictionary(zip(fields, answers), uniquingKeysWith: { first, _ in first })
        return { backend in
            let answer = try told[backend] ?? self.link.calls([self.about(backend)], on: part.channel, until: self.deadline)[0]
            guard let node = try answer.get()["node"] as? Fields else { throw Outcome.incomplete }
            return protected(attributes(node))
        }
    }

    // The lines of one reading that hold all the words of the command.
    private func find(_ fields: [String]) throws -> [String] {
        let (id, handle) = try held(fields[1]), words = fields.dropFirst(2).filter { !$0.isEmpty }
        guard !words.isEmpty else { throw Outcome.arguments }
        return remember(try look(handle), of: id).filter { line in
            words.allSatisfy { line.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    // The same, looked for every 0.5 s until something is found, for at most 25 s: `send` and `serve` wait longer. A page
    // that is just being loaded cannot be read for a moment.
    private func wait(_ fields: [String]) throws -> [String] {
        let end = desk.now() + 25
        deadline = end + 5
        while true {
            do {
                let found = try find(fields)
                if !found.isEmpty { return bounded(found) }
            } catch Outcome.incomplete where !link.closed && desk.now() + 0.5 <= end {}
            guard desk.now() + 0.5 <= end else { throw Outcome.notFound }
            try pause(0.5)
        }
    }

    // Between two looks at the page. A Chrome that is not the one of the start is not looked at for long.
    private func pause(_ time: TimeInterval) throws {
        try link.gate?()
        desk.pause(time)
    }

    // Keeps a reading as the latest one and answers its lines with their numbers. A control keeps its number while the
    // document, the node, its role and its name are the same; a number that is gone is not given to another control.
    private func remember(_ reading: Reading, of id: Int) -> [String] {
        guard var handle = handles[id] else { return [] }
        let same = reading.root != nil && reading.root == handle.reading?.root
        if !same || handle.elements.count > 100_000 {
            // What is still on the page keeps its number.
            let present = same ? Set(reading.lines.compactMap(\.element)) : []
            handle.elements = handle.elements.filter { present.contains($0.value) }
            handle.numbers = handle.numbers.filter { present.contains($0.key) }
        }
        for case let element? in reading.lines.map(\.element) where handle.numbers[element] == nil {
            handle.issued += 1
            handle.numbers[element] = handle.issued
            handle.elements[handle.issued] = element
        }
        handle.reading = reading
        handles[id] = handle
        return reading.lines.map { written($0, handle) }
    }

    private func written(_ line: Line, _ handle: Handle) -> String {
        line.element.map { "[\(handle.numbers[$0] ?? 0)] " + line.text } ?? line.text
    }

    // What went and what came since the latest reading, once the page has been the same for 0.25 s. An operator's next
    // look costs seconds, so something new is waited for (2 s), and so is a page that goes on changing (5 s). That the
    // focus moved is told but is nothing new: every click does that, long before the page answers it. The proof before
    // every reading is also the window check still owed for the step before.
    private func changes(_ token: String) throws -> [String] {
        let (id, handle) = try held(token), begun = desk.now()
        guard let old = handle.reading else { throw Outcome.stale }
        func words(_ reading: Reading) -> [Line] {
            reading.lines.map { $0.text.hasSuffix(" focused") ? Line(text: String($0.text.dropLast(8)), element: $0.element) : $0 }
        }
        var now: Reading?, since = begun, quiet = false
        while !quiet, now == nil || desk.now() - begun < 5 {
            if now != nil { try pause(0.1) }
            do {
                let next = try look(handle)
                if next != now { since = desk.now() }
                now = next
                let new = next.root != old.root || words(next) != words(old)
                quiet = desk.now() - since >= 0.25 && !next.lines.isEmpty && (new || desk.now() - begun >= 2)
            } catch Outcome.incomplete where !link.closed && (now != nil || desk.now() - begun < 5) {
                // A page that is just being loaded cannot be read for a moment. It is not quiet either.
                since = desk.now()
                if now == nil { try pause(0.1) }
            }
        }
        _ = try prove(handle)
        guard let now else { throw Outcome.incomplete }
        let end = quiet ? [] : ["STILL_CHANGING"]
        guard old.root != nil, old.root == now.root else { return ["NEW PAGE"] + bounded(remember(now, of: id), next: true) + end }
        let gone = missing(old.lines, in: now.lines).map { "- " + written($0, handle) }
        _ = remember(now, of: id)
        let came = missing(now.lines, in: old.lines).map { "+ " + written($0, handles[id] ?? handle) }
        return (gone.isEmpty && came.isEmpty ? ["NO_CHANGES"] : bounded(gone + came)) + end
    }

    // Lets go of a frame. It may be gone already, with its page, so a failure does not count; a lost connection is
    // noticed by the command itself.
    private func release(_ id: Int) {
        guard let handle = handles.removeValue(forKey: id) else { return }
        link.managed.remove(handle.channel)
        _ = try? link.call(.detach, ["sessionId": handle.channel], until: deadline)
    }

    // A picture of the tab's page area, stored by the desk. It is a read: nothing is sent to the page. Nothing is
    // stored unless the tab is on its origin and shows no protected value, both before and after the capture. The
    // same goes for the frames taken in it. And none is taken of a page that draws nothing: its text tells more, in
    // fewer steps, unless the operator says that only a picture will do.
    private func picture(_ token: String, anyway: Bool = false) throws -> String {
        let (id, handle) = try held(token)
        guard handle.tab == nil else { throw Outcome.arguments }
        let shown = [id] + handles.keys.filter { handles[$0]?.tab == id }.sorted()
        var drawn = anyway
        // Answers what the window shows of the page and of each frame, without those of which that cannot be told:
        // for them the picture is only to look at.
        func clear() throws -> [Int: (Sight, Int, [Double])] {
            let all = try prove(handle)
            var seen = [Int: (Sight, Int, [Double])]()
            for id in shown {
                guard let part = handles[id] else { continue }
                // A frame that is gone is not in the picture; one that now shows another site is not read.
                if id != shown[0] { do { try check(part, all) } catch Outcome.gone { continue } }
                seen[id] = try look(part)
            }
            return seen
        }
        func look(_ part: Handle) throws -> (Sight, Int, [Double])? {
            let nodes = try tree(part)
            try unprotected(nodes, part)
            if !drawn { drawn = try nodes.contains(where: draws) || drawsUnnamed(nodes, part) }
            do {
                let sight = try sight(part), corner = part.tab == nil ? nil : try place(part, sight, in: handle)
                return root(nodes).map { (sight, $0, corner.map { [$0.left, $0.top] } ?? []) }
            } catch {
                guard !link.closed else { throw Outcome.identity }  // Nothing is stored for a Chrome that is gone.
                return nil
            }
        }
        let first = try clear()
        guard drawn else { throw Outcome.readInstead }
        // The capture gets 5 s of the command's time, and the second look keeps the rest.
        let limit = deadline
        deadline = min(limit, desk.now() + 5)
        let answer = Result { try link.call(.capture, ["format": "png"], on: handle.channel, until: deadline) }
        deadline = limit
        // 16 MiB of picture is 22,369,624 characters of base64; a longer answer is not decoded at all.
        guard let coded = try answer.get()["data"] as? String, coded.utf8.count <= 22_369_624,
              let data = Data(base64Encoded: coded), data.count <= 16 << 20, let size = pngSize(data) else { throw Outcome.incomplete }
        let last = try clear()
        let path = try desk.keep(data)
        // A point can be clicked only on a picture during which the page neither scrolled, resized nor changed document.
        for id in shown {
            handles[id]?.view = nil
            guard let before = first[id], let after = last[id], before == after else { continue }
            handles[id]?.view = View(path: path, width: size.width, height: size.height, sight: after.0, root: after.1,
                                     corner: after.2)
        }
        // The oldest goes only once the new one is stored.
        pictures.append(path)
        if pictures.count > 8 {
            let oldest = pictures.removeFirst()
            desk.drop(oldest)
            for (id, handle) in handles where handle.view?.path == oldest { handles[id]?.view = nil }
        }
        return "PICTURE \(size.width) \(size.height) \(path)"
    }

    // A drawing without a name (most games) is in no tree at all. It is looked for in the document itself and counts
    // when it takes up room on the page, be it only 32 by 32 pixels.
    private func drawsUnnamed(_ nodes: [Fields], _ part: Handle) throws -> Bool {
        guard let top = root(nodes) else { return false }
        guard let page = try link.call(.describe, ["backendNodeId": top, "depth": -1, "pierce": true], on: part.channel,
                                       until: deadline)["node"] as? Fields else { throw Outcome.incomplete }
        var queue = [page], found = [Int]()
        while let node = queue.popLast() {
            if ["CANVAS", "VIDEO", "EMBED", "OBJECT"].contains((node["nodeName"] as? String ?? "").uppercased()),
               let backend = node["backendNodeId"] as? Int { found.append(backend) }
            queue += (node["children"] as? [Fields] ?? []) + (node["shadowRoots"] as? [Fields] ?? [])
            if let inner = node["contentDocument"] as? Fields { queue.append(inner) }
        }
        // So many are not asked about one by one: that page draws.
        if found.count > 50 { return true }
        return try found.contains { backend in
            let answer = try? link.call(.quads, ["backendNodeId": backend], on: part.channel, until: deadline)
            // Chrome refuses the question for a hidden one. Without the time to ask, nothing is known.
            guard answer != nil || desk.now() < deadline else { throw Outcome.incomplete }
            let quads = answer?["quads"] as? [[Double]] ?? []
            return quads.contains { quad in
                let across = stride(from: 0, to: quad.count, by: 2).map { quad[$0] }, down = stride(from: 1, to: quad.count, by: 2).map { quad[$0] }
                return (across.max() ?? 0) - (across.min() ?? 0) >= 32 && (down.max() ?? 0) - (down.min() ?? 0) >= 32
            }
        }
    }

    // Refuses a page or frame that holds a value in a password, one-time-code or card field.
    private func unprotected(_ nodes: [Fields], _ part: Handle) throws {
        guard try !guarded(nodes, secret: secrets(nodes, part)) else { throw Outcome.protectedField }
    }

    // One expression in the page or frame: `read` in the mode in which Chrome refuses whatever has an effect, `script`
    // (`acting`) with all the page itself may do, under the window check of an input. Nothing the page answers is
    // printed unless it is on its origin and shows no protected value, both before and after.
    private func evaluate(_ token: String, _ expression: String, acting: Bool) throws -> [String] {
        let (_, handle) = try held(token)
        guard expression.contains(where: { !$0.isWhitespace }) else { throw Outcome.arguments }
        guard !namesStore(expression) else { throw Outcome.protectedStore }
        if acting { begin() }
        func clear() throws {
            _ = try prove(handle)
            try unprotected(try tree(handle), handle)
        }
        try clear()
        // The page can go elsewhere after the proof: the expression itself starts with asking where it is.
        let elsewhere = "glide: another site", site = handle.origin.address.dropLast()
        let wrapped = "(() => { \"use strict\"; if (location.origin !== \"\(site)\") throw \"\(elsewhere)\"; return (\n\(expression)\n) })()"
        var answer = Fields()
        func ask() throws {
            let limit = deadline
            defer { deadline = limit }
            deadline = min(limit, desk.now() + 5)
            answer = try link.call(.evaluate, ["expression": wrapped, "returnByValue": true, "awaitPromise": acting,
                                               "throwOnSideEffect": !acting, "timeout": max(1, Int((deadline - desk.now()) * 1000))],
                                   on: handle.channel, until: deadline)
        }
        if acting { try send(handle, ask) } else { try ask() }
        let raised = answer["exceptionDetails"] as? Fields, thrown = raised?["exception"] as? Fields
        guard thrown?["value"] as? String != elsewhere else { throw Outcome.leftSite }
        var withheld = false
        do { try clear() } catch {
            // A script has run by now, and may have led elsewhere: that is no failure, but its answer stays unseen.
            guard acting, !link.closed, !over else { throw error }
            withheld = true
        }
        if raised != nil {
            let said = thrown?["description"] as? String ?? thrown?["value"] as? String ?? "exception"
            let first = said.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            link.notes.append("ERROR " + quoted(withheld ? "withheld" : withoutTokens(first)))
            throw Outcome.scriptFailed
        }
        guard !withheld else { return ["VALUE withheld"] }
        guard let object = answer["result"] as? Fields, let lines = shown(object) else { throw Outcome.incomplete }
        return lines
    }

    private func held(_ token: String) throws -> (Int, Handle) {
        guard token.range(of: #"\Ah[1-9][0-9]{0,8}\z"#, options: .regularExpression) != nil,
              let id = Int(token.dropFirst()), let handle = handles[id] else { throw Outcome.arguments }
        return (id, handle)
    }

    // The only reader of the tab list, and it always runs the window check on what it read.
    private func tabs(at start: TimeInterval? = nil) throws -> [Tab] {
        let start = start ?? desk.now()
        seen = nil
        guard let list = try link.call(.targets, until: deadline)["targetInfos"] as? [Fields] else { throw Outcome.incomplete }
        let all: [Tab] = list.compactMap {
            guard let type = $0["type"] as? String, type == "page" || type == "iframe",
                  let id = $0["targetId"] as? String, let url = $0["url"] as? String else { return nil }
            return Tab(id: id, url: url, page: type == "page", parent: type == "page" ? nil : $0["parentFrameId"] as? String,
                       openers: [$0["openerId"], $0["openerFrameId"]].compactMap { $0 as? String })
        }
        try settle(all.filter(\.page), at: start)
        return all
    }

    // A new tab that a held tab opened, seen by a check that started no later than 0.5 s after a step of ours in
    // that tab, is closed, focus is handed back and the session ends. Tabs seen later are only remembered: they
    // may be the owner's own.
    private func settle(_ all: [Tab], at start: TimeInterval) throws {
        // (The first read finds every tab new, and no step is watched yet.)
        let fresh = all.filter { !known.contains($0.id) }
        guard !fresh.isEmpty else { return }
        known.formUnion(fresh.map(\.id))
        let live = Set(watched.filter { start <= $0.value + 0.1 }.keys)
        guard !live.isEmpty else { return }
        let mine = fresh.filter { $0.openers.contains(where: live.contains) }
        let forward = desk.front() == chrome.pid && before != chrome.pid
        guard !mine.isEmpty || forward else { return }
        var note = "FOCUS NOT_ATTRIBUTED"
        if !mine.isEmpty {
            let limit = desk.now() + 2
            for tab in mine {
                do { _ = try link.call(.shut, ["targetId": tab.id], until: limit) } catch Outcome.identity {
                    abandon()
                    throw Outcome.identity
                } catch {}
            }
            // Chrome comes to the front a moment after the new tab exists, and closing the tab does not stop it.
            // Only this rare, session-ending path waits: for Chrome in front, at most 0.5 s.
            if let before, before != chrome.pid {
                let end = desk.now() + 0.5
                while desk.front() != chrome.pid, desk.now() < end { desk.pause(0.01) }
            }
            // Closing can take a while: nothing is activated unless it is still the same Chrome.
            guard (try? desk.identity()) == chrome else {
                abandon()
                throw Outcome.identity
            }
            note = "POPUP_CLOSED"
            if desk.front() == chrome.pid, let before, before != chrome.pid {
                note = desk.activate(before) ? "FOCUS RESTORED" : "FOCUS NOT_RESTORED"
            }
        }
        link.notes.append(note)
        try shutdown()
        throw Outcome.focusTaken
    }

    // The check still owed for earlier steps: at the start of every command and on every idle wake. One timestamp,
    // taken before the read, decides what is still watched.
    private func sweep() throws {
        let start = desk.now()
        watched = watched.filter { start <= $0.value + 0.1 }
        guard !watched.isEmpty else { return }
        let limit = deadline
        defer {
            deadline = limit
            // A check that started at or after the end of the 0.4 s was the last one for that tab.
            let now = desk.now()
            watched = watched.filter { start < $0.value && now <= $0.value + 0.1 }
        }
        deadline = start + 2
        seen = (try tabs(at: start), link.traffic, start)
    }

    // No step reaches a tab that is gone or that now shows another origin than the one the operator named.
    // While a page changes to the next, Chrome can tell an empty address for a moment (2 of 40 links on Chrome 159).
    // That is no other site yet and no proof either, so it is asked again, for at most a second. Not right before an
    // input: what was checked for it was checked on the page that is going away.
    private func prove(_ handle: Handle, waiting: Bool = true) throws -> [Tab] {
        // The list that the check at the start of this command has just read is as good as a new one, as long as nothing
        // was exchanged since. One in which the address is empty is not.
        if let seen, seen.traffic == link.traffic, desk.now() - seen.at < 0.05 {
            do {
                try check(handle, seen.tabs)
                return seen.tabs
            } catch Outcome.incomplete {}
        }
        let end = desk.now() + (waiting ? 1 : 0)
        while true {
            let all = try tabs()
            do {
                try check(handle, all)
                return all
            } catch Outcome.incomplete where desk.now() < end { desk.pause(0.02) }
        }
    }

    // The same for a frame, which must also still sit in its tab, itself on its own origin.
    private func check(_ handle: Handle, _ all: [Tab]) throws {
        var parent: String?
        if let id = handle.tab {
            guard let outer = handles[id] else { throw Outcome.gone }
            try check(outer, all)
            parent = outer.target
        }
        guard let tab = all.first(where: { $0.id == handle.target && $0.parent == parent }) else { throw Outcome.gone }
        guard !tab.url.isEmpty else { throw Outcome.incomplete }
        guard Origin(tab.url) == handle.origin else { throw Outcome.leftSite }
    }

    private func adopt(_ target: String, _ origin: Origin, owned: Bool, tab: Int? = nil) throws -> Int {
        var channel: String?
        do {
            channel = try link.call(.attach, ["targetId": target, "flatten": true], until: deadline)["sessionId"] as? String
            guard let channel else { throw Outcome.incomplete }
            link.managed.insert(channel)
            _ = try link.call(.emulateFocus, ["enabled": true], on: channel, until: deadline)
            _ = try link.call(.pageEvents, on: channel, until: deadline)
            _ = try link.call(.interceptFiles, ["enabled": true], on: channel, until: deadline)
            issued += 1
            handles[issued] = Handle(target: target, channel: channel, origin: origin, owned: owned, tab: tab)
            return issued
        } catch {
            // The command's time may be what ran out, and the tab must not be left behind.
            let cleanup = max(deadline, desk.now() + 2)
            if let channel {
                link.managed.remove(channel)
                _ = try? link.call(.detach, ["sessionId": channel], until: cleanup)
            }
            if owned { _ = try? link.call(.shut, ["targetId": target], until: cleanup) }
            throw error
        }
    }

    private func create(_ url: String, _ origin: Origin) throws -> Int {
        guard let target = try link.call(.create, ["url": url, "background": true], until: deadline)["targetId"] as? String
        else { throw Outcome.incomplete }
        // A tab this session opens is never a window to close.
        known.insert(target)
        return try adopt(target, origin, owned: true)
    }

    private func tree(_ handle: Handle) throws -> [Fields] {
        guard let nodes = try link.call(.tree, on: handle.channel, until: deadline)["nodes"] as? [Fields]
        else { throw Outcome.incomplete }
        return nodes
    }

    // One node and everything above it, as the whole tree tells them (compared on Chrome 159). On a long page this takes
    // 7 ms and the whole tree 100.
    private func branch(_ handle: Handle, _ backend: Int) throws -> [Fields] {
        try branch(of: link.calls([above(backend)], on: handle.channel, until: deadline)[0])
    }

    private func above(_ backend: Int) -> (Method, Fields) { (.branch, ["backendNodeId": backend, "fetchRelatives": true]) }

    private func branch(of answer: Result<Fields, Error>) throws -> [Fields] {
        let reply: Fields
        do { reply = try answer.get() }
        catch Outcome.incomplete where desk.now() < deadline { throw Outcome.stale }  // Chrome no longer knows the node.
        guard let nodes = reply["nodes"] as? [Fields] else { throw Outcome.incomplete }
        return nodes
    }

    private func sight(_ handle: Handle) throws -> Sight {
        try sight(of: link.call(.layout, on: handle.channel, until: deadline))
    }

    private func sight(of metrics: Fields) throws -> Sight {
        guard let page = metrics["cssLayoutViewport"] as? Fields, let seen = metrics["cssVisualViewport"] as? Fields,
              let width = page["clientWidth"] as? Double, let height = page["clientHeight"] as? Double,
              let left = page["pageX"] as? Double, let down = page["pageY"] as? Double,
              (0..<1e9).contains(left), (0..<1e9).contains(down),
              seen["scale"] as? Double == 1, seen["offsetX"] as? Double == 0, seen["offsetY"] as? Double == 0
        else { throw Outcome.obscured }
        return Sight(width: width, height: height, left: left, down: down, zoom: seen["zoom"] as? Double)
    }

    // One spot for the hit test and for the click. Chrome hit-tests at whole pixels of the page (measured on Chrome
    // 159: a window-relative point misses once the page is scrolled) and clicks at a place in the window. On a page
    // scrolled by a fraction of a pixel the click goes exactly where the hit test looked: less than one page pixel
    // right of and below the place asked for, and never outside the window's page area.
    private func spot(_ place: (Double, Double), _ sight: Sight) throws -> (Fields, Double, Double) {
        let (x, y) = place
        let across = (x + sight.left).rounded(.up), downward = (y + sight.down).rounded(.up)
        let place = (across - sight.left, downward - sight.down)
        guard place.0 < sight.width, place.1 < sight.height else { throw Outcome.obscured }
        return (["x": Int(across), "y": Int(downward)], place.0, place.1)
    }

    // Where the frame's own page area begins in its tab's window, and the element that holds it. Only for a frame
    // drawn upright and at its own size: a turned, mirrored or scaled one shows its content somewhere else.
    private func place(_ frame: Handle, _ inner: Sight, in tab: Handle) throws -> (left: Double, top: Double, owner: Int) {
        guard inner.zoom == 1,
              let owner = (try? link.call(.owner, ["frameId": frame.target], on: tab.channel, until: deadline))?["backendNodeId"] as? Int,
              let model = (try? link.call(.box, ["backendNodeId": owner], on: tab.channel, until: deadline))?["model"] as? Fields,
              let box = model["content"] as? [Double], box.count == 8,
              [(0, 6), (2, 4), (1, 3), (5, 7)].allSatisfy({ abs(box[$0.0] - box[$0.1]) < 0.01 }),
              abs(box[2] - box[0] - inner.width) < 1, abs(box[5] - box[1] - inner.height) < 1 else { throw Outcome.obscured }
        return (box[0], box[1], owner)
    }

    // The page must show the frame itself at that place of the frame, with nothing drawn over it. The page is
    // hit-tested at whole pixels only, so every whole pixel around the place counts.
    private func uncovered(_ frame: Handle, _ inner: Sight, _ x: Double, _ y: Double) throws {
        guard let tab = frame.tab.flatMap({ handles[$0] }) else { return }
        let (left, top, owner) = try place(frame, inner, in: tab), sight = try sight(tab)
        let across = left + x, downward = top + y
        guard sight.zoom == 1, across >= 0, downward >= 0, across < min(sight.width, 100_000),
              downward < min(sight.height, 100_000) else { throw Outcome.obscured }
        func whole(_ place: Double) -> Set<Int> { [Int(place.rounded(.down)), Int(place.rounded(.up))] }
        for column in whole(across + sight.left) {
            for row in whole(downward + sight.down) {
                let hit = try? link.call(.hit, ["x": column, "y": row], on: tab.channel, until: deadline)
                guard hit?["backendNodeId"] as? Int == owner, hit?["frameId"] as? String == tab.target else { throw Outcome.obscured }
            }
        }
    }

    // `inside` is the node and what it contains in its own document; `opens` is the part of it that sits in a new-tab link
    // or form, and `menus` the part that sits in a drop-down.
    private func describe(_ backend: Int, _ handle: Handle, deep: Bool = false) throws
        -> (name: String, attributes: [String: String], inside: Set<Int>, opens: Set<Int>, menus: Set<Int>) {
        try described(try link.calls([about(backend, deep: deep)], on: handle.channel, until: deadline)[0])
    }

    private func about(_ backend: Int, deep: Bool = false) -> (Method, Fields) {
        (.describe, deep ? ["backendNodeId": backend, "depth": -1, "pierce": true] : ["backendNodeId": backend])
    }

    private func described(_ answer: Result<Fields, Error>) throws
        -> (name: String, attributes: [String: String], inside: Set<Int>, opens: Set<Int>, menus: Set<Int>) {
        guard let node = (try? answer.get())?["node"] as? Fields else { throw Outcome.stale }
        func name(_ node: Fields) -> String { (node["nodeName"] as? String ?? "").uppercased() }
        var inside = Set<Int>(), opens = Set<Int>(), menus = Set<Int>(), queue = [(node, false, false)]
        while let (next, risky, menu) = queue.popLast() {
            // Another document is never part of the element: a click there is a click somewhere else.
            guard !frameOwners.contains(name(next)) else { continue }
            if let id = next["backendNodeId"] as? Int {
                inside.insert(id)
                if risky { opens.insert(id) }
                if menu { menus.insert(id) }
            }
            guard inside.count <= 5000 else { throw Outcome.incomplete }
            for key in ["children", "shadowRoots", "pseudoElements"] {
                for child in next[key] as? [Fields] ?? [] {
                    queue.append((child, risky || opensTab(name(child), attributes(child), control: true),
                                  menu || dropDown(name(child), attributes(child))))
                }
            }
        }
        return (name(node), attributes(node), inside, opens, menus)
    }

    // The numbered element must still be the same thing the operator saw.
    private func chosen(_ handle: Handle, _ index: String) throws -> Element {
        guard index.range(of: #"\A[1-9][0-9]{0,8}\z"#, options: .regularExpression) != nil, let number = Int(index)
        else { throw Outcome.arguments }
        guard let element = handle.elements[number] else { throw Outcome.stale }
        return element
    }

    // (`renamed` is for a control that the pointer has just come to: "Following" turns into "Unfollow" under it.)
    private func locate(_ handle: Handle, _ index: String, renamed: Bool = false) throws -> (Element, Fields, [Fields]) {
        let element = try chosen(handle, index)
        return try located(element, try branch(handle, element.backend), renamed: renamed)
    }

    private func located(_ element: Element, _ nodes: [Fields], renamed: Bool) throws -> (Element, Fields, [Fields]) {
        guard let node = nodes.first(where: { $0["backendDOMNodeId"] as? Int == element.backend && $0["ignored"] as? Bool != true }),
              text(node, "role") == element.role, renamed || text(node, "name") == element.name else { throw Outcome.stale }
        return (element, node, nodes)
    }

    private func click(_ token: String, _ index: String) throws -> [String] {
        let (_, handle) = try held(token), role = try chosen(handle, index).role
        begin()
        // An option of a drop-down has no place on the page: it is looked at before anything scrolls.
        if ["option", "combobox"].contains(role), try choose(handle, index) { return ["CHOSEN"] }
        let found = try reach(handle, index)
        if let address = try opening(found) {
            // (From a frame nothing is opened: the page may have forbidden the frame to open tabs.)
            guard handle.tab == nil, address.utf8.count <= 2048, Origin(address) == handle.origin,
                  address.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }),
                  handles.count < 8 else { throw Outcome.opensTab }
            return ["OPENED h\(try create(address, handle.origin))"]
        }
        try strike(handle, index, found)
        return ["CLICKED"]
    }

    // Chooses the option of a drop-down. False when the element is neither one nor a drop-down itself.
    private func choose(_ handle: Handle, _ index: String) throws -> Bool {
        _ = try prove(handle)
        let (element, node, nodes) = try locate(handle, index), own = try describe(element.backend, handle)
        guard !dropDown(own.name, own.attributes) else { throw Outcome.chooseOption }
        guard own.name == "OPTION" else { return false }
        var current = node, found = false
        for _ in 0..<8 where !found {
            guard let parent = current["parentId"] as? String, let next = nodes.first(where: { $0["nodeId"] as? String == parent }) else { break }
            current = next
            guard let backend = current["backendDOMNodeId"] as? Int else { continue }
            let above = try describe(backend, handle)
            guard above.name == "SELECT" else { continue }
            guard dropDown(above.name, above.attributes) else { return false }
            found = true
        }
        guard found else { return false }
        guard !flag(node, "disabled") else { throw Outcome.notEditable }
        guard let object = (try link.call(.resolve, ["backendNodeId": element.backend], on: handle.channel, until: deadline)["object"]
            as? Fields)?["objectId"] as? String else { throw Outcome.stale }
        var answer = Fields()
        try send(handle) {
            answer = try self.link.call(.callOn, ["objectId": object, "functionDeclaration": chooseScript, "returnByValue": true],
                                        on: handle.channel, until: self.deadline)
        }
        guard answer["exceptionDetails"] == nil else { throw Outcome.incomplete }
        switch (answer["result"] as? Fields)?["value"] as? String {
        case "chosen": return true
        case "disabled": throw Outcome.notEditable
        case "stale": throw Outcome.stale
        default: throw Outcome.incomplete
        }
    }

    private func scroll(_ handle: Handle, to backend: Int) throws -> Result<Fields, Error> {
        try scripted(handle) {
            try self.link.call(.scroll, ["backendNodeId": backend], on: handle.channel, until: self.deadline)
        }
    }

    // Brings an element into the window. Scrolling runs page script, so it comes first: nothing that is checked after it
    // can change before the input.
    private func reach(_ handle: Handle, _ index: String) throws -> Look {
        // One that is hit where it is needs no scrolling. (In a frame, the frame itself may be outside the window.)
        if handle.tab == nil {
            _ = try prove(handle)
            let found = try look(handle, at: index)
            if (try? aim(handle, found, pressing: false)) != nil { return found }
        }
        let scrolled = try scroll(handle, to: chosen(handle, index).backend), found = try look(handle, at: index)
        _ = try scrolled.get()
        return found
    }

    // Everything that decides whether and where a control can be pressed, asked in two rounds: the control, then what is
    // above it and what is hit at its middle. `opening` and `aim` judge it.
    private struct Look {
        let element: Element
        let page: Int
        let node: Fields
        // The control and everything above it, up to the page. Not `whole` when that walk does not reach the page.
        let way: [Fields]
        let whole: Bool
        let told: [Int: Result<Fields, Error>]
        let sight: Result<Sight, Error>
        let spot: Result<(Fields, Double, Double), Error>
        let deep, hit: Result<Fields, Error>
    }

    // The element as it is now, in the document it was listed in.
    private func look(_ handle: Handle, at index: String, renamed: Bool = false) throws -> Look {
        let element = try chosen(handle, index)
        let first = try link.calls([above(element.backend), (.quads, ["backendNodeId": element.backend]), (.layout, [:]),
                                    about(element.backend, deep: true)], on: handle.channel, until: deadline)
        let (_, node, nodes) = try located(element, try branch(of: first[0]), renamed: renamed)
        guard let page = root(nodes), page == handle.reading?.root else { throw Outcome.stale }
        var byID = [String: Fields]()
        for node in nodes { if let id = node["nodeId"] as? String, byID[id] == nil { byID[id] = node } }
        var way = [node]
        while way.count <= 256, let next = (way[way.count - 1]["parentId"] as? String).flatMap({ byID[$0] }) { way.append(next) }
        let top = way[way.count - 1], whole = top["parentId"] == nil && text(top, "role") == "RootWebArea"
        let sight = Result { try self.sight(of: first[2].get()) }
        let spot = Result { try self.spot(middle(of: first[1].get()["quads"]), sight.get()) }
        let named = way.compactMap { $0["backendDOMNodeId"] as? Int }
        var round = named.map { about($0) }
        if let place = try? spot.get() { round.append((.hit, place.0)) }
        let second = try link.calls(round, on: handle.channel, until: deadline)
        return Look(element: element, page: page, node: node, way: way, whole: whole,
                    told: Dictionary(zip(named, second), uniquingKeysWith: { first, _ in first }), sight: sight, spot: spot, deep: first[3],
                    hit: second.count > named.count ? second[named.count] : .failure(Outcome.obscured))
    }

    // A new tab or window always brings Chrome to the front, so a press that opens one is never sent. The answer is the
    // address of a link that opens a tab, and nil when nothing around the element does.
    private func opening(_ look: Look) throws -> String? {
        for (depth, current) in look.way.enumerated() {
            guard let backend = current["backendDOMNodeId"] as? Int else { continue }
            let (name, attributes, _, _, _) = try described(look.told[backend] ?? .failure(Outcome.stale))
            guard depth > 0 || !dropDown(name, attributes) else { throw Outcome.chooseOption }
            if opensTab(name, attributes, control: depth == 0) {
                let address = (current["properties"] as? [Fields] ?? []).first { $0["name"] as? String == "url" }
                    .flatMap { ($0["value"] as? Fields)?["value"] as? String }
                guard ["A", "AREA"].contains(name), let address else { throw Outcome.opensTab }
                return address
            }
        }
        // A walk that does not reach the top of the page proves nothing, so it refuses.
        guard look.whole else { throw Outcome.opensTab }
        return nil
    }

    // A place in the window for the pointer. `node` is what a picture's pixel was found to show.
    private struct Spot: Equatable {
        let x, y: Double
        var node: Int?
    }

    // Where the pointer rests: on this control of this document, at this place.
    private struct Rest: Equatable {
        let channel: String
        let page, backend: Int
        let spot: Spot
    }

    private func middle(of quads: Any?) throws -> (Double, Double) {
        guard let quad = (quads as? [[Double]])?.first, quad.count == 8, quad.allSatisfy(\.isFinite) else { throw Outcome.obscured }
        let xs = stride(from: 0, to: 8, by: 2).map { quad[$0] }, ys = stride(from: 1, to: 8, by: 2).map { quad[$0] }
        let centre = ((xs.reduce(0, +) / 4).rounded(), (ys.reduce(0, +) / 4).rounded())
        // The point must be a real spot inside the window's page area.
        guard xs.max()! - xs.min()! >= 1, ys.max()! - ys.min()! >= 1, centre.0 >= 0, centre.1 >= 0,
              centre.0 < 100_000, centre.1 < 100_000 else { throw Outcome.obscured }
        return centre
    }

    // The middle of an element, once it is certain that the pointer meets the element there. `pressing` is false when
    // the pointer only goes there.
    private func aim(_ handle: Handle, _ look: Look, pressing: Bool = true) throws -> Spot {
        let (_, x, y) = try look.spot.get()
        // It must also belong to the chosen element, not to something drawn over it.
        let within = try described(look.deep)
        // (The numbers of another document's nodes may be the same, so it must be this document that is hit.)
        guard let hit = try? look.hit.get(), hit["frameId"] as? String == handle.target,
              let top = hit["backendNodeId"] as? Int, within.inside.contains(top) else { throw Outcome.obscured }
        if pressing {
            guard !within.opens.contains(top) else { throw Outcome.opensTab }
            guard !within.menus.contains(top) else { throw Outcome.chooseOption }
        }
        try uncovered(handle, look.sight.get(), x, y)
        return Spot(x: x, y: y)
    }

    private func hover(_ token: String, _ index: String) throws -> [String] {
        let (_, handle) = try held(token)
        begin()
        let place = try aim(handle, try reach(handle, index), pressing: false)
        try send(handle) { try self.mouse(handle, "mouseMoved", place.x, place.y) }
        return ["HOVERED"]
    }

    // Presses on one element, moves in five steps to another and lets go there. What the page declares draggable is
    // dragged by Chrome itself: it is made to hand that drag over instead of starting one on the owner's screen.
    private func drag(_ token: String, _ from: String, _ to: String) throws -> [String] {
        let (_, handle) = try held(token)
        guard handle.tab == nil, from != to else { throw Outcome.arguments }
        let ends = [from, to], targets = try ends.map { try chosen(handle, $0).backend }
        begin()
        for target in targets { _ = try scroll(handle, to: target).get() }
        // Nothing scrolls from here on, and both must be in the window as it is.
        let sight = try sight(handle), places = try ends.map { try pressable(handle, $0) }
        guard try self.sight(handle) == sight else { throw Outcome.stale }
        let (start, end) = (places[0], places[1])
        defer {
            link.expectingDrag = nil
            if !over {
                _ = try? link.call(.interceptDrags, ["enabled": false], on: handle.channel, until: max(deadline, desk.now() + 2))
            }
        }
        _ = try link.call(.interceptDrags, ["enabled": true], on: handle.channel, until: deadline)
        try approach(handle, start)
        guard try ends.map({ try pressable(handle, $0, renamed: true) }) == places else { throw Outcome.obscured }
        try send(handle) {
            self.link.expectingDrag = handle.channel
            let moved = Result {
                try self.mouse(handle, "mousePressed", start.x, start.y, held: true)
                for step in 1...5 {
                    let part = Double(step) / 5
                    try self.mouse(handle, "mouseMoved", start.x + (end.x - start.x) * part, start.y + (end.y - start.y) * part, held: true)
                }
                guard let data = self.link.dragged else { return }
                for kind in ["dragEnter", "dragOver", "drop"] {
                    _ = try self.link.call(.drag, ["type": kind, "x": end.x, "y": end.y, "data": data], on: handle.channel, until: self.deadline)
                }
            }
            // The button must not stay down in the page, whatever went wrong and also when the time is up.
            self.deadline = max(self.deadline, self.desk.now() + 2)
            let released = Result { try self.mouse(handle, "mouseReleased", end.x, end.y) }
            try moved.get()
            try released.get()
        }
        return ["DRAGGED"]
    }

    // Hands one file to a file field, or to the field whose chooser the clicked control opens. The chooser itself never
    // opens: Chrome is made to report it instead (`adopt`).
    private func upload(_ token: String, _ index: String, _ raw: String) throws -> [String] {
        let (_, handle) = try held(token)
        _ = try chosen(handle, index)
        let file = try uploadable(raw)
        func fill(_ field: Int) throws -> [String] {
            try send(handle) {
                _ = try self.link.call(.files, ["backendNodeId": field, "files": [file]], on: handle.channel, until: self.deadline)
            }
            return ["UPLOADED"]
        }
        begin()
        _ = try prove(handle)
        let (field, node, _) = try locate(handle, index), own = try describe(field.backend, handle)
        if own.name == "INPUT", own.attributes["type"]?.lowercased() == "file" {
            guard !flag(node, "disabled"), own.attributes["disabled"] == nil else { throw Outcome.notEditable }
            return try fill(field.backend)
        }
        let found = try reach(handle, index)
        guard try opening(found) == nil else { throw Outcome.opensTab }
        var filled = false
        defer {
            if link.chooser != nil, !filled { link.notes.append("FILE_PICKER_BLOCKED") }
            link.expectingChooser = nil
        }
        // Only a chooser that opens once the pointer is there is this command's.
        try strike(handle, index, found) { self.link.expectingChooser = handle.channel }
        let end = desk.now() + 2
        while link.chooser == nil, desk.now() < end {
            desk.pause(0.05)
            _ = try prove(handle)
        }
        guard let chooser = link.chooser else { throw Outcome.noFileField }
        // It can be a field of another document in the same process, perhaps another site's, or of the page the click led to.
        guard chooser["frameId"] as? String == handle.target else { throw Outcome.inFrame }
        guard root(try tree(handle)) == found.page else { throw Outcome.stale }
        guard let field = chooser["backendNodeId"] as? Int else { throw Outcome.noFileField }
        let reply = try fill(field)
        filled = true
        return reply
    }

    // A click at a pixel of the latest picture, for what a page draws and `observe` cannot list. For a frame it is a
    // pixel of the tab's picture that shows the frame.
    private func point(_ token: String, _ across: String, _ downward: String) throws -> [String] {
        let (_, handle) = try held(token)
        guard let x = canonicalID(across), let y = canonicalID(downward), x <= 99_999, y <= 99_999 else { throw Outcome.arguments }
        let tab = handle.tab.flatMap { handles[$0] } ?? handle
        guard let view = tab.view, let own = handle.view else { throw Outcome.stale }
        guard x < view.width, y < view.height else { throw Outcome.arguments }
        begin()
        _ = try prove(handle)
        let place = try pixel(x, y, view, own, tab, handle)
        try approach(handle, place)
        guard try pixel(x, y, view, own, tab, handle) == place else { throw Outcome.stale }
        try press(handle, at: place)
        return ["CLICKED"]
    }

    // The place of a picture's pixel, once it is certain that the page still shows there what the picture shows and
    // that a press there opens nothing.
    private func pixel(_ x: UInt64, _ y: UInt64, _ view: View, _ own: View, _ tab: Handle, _ handle: Handle) throws -> Spot {
        // The window must still show the part of the page, and the document, that the picture shows.
        var sight = try sight(tab)
        guard sight == view.sight else { throw Outcome.stale }
        // The display's scale is the only thing between the two sizes. In a page zoomed in Chrome it was never
        // measured that the hit test and the click mean the same spot, so that is refused.
        guard sight.zoom == 1 else { throw Outcome.obscured }
        // (An absurd page size, zero included, gives a scale outside the range.)
        let scale = Double(view.width) / sight.width
        guard (0.5...4).contains(scale), abs(Double(view.height) - sight.height * scale) < 1 else { throw Outcome.obscured }
        var left = ((Double(x) + 0.5) / scale).rounded(.down), top = ((Double(y) + 0.5) / scale).rounded(.down)
        if handle.tab != nil {
            sight = try self.sight(handle)
            let corner = try place(handle, sight, in: tab)
            guard sight == own.sight, root(try branch(tab, corner.owner)) == view.root, [corner.left, corner.top] == own.corner else { throw Outcome.stale }
            (left, top) = (left - corner.left, top - corner.top)
            guard left >= 0, top >= 0 else { throw Outcome.obscured }
        }
        let (spot, across, downward) = try spot((left, top), sight)
        guard let hit = try? link.call(.hit, spot, on: handle.channel, until: deadline),
              let backend = hit["backendNodeId"] as? Int else { throw Outcome.obscured }
        // A click reaches into frames, and what is in one is another document, perhaps another site's.
        guard hit["frameId"] as? String == handle.target else { throw Outcome.inFrame }
        // Nothing around the spot may open a tab. What is hit is whatever is drawn there, so every step up may be the
        // control that takes the click; a label or an image map passes it to a control that is somewhere else.
        let nodes = try branch(handle, backend)
        guard root(nodes) == own.root else { throw Outcome.stale }
        guard var current = nodes.first(where: { $0["backendDOMNodeId"] as? Int == backend }) else { throw Outcome.opensTab }
        var byID = [String: Fields]()
        for node in nodes { if let id = node["nodeId"] as? String, byID[id] == nil { byID[id] = node } }
        for depth in 0... {
            if let backend = current["backendDOMNodeId"] as? Int {
                let (name, attributes, _, _, _) = try describe(backend, handle)
                guard !frameOwners.contains(name) else { throw Outcome.inFrame }
                guard !dropDown(name, attributes) else { throw Outcome.chooseOption }
                guard name != "LABEL", attributes["usemap"] == nil, !opensTab(name, attributes, control: true)
                else { throw Outcome.opensTab }
            }
            // A walk that does not reach the top of the page proves nothing, so it refuses.
            if topmost(current) {
                guard current["backendDOMNodeId"] as? Int == own.root else { throw Outcome.opensTab }
                break
            }
            guard depth < 256, let next = (current["parentId"] as? String).flatMap({ byID[$0] }) else { throw Outcome.opensTab }
            current = next
        }
        try uncovered(handle, sight, across, downward)
        return Spot(x: across, y: downward, node: backend)
    }

    // `held` is for what happens while the button is down in a drag.
    private func event(_ kind: String, _ x: Double, _ y: Double, held: Bool = false) -> (Method, Fields) {
        let moves = kind == "mouseMoved"
        var event: Fields = ["type": kind, "x": x, "y": y, "button": moves && !held ? "none" : "left", "clickCount": moves ? 0 : 1]
        if held { event["buttons"] = 1 }
        return (.mouse, event)
    }

    private func mouse(_ handle: Handle, _ kind: String, _ x: Double, _ y: Double, held: Bool = false) throws {
        try input(handle, [event(kind, x, y, held: held)])
    }

    // What goes down and up again is sent together, and all of it must have arrived.
    private func input(_ handle: Handle, _ events: [(Method, Fields)]) throws {
        for answer in try link.calls(events, on: handle.channel, until: deadline) { _ = try answer.get() }
    }

    // Moves the pointer to a place. The page can react to it before anything is pressed: a menu that was open under it
    // closes and what stood below moves up, a link gets another target, a window opens. So whoever presses checks
    // everything again after this, not a part of it.
    private func approach(_ handle: Handle, _ place: Spot) throws {
        rests = nil
        try scripted(handle, waiting: false) { try self.mouse(handle, "mouseMoved", place.x, place.y) }.get()
    }

    private func press(_ handle: Handle, at place: Spot, _ ready: () -> Void = {}) throws {
        try send(handle) {
            ready()
            try self.input(handle, ["mousePressed", "mouseReleased"].map { self.event($0, place.x, place.y) })
        }
    }

    // Where a numbered element can be pressed, once it is certain that it is still the same, in the document it was
    // listed in, and that pressing it opens nothing. That it is hit (`aim`) proves that this is the document shown.
    private func pressable(_ handle: Handle, _ index: String, renamed: Bool = false) throws -> Spot {
        let found = try look(handle, at: index, renamed: renamed)
        guard try opening(found) == nil else { throw Outcome.opensTab }
        return try aim(handle, found)
    }

    // One click on a numbered element that was just reached and opens nothing (`found`). When the page moved it, the
    // pointer follows: twice, and only while the element also has its name. A pointer that still rests on the control
    // since the click before is not sent there again: the page has reacted to it already, and `found` is what was seen
    // after that, with nothing sent since.
    private func strike(_ handle: Handle, _ index: String, _ found: Look, _ ready: () -> Void = {}) throws {
        for attempt in 0..<3 {
            let place = attempt == 0 ? try aim(handle, found) : try pressable(handle, index)
            let rest = Rest(channel: handle.channel, page: found.page, backend: found.element.backend, spot: place)
            if attempt > 0 || rest != rests {
                try approach(handle, place)
                do { guard try pressable(handle, index, renamed: true) == place else { continue } } catch Outcome.obscured { continue }
            }
            try press(handle, at: place, ready)
            rests = rest
            return
        }
        throw Outcome.obscured
    }

    private func type(_ token: String, _ index: String, _ value: String) throws -> [String] {
        let (_, handle) = try held(token)
        guard value.utf8.count <= 2000 else { throw Outcome.arguments }
        begin()
        _ = try prove(handle)
        let element = try chosen(handle, index), both = [above(element.backend), about(element.backend)]
        let old = try link.calls(both, on: handle.channel, until: deadline)
        let (_, node, _) = try located(element, try branch(of: old[0]), renamed: false)
        guard editable.contains(element.role), !flag(node, "disabled"), !flag(node, "readonly") else { throw Outcome.notEditable }
        let field = try described(old[1])
        guard !dropDown(field.name, field.attributes) else { throw Outcome.chooseOption }
        guard !protected(field.attributes) else { throw Outcome.protectedField }
        // A field that has the focus already is not focused again: what was just read is what focusing would leave.
        if !flag(node, "focused") {
            _ = try scripted(handle) {
                try self.link.call(.focus, ["backendNodeId": element.backend], on: handle.channel, until: self.deadline)
            }.get()
            // Focusing ran page script: text goes only to the same editable, unprotected field, with focus really on it.
            let new = try link.calls(both, on: handle.channel, until: deadline), nodes: [Fields]
            do { nodes = try branch(of: new[0]) } catch Outcome.stale { throw Outcome.notEditable }
            guard let now = nodes.first(where: { $0["backendDOMNodeId"] as? Int == element.backend && $0["ignored"] as? Bool != true }),
                  text(now, "role") == element.role, flag(now, "focused"), !flag(now, "disabled"), !flag(now, "readonly")
            else { throw Outcome.notEditable }
            guard !protected(try described(new[1]).attributes) else { throw Outcome.protectedField }
        }
        try send(handle) {
            var down: Fields = ["type": "rawKeyDown", "key": "a", "code": "KeyA", "windowsVirtualKeyCode": 65, "modifiers": 4]
            var up = down
            down["commands"] = ["selectAll"]
            up["type"] = "keyUp"
            try self.input(handle, [(.key, down), (.key, up)])
            _ = try self.link.call(.insert, ["text": value], on: handle.channel, until: self.deadline)
        }
        return ["TYPED"]
    }

    private func press(_ key: Fields, _ handle: Handle) throws {
        var down = key
        down["type"] = key["text"] == nil ? "rawKeyDown" : "keyDown"
        var up = key
        up["type"] = "keyUp"
        up["text"] = nil
        try input(handle, [(.key, down), (.key, up)])
    }

    // An input command notes which app is in front. The sweep at its start has already dealt with anything an
    // earlier step caused, against the earlier value, so this one is never carried over from an older command.
    private func begin() { before = desk.front() }

    // A window opened from a frame may name the frame or its tab as the one that opened it.
    private func watch(_ handle: Handle) {
        for target in [handle.target, handle.tab.flatMap { handles[$0]?.target }].compactMap({ $0 }) {
            watched[target] = desk.now() + 0.4
        }
    }

    // One exchange that runs page script before the input (scrolling, focusing). The tab is proved as the last
    // exchange before it, and whether or not it succeeds, the window check and the proof follow at once, before
    // anything else is read or sent.
    private func scripted<T>(_ handle: Handle, waiting: Bool = true, _ exchange: () throws -> T) throws -> Result<T, Error> {
        rests = nil
        _ = try prove(handle, waiting: waiting)
        let result = Result { try exchange() }
        watch(handle)
        if case .failure(let error) = result, (error as? Outcome) == .identity { throw error }
        // The check must not be lost because the exchange used up the command's time; the rest of the command
        // gets no extra time.
        let limit = deadline
        defer { deadline = limit }
        deadline = max(deadline, desk.now() + 2)
        _ = try prove(handle)
        return result
    }

    // The input itself: the check and the proof are the last exchange before it, and one window check follows it.
    // The reply does not wait out the 0.4 s: the session loop keeps checking (`tick`).
    // (`waiting` is for an input that nothing was checked for.)
    private func send(_ handle: Handle, waiting: Bool = false, _ input: () throws -> Void) throws {
        rests = nil
        _ = try prove(handle, waiting: waiting)
        let sent = Result { try input() }
        watch(handle)
        if case .failure(let error) = sent, (error as? Outcome) == .identity { throw error }
        deadline = max(deadline, desk.now() + 2)
        _ = try tabs()
        try sent.get()
    }
}
