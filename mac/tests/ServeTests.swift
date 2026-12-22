import Foundation

// A scripted inbox: each entry is asked once; nil is a wait that ran out, which moves the clock on by that wait.
func scripted(_ seat: Seat, _ entries: [() -> Inbox.Item?]) -> (TimeInterval) -> Inbox.Item? {
    var rest = entries[...]
    return { wait in
        let item = rest.popFirst().flatMap { $0() }
        if item == nil { seat.clock += wait }
        return item
    }
}

// A fresh short folder: a socket path holds 103 bytes, so the usual temporary folder is too deep.
func shortFolder() -> String {
    let path = "/tmp/g-" + String(UInt32.random(in: 0x1000_0000...UInt32.max), radix: 16)
    expect(mkdir(path, 0o700) == 0)
    return path
}

func mode(_ path: String) -> mode_t? {
    var info = stat()
    return lstat(path, &info) == 0 ? info.st_mode : nil
}

func inode(_ path: String) -> ino_t? {
    var info = stat()
    return lstat(path, &info) == 0 ? info.st_ino : nil
}

// A socket file nobody listens on, as a `serve` that was killed leaves it.
func leftSocket(_ path: String) -> ino_t? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { room in
        for (index, byte) in path.utf8.enumerated() { room[index] = byte }
    }
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    return bound == 0 ? inode(path) : nil
}

let uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

// A kept session's listener with its accepting thread.
func serving(_ parent: String, reading: TimeInterval = 2, writing: TimeInterval = 5, peer: uid_t? = nil,
             _ handle: @escaping (String) -> [String]?) throws -> Kept {
    let kept = try Kept(parent: parent)
    try kept.listen()
    Thread.detachNewThread { kept.accept(reading: reading, writing: writing, peer: peer, handle) }
    return kept
}

// A client that sends exactly these bytes, in pieces `pace` seconds apart, and returns what comes back.
// Without `read` it keeps the connection open for `linger` seconds and never reads.
func raw(_ parent: String, _ pieces: [[UInt8]], pace: TimeInterval = 0, read: Bool = true, linger: TimeInterval = 0.05) -> [UInt8]? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(fd) }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { room in
        for (index, byte) in (parent + "/Glide/serve.sock").utf8.enumerated() { room[index] = byte }
    }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else { return nil }
    for piece in pieces {
        if !writeAll(fd, piece, until: uptime() + 2, now: uptime) { break }
        if pace > 0 { Thread.sleep(forTimeInterval: pace) }
    }
    shutdown(fd, SHUT_WR)
    guard read else {
        Thread.sleep(forTimeInterval: linger)
        return []
    }
    return readAll(fd, limit: 16 << 20, until: uptime() + 5, now: uptime)
}

func serveChecks() throws {
    // The commands.
    if case .serve = try Command(["serve"]), case .send = try Command(["send"]), case .session = try Command(["session"]) {} else { expect(false) }
    for args in [["serve", "x"], ["send", "observe h1"], ["session", "--stay"], ["send", "-"]] {
        rejects(.arguments) { _ = try Command(args) }
    }
    expect(try Command(["serve"]).url == nil && Command(["send"]).url == nil)

    // One rule for a command line, on every route.
    expect(commandLine("observe h1") && commandLine(String(repeating: "a", count: 4096)) && commandLine("type h1 2 é ok"))
    for bad in ["", String(repeating: "a", count: 4097), "a\nb", "a\r", "a\tb", "a\u{7f}", "a\u{200b}b", "a\u{2028}b", "a\u{2029}b", "\u{feff}a"] {
        expect(!commandLine(bad))
    }
    expect(requestLine(Array("observe h1\n".utf8)) == "observe h1" && requestLine(Array("observe h1".utf8)) == nil)
    expect(requestLine(Array("a\nb\n".utf8)) == nil && requestLine([10]) == nil && requestLine([0xff, 10]) == nil && requestLine([]) == nil)
    expect(requestLine(Array((String(repeating: "a", count: 4096) + "\n").utf8))?.utf8.count == 4096)
    expect(typedLine(Array("observe h1\n".utf8)) == "observe h1" && typedLine(Array("observe h1".utf8)) == "observe h1")
    expect(typedLine(Array("a\n\n".utf8)) == nil && typedLine(Array("a\nb".utf8)) == nil && typedLine([0xff]) == nil && typedLine([]) == nil)

    // The last line of a reply.
    expect(doneLine("DONE 1 OK") == (true, true) && doneLine("DONE 12 FOCUS_TAKEN") == (true, false))
    for bad in [nil, "", "DONE", "DONE 1", "DONE 0 OK", "DONE 01 OK", "DONE +1 OK", "DONE 1 ok", "DONE 1 OK ", "DONE 1 OK x", " DONE 1 OK", "DONE x OK", "CLICKED"] {
        expect(doneLine(bad) == (false, false))
    }

    // Focus is handed back to applications, never to the login window or the screen saver.
    expect(handsBackTo(bundle: nil) && handsBackTo(bundle: "com.google.Chrome") && handsBackTo(bundle: "com.apple.Terminal"))
    expect(!handsBackTo(bundle: "com.apple.loginwindow") && !handsBackTo(bundle: "com.apple.ScreenSaver.Engine"))

    // The loop's sleep without an idle limit: four minutes, and short while a window check is owed.
    expect(nextWait(now: 10, watchEnd: nil, idleDeadline: .infinity) == 240 && nextWait(now: 10, watchEnd: 10.4, idleDeadline: .infinity) == 0.05)
    expect(nextWait(now: 500, watchEnd: nil, idleDeadline: 600) == 100)

    try pumpChecks()
    stopChecks()
    try folderChecks()
    try socketChecks()
}

func pumpChecks() throws {
    // Commands are answered in order; the end of input releases the tabs.
    do {
        let (browser, seat, session) = held()
        var replies = [[String]]()
        let collect: ([String]) -> Bool = { replies.append($0); return true }
        let well = pump(session, idleLimit: 600, now: { seat.clock }, next: scripted(seat, [
            { .line("observe h1", answer: collect) }, { .line("key h1 Tab", answer: collect) }, { .end }]))
        expect(well && session.over && !session.lost && replies.map(\.last) == ["DONE 3 OK", "DONE 4 OK"])
        expect(browser.names().last == "Target.detachFromTarget")
    }
    // The idle limit ends a session; each command starts it again.
    do {
        let (browser, seat, session) = held()
        var waits = [TimeInterval]()
        var first = true
        let well = pump(session, idleLimit: 600, now: { seat.clock }) { wait in
            if first {
                first = false
                seat.clock = 100
                return .line("observe h1", answer: { _ in true })
            }
            waits.append(wait)
            seat.clock += wait
            return nil
        }
        expect(well && session.over && waits == [240, 240, 120] && seat.clock == 700)
        expect(browser.names().last == "Target.detachFromTarget")
    }
    // A kept session has no idle limit. It asks every four minutes whether Chrome is there; when it is not, the
    // loop ends and nothing is sent to it.
    do {
        let (browser, seat, session) = held()
        var asked = 0
        let start = browser.sent.count
        let well = pump(session, idleLimit: nil, now: { seat.clock }, alive: { asked += 1; return asked < 5 }) { wait in
            seat.clock += wait
            return nil
        }
        expect(!well && asked == 5 && seat.clock == 1200 && !session.over && browser.sent.count == start)
    }
    // That question is not asked while a window check is owed: the check runs instead.
    do {
        let (browser, seat, session) = held()
        var asked = [TimeInterval]()
        let well = pump(session, idleLimit: nil, now: { seat.clock }, alive: { asked.append(seat.clock); return false },
                        next: scripted(seat, [{ .line("click h1 1", answer: { _ in true }) }]))
        expect(!well && asked.count == 1 && asked[0] > 240 && browser.count("Target.getTargets") > 10)
    }
    // A window found between two commands of a kept session: the next command reports it and the loop ends; with no
    // command it ends 600 s later, and Chrome is not asked anything more.
    for collected in [true, false] {
        let (browser, seat, session) = held()
        var replies = [[String]](), asked = 0
        let collect: ([String]) -> Bool = { replies.append($0); return true }
        var entries: [() -> Inbox.Item?] = [{ .line("click h1 1", answer: collect) }, {
            popup(browser)
            seat.front = 45
            return nil
        }]
        if collected { entries.append({ .line("observe h1", answer: collect) }) }
        let well = pump(session, idleLimit: nil, now: { seat.clock }, alive: { asked += 1; return true }, next: scripted(seat, entries))
        expect(well && session.over && session.owed != collected && asked == 0 && closedTabs(browser) == ["P1"])
        expect(collected ? replies.last == ["FOCUS RESTORED", "DONE 4 FOCUS_TAKEN"] && seat.clock < 1
                         : replies.count == 1 && seat.clock > 600 && seat.clock < 601)
    }
    // The end of input, a signal or a lost connection ends the loop at once, also while a report waits.
    for last in ["end", "lost"] {
        let (browser, seat, session) = held()
        let well = pump(session, idleLimit: nil, now: { seat.clock }, next: scripted(seat, [
            { .line("click h1 1", answer: { _ in true }) }, { popup(browser); seat.front = 45; return nil },
            { last == "end" ? .end : .lost }]))
        expect(well == (last == "end") && session.over && session.owed && seat.clock < 1)
    }
    // A lost connection: nothing is sent, the tabs are not released.
    do {
        let (browser, seat, session) = held()
        let start = browser.sent.count
        expect(!pump(session, idleLimit: nil, now: { seat.clock }, next: scripted(seat, [{ .lost }])))
        expect(browser.sent.count == start && !session.over)
    }
    // A reply that cannot be delivered ends the loop, and the tabs are released.
    do {
        let (browser, seat, session) = held()
        let well = pump(session, idleLimit: 600, now: { seat.clock }, next: scripted(seat, [
            { .line("observe h1", answer: { _ in false }) }, { .line("observe h1", answer: { _ in expect(false); return true }) }]))
        expect(well && session.over && browser.names().last == "Target.detachFromTarget")
    }
    // Nothing is released into a Chrome that is no longer the validated one.
    for way in ["end", "quit", "idle"] {
        let (browser, seat, session) = held()
        let start = browser.sent.count
        var replies = [[String]]()
        var entries: [() -> Inbox.Item?] = [{ seat.running = false; return nil }]
        if way == "end" { entries.append({ .end }) }
        if way == "quit" { entries.append({ .line("quit", answer: { replies.append($0); return true }) }) }
        let well = pump(session, idleLimit: 600, now: { seat.clock }, next: scripted(seat, entries))
        expect(!well && session.over && session.lost && browser.sent.count == start)
        expect(way != "quit" || replies == [["DONE 3 CHROME_UNAVAILABLE"]])
    }
    do {
        let (browser, seat, session) = held()
        seat.running = false
        let start = browser.sent.count
        rejects(.identity) { try session.shutdown() }
        expect(session.over && session.lost && browser.sent.count == start)
    }
    // Every way of finding Chrome or the connection gone marks the session lost.
    for way in ["command", "tick", "closed"] {
        let (browser, seat, session) = held()
        expect(session.run("click h1 1").last == "DONE 3 OK" && !session.lost)
        if way == "closed" { browser.closed = true } else { seat.running = false }
        if way == "tick" { session.tick() } else { expect(session.run("observe h1") == ["DONE 4 CHROME_UNAVAILABLE"]) }
        expect(session.over && session.lost)
    }
    // An ordinary quit is not a lost Chrome.
    do {
        let (_, _, session) = held()
        expect(session.run("quit") == ["DONE 3 OK"] && session.over && !session.lost)
    }

    // The loop hands a reply over and goes straight back to its waiting: a client that does not read its reply
    // holds the socket's thread, not the loop, so the window check keeps running.
    do {
        let parent = shortFolder()
        defer { try? FileManager.default.removeItem(atPath: parent) }
        let (_, seat, session) = held()
        let inbox = Inbox(), count = Asked<Int>(), done = DispatchSemaphore(value: 0)
        count.value = 0
        let padding = [String](repeating: String(repeating: "x", count: 1000), count: 4000)
        let kept = try serving(parent, writing: 3) { line in relay(line, to: inbox, within: 5).map { padding + $0 } }
        Thread.detachNewThread {
            _ = pump(session, idleLimit: nil, now: { seat.clock }) { wait in
                let item = inbox.next(within: wait)
                if item == nil {
                    count.lock.lock()
                    count.value! += 1
                    count.lock.unlock()
                }
                return item
            }
            done.signal()
        }
        Thread.detachNewThread { _ = raw(parent, [Array("click h1 1\n".utf8)], read: false, linger: 1.5) }
        Thread.sleep(forTimeInterval: 0.7)
        count.lock.lock()
        let wakes = count.value!
        count.lock.unlock()
        expect(wakes >= 3)
        inbox.put(.end)
        expect(done.wait(timeout: .now() + 5) == .success)
        kept.end()
    }
    // A command through the socket reaches the session and its reply comes back; `quit` ends the loop.
    do {
        let parent = shortFolder()
        defer { try? FileManager.default.removeItem(atPath: parent) }
        let (_, seat, session) = held()
        let inbox = Inbox(), done = DispatchSemaphore(value: 0)
        let kept = try serving(parent) { relay($0, to: inbox, within: 5) }
        Thread.detachNewThread {
            _ = pump(session, idleLimit: nil, now: { seat.clock }, next: inbox.next(within:))
            done.signal()
        }
        expect(sendKept("observe h1", parent: parent, until: uptime() + 5, now: uptime).last == "DONE 3 OK")
        expect(sendKept("nonsense", parent: parent, until: uptime() + 5, now: uptime) == ["DONE 4 INVALID_REQUEST"])
        expect(sendKept("quit", parent: parent, until: uptime() + 5, now: uptime) == ["DONE 5 OK"])
        expect(done.wait(timeout: .now() + 5) == .success)
        // The loop is gone: a command gets no reply.
        expect(relay("observe h1", to: inbox, within: 0.1) == nil)
        kept.end()
    }
}

func stopChecks() {
    // A stop that comes first cancels what is named later, at once; one that comes later cancels what is named
    // then; nothing is cancelled twice by one request, and nothing once it is taken back.
    do {
        var calls = [String]()
        let stop = Stop()
        expect(!stop.isRequested)
        stop.cancels { calls.append("a") }
        stop.cancels(nil)
        stop.request()
        expect(stop.isRequested && calls.isEmpty)
        stop.cancels { calls.append("b") }
        expect(calls == ["b"])
        let other = Stop()
        other.cancels { calls.append("c") }
        other.request()
        expect(calls == ["b", "c"] && other.isRequested)
    }
    // SIGTERM and SIGINT call the handler and the process lives.
    do {
        let arrived = DispatchSemaphore(value: 0)
        let sources = terminations { arrived.signal() }
        kill(getpid(), SIGTERM)
        expect(arrived.wait(timeout: .now() + 5) == .success)
        kill(getpid(), SIGINT)
        expect(arrived.wait(timeout: .now() + 5) == .success)
        sources.forEach { $0.cancel() }
        signal(SIGTERM, SIG_DFL)
        signal(SIGINT, SIG_DFL)
    }
}

func folderChecks() throws {
    let files = FileManager.default
    // `send` creates nothing; `serve` creates the folder for this user only.
    do {
        let parent = shortFolder()
        defer { try? files.removeItem(atPath: parent) }
        rejects(.place) { _ = try keptFolder(parent: parent, create: false) }
        expect(mode(parent + "/Glide") == nil)
        expect(try keptFolder(parent: parent, create: true) == parent + "/Glide")
        expect(mode(parent + "/Glide").map { $0 & 0o7777 } == 0o700)
        expect(try keptFolder(parent: parent, create: false) == parent + "/Glide")
        // Another user's folder is refused.
        rejects(.place) { _ = try keptFolder(parent: parent, create: false, owner: getuid() + 1) }
        // Any other mode is refused, also with the special bits.
        for bits in [0o755, 0o750, 0o701, 0o600, 0o1700, 0o2700, 0o4700] as [mode_t] where chmod(parent + "/Glide", bits) == 0 {
            if mode(parent + "/Glide").map({ $0 & 0o7777 }) == bits {
                rejects(.place) { _ = try keptFolder(parent: parent, create: true) }
            }
        }
        expect(chmod(parent + "/Glide", 0o700) == 0)
        // A parent that others can write to is refused.
        for bits in [0o770, 0o707, 0o777] as [mode_t] {
            expect(chmod(parent, bits) == 0)
            rejects(.place) { _ = try keptFolder(parent: parent, create: true) }
        }
        expect(chmod(parent, 0o700) == 0)
        expect((try? keptFolder(parent: parent, create: false)) != nil)
    }
    // A link in place of the folder or of its parent, or a file in place of the folder, is refused.
    do {
        let parent = shortFolder(), elsewhere = shortFolder()
        defer {
            try? files.removeItem(atPath: parent)
            try? files.removeItem(atPath: elsewhere)
        }
        expect(mkdir(elsewhere + "/Glide", 0o700) == 0 && symlink(elsewhere + "/Glide", parent + "/Glide") == 0)
        rejects(.place) { _ = try keptFolder(parent: parent, create: true) }
        expect(unlink(parent + "/Glide") == 0 && files.createFile(atPath: parent + "/Glide", contents: nil))
        rejects(.place) { _ = try keptFolder(parent: parent, create: true) }
        expect(symlink(elsewhere, parent + "/link") == 0)
        rejects(.place) { _ = try keptFolder(parent: parent + "/link", create: true) }
        rejects(.place) { _ = try keptFolder(parent: parent + "/missing", create: true) }
        // Nothing is created before the parent has passed: not through a link, not where others can write.
        let empty = shortFolder(), open = shortFolder()
        defer {
            try? files.removeItem(atPath: empty)
            try? files.removeItem(atPath: open)
        }
        expect(symlink(empty, parent + "/link2") == 0 && chmod(open, 0o777) == 0)
        rejects(.place) { _ = try keptFolder(parent: parent + "/link2", create: true) }
        rejects(.place) { _ = try Kept(parent: parent + "/link2") }
        rejects(.place) { _ = try keptFolder(parent: open, create: true) }
        rejects(.place) { _ = try keptFolder(parent: open, create: true, owner: getuid() + 1) }
        expect(mode(empty + "/Glide") == nil && mode(open + "/Glide") == nil)
        // Nor in a sound directory of somebody else.
        rejects(.place) { _ = try keptFolder(parent: empty, create: true, owner: getuid() + 1) }
        rejects(.place) { _ = try Kept(parent: empty, owner: getuid() + 1) }
        expect(mode(empty + "/Glide") == nil)
    }
    // A path too long for a socket address is refused, not cut.
    do {
        let parent = shortFolder(), deep = parent + "/" + String(repeating: "d", count: 80)
        defer { try? files.removeItem(atPath: parent) }
        expect(mkdir(deep, 0o700) == 0)
        rejects(.place) { _ = try keptFolder(parent: deep, create: true) }
        rejects(.place) { _ = try Kept(parent: deep) }
        expect(mode(deep + "/Glide") == nil)
    }
}

func socketChecks() throws {
    let files = FileManager.default
    // One `serve` at a time, decided by the lock before anything else; its socket is this user's alone, and the
    // second one leaves it alone.
    do {
        let parent = shortFolder(), path = parent + "/Glide/serve.sock"
        defer { try? files.removeItem(atPath: parent) }
        let first = try Kept(parent: parent)
        rejects(.running) { _ = try Kept(parent: parent) }
        try first.listen()
        expect(mode(path).map { $0 & S_IFMT } == S_IFSOCK && mode(path).map { $0 & 0o7777 } == 0o600)
        rejects(.running) { _ = try Kept(parent: parent) }
        expect(mode(path) != nil)
        // Its end removes the socket and frees the lock; ending twice does nothing more.
        first.end()
        first.end()
        expect(mode(path) == nil)
        let second = try Kept(parent: parent)
        try second.listen()
        second.end()
    }
    // The folder is checked again when the socket is made: Chrome's Allow window can stand for two minutes between.
    do {
        let parent = shortFolder(), folder = parent + "/Glide"
        defer { try? files.removeItem(atPath: parent) }
        for change in ["mode", "replaced", "link", "parent"] {
            let kept = try Kept(parent: parent)
            // Nothing in the folder is touched once it fails the check: a socket left there stays as it is.
            let left = leftSocket(folder + "/serve.sock")
            expect(left != nil)
            if change == "mode" { expect(chmod(folder, 0o755) == 0) }
            if change == "replaced" { expect(rename(folder, folder + ".old") == 0 && mkdir(folder, 0o700) == 0) }
            if change == "link" { expect(rename(folder, folder + ".real") == 0 && symlink(folder + ".real", folder) == 0) }
            if change == "parent" { expect(chmod(parent, 0o777) == 0) }
            rejects(.place) { try kept.listen() }
            expect(Set(["", ".old", ".real"].compactMap { inode(folder + $0 + "/serve.sock") }) == [left!])
            kept.end()
            expect(chmod(parent, 0o700) == 0)
            for name in ["", ".old", ".real"] { try? files.removeItem(atPath: folder + name) }
        }
    }
    // The same at every later moment of making the socket: before the bind, after it, and after the mode is set.
    // A socket in the folder that took the name is not touched; what the old folder holds is removed only once it
    // was taken for the bound socket (after the mode is set).
    // "bound+": as "bound", and another socket has taken the place of the bound one in the old folder.
    for moment in ["bind", "bound", "bound+", "mode"] {
        let parent = shortFolder(), folder = parent + "/Glide"
        defer { try? files.removeItem(atPath: parent) }
        let kept = try Kept(parent: parent)
        var other: ino_t?, old: ino_t?
        rejects(.place) {
            try kept.listen { step in
                guard step == moment.prefix(5) else { return }
                expect((inode(folder + "/serve.sock") != nil) == (moment != "bind"))
                expect(rename(folder, folder + ".old") == 0 && mkdir(folder, 0o700) == 0)
                // (Before the bind the new folder stays empty: nothing may be bound into it.)
                if moment != "bind" { other = leftSocket(folder + "/serve.sock") }
                if moment == "bound+" { expect(unlink(folder + ".old/serve.sock") == 0 && leftSocket(folder + ".old/serve.sock") != nil) }
                old = inode(folder + ".old/serve.sock")
            }
        }
        // After the bind and before the entry is taken for the bound socket, nothing in the old folder is known to
        // be ours, so it stays (nobody listens on it); once it was taken, it is removed.
        let stays = moment.hasPrefix("bound")
        expect((other != nil) == (moment != "bind") && (old != nil) == (moment != "bind"))
        expect(inode(folder + "/serve.sock") == other && inode(folder + ".old/serve.sock") == (stays ? old : nil))
        kept.end()
        expect(inode(folder + "/serve.sock") == other && inode(folder + ".old/serve.sock") == (stays ? old : nil))
        // The lock went with it: the folder that has the name now can be served.
        let next = try Kept(parent: parent)
        try next.listen()
        next.end()
    }
    // An entry that takes the socket's place while it is made is refused and left alone.
    for moment in ["bound", "mode"] {
        let parent = shortFolder(), path = parent + "/Glide/serve.sock"
        defer { try? files.removeItem(atPath: parent) }
        let kept = try Kept(parent: parent)
        rejects(.place) {
            try kept.listen { step in
                guard step == moment else { return }
                expect(unlink(path) == 0)
                if moment == "bound" { expect(files.createFile(atPath: path, contents: nil)) }
                else { expect(leftSocket(path) != nil && chmod(path, 0o600) == 0) }
            }
        }
        let there = inode(path)
        expect(there != nil)
        kept.end()
        expect(inode(path) == there)
    }
    // A socket whose mode was changed while it was made is not served; it is the bound one, so it is removed.
    do {
        let parent = shortFolder(), path = parent + "/Glide/serve.sock"
        defer { try? files.removeItem(atPath: parent) }
        let kept = try Kept(parent: parent)
        rejects(.place) { try kept.listen { if $0 == "mode" { expect(chmod(path, 0o660) == 0) } } }
        expect(inode(path) == nil)
        kept.end()
    }
    // A folder that lost its name between being opened and the lock gets no lock file, and neither does the one
    // that took the name.
    do {
        let parent = shortFolder(), folder = parent + "/Glide"
        defer { try? files.removeItem(atPath: parent) }
        rejects(.place) {
            _ = try Kept(parent: parent) { expect(rename(folder, folder + ".old") == 0 && mkdir(folder, 0o700) == 0) }
        }
        expect(mode(folder + "/serve.lock") == nil && mode(folder + ".old/serve.lock") == nil)
        // Nothing is held: the folder that has the name now can be served.
        let next = try Kept(parent: parent)
        next.end()
    }
    // The folder's identity comes from one look.
    do {
        let parent = shortFolder()
        defer { try? files.removeItem(atPath: parent) }
        expect(keptFolderIdentity(parent: parent) == nil && mkdir(parent + "/Glide", 0o700) == 0)
        let found = keptFolderIdentity(parent: parent)
        expect(found != nil && found?.inode == inode(parent + "/Glide"))
        expect(keptFolderIdentity(parent: parent, owner: getuid() + 1) == nil)
    }
    // A socket left behind is replaced; anything else in its place is refused and left as it is.
    do {
        let parent = shortFolder(), path = parent + "/Glide/serve.sock"
        defer { try? files.removeItem(atPath: parent) }
        let left = try Kept(parent: parent)
        try left.listen()
        // (Its lock is given up without the socket being removed, as after a crash.)
        expect(rename(path, path + ".kept") == 0)
        left.end()
        expect(rename(path + ".kept", path) == 0)
        // Nobody listens on what was left: no session, at once.
        expect(sendKept("observe h1", parent: parent, until: uptime() + 5, now: uptime) == ["NO_SESSION"])
        let next = try Kept(parent: parent)
        try next.listen()
        expect(sendKept("observe h1", parent: parent, until: uptime() + 0.3, now: uptime) == ["INCOMPLETE"])
        // An entry that replaced the socket is not removed at the end.
        expect(unlink(path) == 0 && files.createFile(atPath: path, contents: Data("mine".utf8)))
        next.end()
        expect(files.contents(atPath: path) == Data("mine".utf8))
        for kind in ["file", "link", "fifo"] {
            unlink(path)
            if kind == "file" { expect(files.createFile(atPath: path, contents: nil)) }
            if kind == "link" { expect(symlink(parent, path) == 0) }
            if kind == "fifo" { expect(mkfifo(path, 0o600) == 0) }
            let kept = try Kept(parent: parent)
            rejects(.place) { try kept.listen() }
            expect(mode(path) != nil)
            kept.end()
            expect(mode(path) != nil)
        }
        // Another socket that took the place of the bound one is not removed at the end either.
        unlink(path)
        let mine = try Kept(parent: parent)
        try mine.listen()
        expect(rename(path, path + ".old") == 0)
        let other = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { room in
            for (index, byte) in path.utf8.enumerated() { room[index] = byte }
        }
        expect(withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(other, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0)
        mine.end()
        expect(mode(path).map { $0 & S_IFMT } == S_IFSOCK)
        close(other)
        // The lock must be an ordinary file of this user.
        unlink(path)
        expect(unlink(parent + "/Glide/serve.lock") == 0 && symlink(parent + "/x", parent + "/Glide/serve.lock") == 0)
        rejects(.place) { _ = try Kept(parent: parent) }
        expect(mode(parent + "/x") == nil)
        expect(unlink(parent + "/Glide/serve.lock") == 0 && mkfifo(parent + "/Glide/serve.lock", 0o600) == 0)
        rejects(.place) { _ = try Kept(parent: parent) }
    }
    // No session: `send` answers at once and creates nothing.
    do {
        let parent = shortFolder()
        defer { try? files.removeItem(atPath: parent) }
        let start = uptime()
        expect(sendKept("observe h1", parent: parent, until: uptime() + 40, now: uptime) == ["NO_SESSION"])
        expect(mode(parent + "/Glide") == nil)
        let kept = try Kept(parent: parent)
        expect(sendKept("observe h1", parent: parent, until: uptime() + 40, now: uptime) == ["NO_SESSION"])
        kept.end()
        expect(chmod(parent + "/Glide", 0o755) == 0)
        expect(sendKept("observe h1", parent: parent, until: uptime() + 40, now: uptime) == ["NO_SESSION"])
        expect(sendKept("a\tb", parent: parent, until: uptime() + 40, now: uptime) == ["INVALID_REQUEST"])
        expect(uptime() - start < 2)
    }
    // The transport.
    do {
        let parent = shortFolder()
        defer { try? files.removeItem(atPath: parent) }
        let seen = Asked<[String]>()
        seen.value = []
        let big = [String](repeating: String(repeating: "y", count: 99), count: 1000)
        let kept = try serving(parent, reading: 0.3, writing: 0.5) { line in
            seen.lock.lock()
            seen.value!.append(line)
            seen.lock.unlock()
            if line == "slow" { Thread.sleep(forTimeInterval: 0.1) }
            if line == "none" { return nil }
            if line == "cut" { return ["partial"] }
            if line == "big" { return big + ["DONE 2 OK"] }
            if line == "huge" { return [String](repeating: String(repeating: "z", count: 1000), count: 4000) + ["DONE 3 OK"] }
            return ["got " + String(line.prefix(20)) + " \(line.utf8.count)", "DONE 1 OK"]
        }
        func ask(_ line: String) -> [String] { sendKept(line, parent: parent, until: uptime() + 5, now: uptime) }
        func heard() -> [String] {
            seen.lock.lock()
            defer { seen.lock.unlock() }
            return seen.value!
        }
        // A reply comes back whole and only for its own command; the longest command arrives whole.
        expect(ask("observe h1") == ["got observe h1 10", "DONE 1 OK"])
        let long = String(repeating: "a", count: 4096)
        expect(ask(long) == ["got " + String(repeating: "a", count: 20) + " 4096", "DONE 1 OK"])
        expect(ask("big") == big + ["DONE 2 OK"])
        // A reply without its last line, and no reply at all, are incomplete.
        expect(ask("cut") == ["partial", "INCOMPLETE"] && ask("none") == ["INCOMPLETE"])
        // Wrong requests are closed unanswered and never reach the session.
        let before = heard().count
        expect(raw(parent, [Array("observe h1\nquit\n".utf8)]) == [])
        expect(raw(parent, [Array("observe h1".utf8)]) == [])
        expect(raw(parent, [Array((long + "a\n").utf8)]) == [])
        expect(raw(parent, [Array((long + "\n\n").utf8)]) == [])
        expect(raw(parent, [[0xff, 0xfe, 10]]) == [])
        expect(raw(parent, [[]]) == [])
        // One byte at a time does not stretch the limit: the request is dropped 0.3 s after it began.
        let start = uptime()
        expect(raw(parent, "observe h1\n".utf8.map { [$0] }, pace: 0.1) == [])
        expect(uptime() - start < 3 && heard().count == before)
        // A client that does not read its reply, and stays, holds the listener for the write limit only (0.5 s).
        let gone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = raw(parent, [Array("huge\n".utf8)], read: false, linger: 2.5)
            gone.signal()
        }
        Thread.sleep(forTimeInterval: 0.1)
        let held = uptime()
        expect(ask("observe h1") == ["got observe h1 10", "DONE 1 OK"] && uptime() - held < 1.5)
        expect(gone.wait(timeout: .now() + 5) == .success)
        // A client that connects and is gone at once is passed over; the next one is answered.
        for _ in 0..<5 { expect(raw(parent, [], read: false, linger: 0) != nil) }
        expect(ask("observe h1") == ["got observe h1 10", "DONE 1 OK"])
        // Two clients at once each get their own reply.
        let both = DispatchGroup(), answers = Asked<[[String]]>()
        answers.value = []
        for line in ["slow", "observe h2"] {
            both.enter()
            Thread.detachNewThread {
                let answer = ask(line)
                answers.lock.lock()
                answers.value!.append(answer)
                answers.lock.unlock()
                both.leave()
            }
        }
        expect(both.wait(timeout: .now() + 10) == .success)
        expect(Set(answers.value!) == [["got slow 4", "DONE 1 OK"], ["got observe h2 10", "DONE 1 OK"]])
        // `send` itself: one line from its input, with or without a line feed; anything else contacts nobody.
        func typed(_ bytes: [UInt8]) -> [String] {
            var ends: [Int32] = [0, 0]
            expect(pipe(&ends) == 0)
            defer { close(ends[0]) }
            expect(write(ends[1], bytes, bytes.count) == bytes.count)
            close(ends[1])
            return send(from: ends[0], parent: parent, within: 5)
        }
        let count = heard().count
        expect(typed(Array("observe h1\n".utf8)) == ["got observe h1 10", "DONE 1 OK"])
        expect(typed(Array("observe h1".utf8)) == ["got observe h1 10", "DONE 1 OK"])
        for wrong in [Array("a\nb\n".utf8), Array((long + "a").utf8), [0xff, 10], [], [10]] as [[UInt8]] {
            expect(typed(wrong) == ["INVALID_REQUEST"])
        }
        expect(heard().count == count + 2)
        // Input that never ends is given up on, and nobody is contacted.
        var ends: [Int32] = [0, 0]
        expect(pipe(&ends) == 0)
        let began = uptime()
        expect(send(from: ends[0], parent: parent, within: 0.2) == ["INVALID_REQUEST"] && heard().count == count + 2)
        expect(uptime() - began < 2)
        // A write to a socket nobody reads ends at its deadline.
        var ends2: [Int32] = [0, 0]
        expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends2) == 0)
        expect(unblocked(ends2[0]) && fcntl(ends2[0], F_GETFL) & O_NONBLOCK != 0 && fcntl(ends2[1], F_GETFL) & O_NONBLOCK == 0)
        expect(!unblocked(-1))
        let wrote = uptime()
        expect(!writeAll(ends2[0], [UInt8](repeating: 97, count: 4_000_000), until: uptime() + 0.3, now: uptime))
        expect(uptime() - wrote < 2)
        close(ends2[0])
        close(ends2[1])
        // The reading limit: one byte over is nothing, exactly the limit is everything.
        for (size, limit) in [(11, 10), (10, 10), (0, 10)] {
            var pair: [Int32] = [0, 0]
            expect(pipe(&pair) == 0)
            expect(write(pair[1], [UInt8](repeating: 97, count: size), size) == size)
            close(pair[1])
            expect(readAll(pair[0], limit: limit, until: uptime() + 2, now: uptime)?.count == (size > limit ? nil : size))
            close(pair[0])
        }
        close(ends[0])
        close(ends[1])
        // Each side talks only to the same user.
        expect(sendKept("observe h1", parent: parent, peer: getuid() + 1, until: uptime() + 5, now: uptime) == ["NO_SESSION"])
        expect(heard().count == count + 2)
        kept.end()
        expect(ask("observe h1") == ["NO_SESSION"])
        let strict = try serving(parent, peer: getuid() + 1) { _ in expect(false); return ["DONE 1 OK"] }
        expect(ask("observe h1") == ["INCOMPLETE"])
        strict.end()
    }
}
