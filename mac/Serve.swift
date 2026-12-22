import Foundation

// The session loop, and the kept session: `serve` holds one allowed debugging connection and takes its commands
// from a private socket, `send` hands it one command. Foundation and POSIX only, so the tests run all of it.

// One command line as every route takes it: 1 to 4096 bytes and no format, control or separator characters.
func commandLine(_ line: String) -> Bool {
    (1...4096).contains(line.utf8.count) && line.unicodeScalars.allSatisfy {
        ![.format, .control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
    }
}

// What the session loop waits for.
final class Inbox: @unchecked Sendable {
    enum Item {
        case line(String, answer: ([String]) -> Bool)
        case end    // end of input or a signal: release the tabs and stop
        case lost   // the debugging connection closed: stop, send nothing
    }

    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var items = [Item]()

    func put(_ item: Item) {
        lock.lock()
        items.append(item)
        lock.unlock()
        ready.signal()
    }

    func next(within wait: TimeInterval) -> Item? {
        guard ready.wait(timeout: .now() + wait) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return items.removeFirst()
    }
}

// The session loop. It answers commands, runs the window check that is owed between them, and ends on `quit`, the
// end of input, the idle limit (none for a kept session) or a Chrome that is gone. An ending its own check found
// waits for the one command that reports it, at most 600 s. False when Chrome or the connection was lost.
func pump(_ session: Session, idleLimit: TimeInterval?, now: () -> TimeInterval, alive: () -> Bool = { true },
          next: (TimeInterval) -> Inbox.Item?) -> Bool {
    var idleDeadline = idleLimit.map { now() + $0 } ?? .infinity
    var reportDeadline = TimeInterval.infinity
    while !session.over || session.owed {
        if session.over, reportDeadline == .infinity { reportDeadline = now() + 600 }
        guard let wait = nextWait(now: now(), watchEnd: session.watchEnd, idleDeadline: min(idleDeadline, reportDeadline))
        else { break }
        guard let item = next(wait) else {
            // Nothing arrived: the window check if one is owed, otherwise a look at whether Chrome is still there.
            if session.watchEnd != nil { session.tick() } else if !session.over, !alive() {
                session.abandon()
                return false
            }
            continue
        }
        guard case let .line(line, answer) = item else {
            guard case .lost = item else { break }
            // Nothing is sent to a Chrome that is gone, but what the session stored on this Mac is removed.
            session.abandon()
            return false
        }
        guard answer(session.run(line)) else { break }
        if let idleLimit { idleDeadline = now() + idleLimit }
    }
    if !session.over { try? session.shutdown() }
    return !session.lost
}

// A request to stop (SIGTERM, SIGINT), which can come before there is anything to stop.
final class Stop: @unchecked Sendable {
    private let lock = NSLock()
    private var cancel: (() -> Void)?
    private var requested = false

    var isRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }

    func request() {
        lock.lock()
        requested = true
        let cancel = cancel
        lock.unlock()
        cancel?()
    }

    // What a request cancels from now on; nil for nothing. A request that already came cancels it at once.
    func cancels(_ cancel: (() -> Void)?) {
        lock.lock()
        self.cancel = cancel
        let late = requested
        lock.unlock()
        if late { cancel?() }
    }
}

// SIGTERM and SIGINT call the handler on a queue instead of ending the process. Nothing runs in a signal handler.
// The caller keeps the sources for as long as the handler should be called.
func terminations(_ handler: @escaping () -> Void) -> [DispatchSourceSignal] {
    [SIGTERM, SIGINT].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler(handler: handler)
        source.resume()
        return source
    }
}

// Under a locked screen the login window (or the screen saver) is in front. Focus is never handed back to those.
func handsBackTo(bundle: String?) -> Bool {
    bundle != "com.apple.loginwindow" && bundle != "com.apple.ScreenSaver.Engine"
}

// One look, by name, at the folder the socket lives in: `<parent>/Glide`, a real directory of this user that nobody
// else can enter, inside a real directory of this user that nobody else can write to. Its identity, or nil.
func keptFolderIdentity(parent: String, owner: uid_t = getuid()) -> (device: dev_t, inode: ino_t)? {
    guard keptParent(parent, owner: owner), let info = ownDirectory(parent + "/Glide", owner, mask: 0o7777, bits: 0o700)
    else { return nil }
    return (info.st_dev, info.st_ino)
}

// A real directory (never a link) of this user whose mode bits under `mask` are exactly `bits`.
private func ownDirectory(_ path: String, _ owner: uid_t, mask: mode_t, bits: mode_t) -> stat? {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == owner, info.st_mode & mask == bits
    else { return nil }
    return info
}

// What must hold before anything is created: the parent is such a directory and nobody else can write to it, and
// the socket's path fits a socket address (103 bytes; a longer one is refused, never cut).
private func keptParent(_ parent: String, owner: uid_t) -> Bool {
    ownDirectory(parent, owner, mask: 0o022, bits: 0) != nil
        && (parent + "/Glide/serve.sock").utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
}

// The folder's path, when it passes that look. Only `serve` creates it, and only inside a parent that passed.
func keptFolder(parent: String, create: Bool, owner: uid_t = getuid()) throws -> String {
    if create, keptParent(parent, owner: owner) { mkdir(parent + "/Glide", 0o700) }
    guard keptFolderIdentity(parent: parent, owner: owner) != nil else { throw Outcome.place }
    return parent + "/Glide"
}

// Pictures of held tabs: `<parent>/Glide/pictures`, 0700, one 0600 file each. A picture is a page of the owner's
// signed-in browser, so every step goes through a descriptor of a folder that was checked, the folder is checked
// again before each picture, and a picture leaves the folder only by being removed.
final class Pictures {
    private let parent: String
    private let owner: uid_t
    private var folder: Int32 = -1
    private var path: String { parent + "/Glide/pictures" }
    private static let form = #"\Ap-[1-9][0-9]{0,9}-[0-9a-f]{16}\.png\z"#

    init(parent: String, owner: uid_t = getuid()) {
        self.parent = parent
        self.owner = owner
    }

    deinit { if folder >= 0 { close(folder) } }

    // A real directory of this user with exactly 0700, as the opened descriptor says.
    private func sound(_ fd: Int32) -> (device: dev_t, inode: ino_t)? {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == owner,
              info.st_mode & 0o7777 == 0o700 else { return nil }
        return (info.st_dev, info.st_ino)
    }

    // The open folder is sound, and both names lead to it: `Glide` passes its own look, and `pictures` in it is
    // this very directory, not a link to it.
    private func holds(_ fd: Int32) -> Bool {
        var named = stat()
        guard fd >= 0, let mine = sound(fd), keptFolderIdentity(parent: parent, owner: owner) != nil,
              lstat(path, &named) == 0, named.st_mode & S_IFMT == S_IFDIR else { return false }
        return (named.st_dev, named.st_ino) == mine
    }

    // The checked folder, opened on first use and again after it stopped holding. (`step` is called once `Glide`
    // is open and once `pictures` is; tests change the folders there.)
    private func opened(step: (String) -> Void) throws -> Int32 {
        if holds(folder) { return folder }
        // The socket's path limit applies here too: one rule for the folder, whatever is put in it.
        let glide = open(try keptFolder(parent: parent, create: true, owner: owner), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard glide >= 0 else { throw Outcome.place }
        defer { close(glide) }
        step("glide")
        // Nothing is made in a folder that is not the one the name leads to.
        guard let home = sound(glide), let named = keptFolderIdentity(parent: parent, owner: owner), named == home
        else { throw Outcome.place }
        guard mkdirat(glide, "pictures", 0o700) == 0 || errno == EEXIST else { throw Outcome.place }
        let fd = openat(glide, "pictures", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Outcome.place }
        step("pictures")
        guard holds(fd) else {
            close(fd)
            throw Outcome.place
        }
        // The folder used until now stays open until another one has passed: the pictures in it are still removed
        // through it when no other folder is accepted.
        if folder >= 0 { close(folder) }
        folder = fd
        sweep()
        return fd
    }

    // Stores one picture and answers its path. The name cannot be guessed and the file is never an existing one.
    func save(_ data: Data, step: (String) -> Void = { _ in }) throws -> String {
        let fd = try opened(step: step)
        var random = [UInt8](repeating: 0, count: 8)
        arc4random_buf(&random, random.count)
        let name = "p-\(getpid())-" + random.map { String(format: "%02x", $0) }.joined() + ".png"
        let file = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Outcome.place }
        var whole = !data.isEmpty
        if whole {
            whole = data.withUnsafeBytes { bytes in
                var done = 0
                while done < bytes.count {
                    let count = write(file, bytes.baseAddress! + done, bytes.count - done)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return false }
                    done += count
                }
                return true
            }
        }
        // A picture that is not whole is not left behind.
        guard close(file) == 0, whole else {
            unlinkat(fd, name, 0)
            throw Outcome.place
        }
        return path + "/" + name
    }

    // Removes a picture this process stored. Any other path, and any other name, is left alone.
    func remove(_ picture: String) {
        let name = String(picture.dropFirst(path.count + 1))
        guard folder >= 0, picture == path + "/" + name, name.hasPrefix("p-\(getpid())-"),
              name.range(of: Pictures.form, options: .regularExpression) != nil else { return }
        unlinkat(folder, name, 0)
    }

    // What a session that was killed left behind: ordinary files of this user, named as `save` names them, whose
    // process is no longer running. Files of a running process (another session) and everything else stay.
    private func sweep() {
        // (A copy of the descriptor: closing the listing must not close the folder.)
        let copy = dup(folder)
        guard copy >= 0, let listing = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return
        }
        defer { closedir(listing) }
        rewinddir(listing)
        var stale = [String]()
        while stale.count < 1000, let entry = readdir(listing) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            guard name.range(of: Pictures.form, options: .regularExpression) != nil,
                  let pid = pid_t(name.split(separator: "-")[1]), pid > 0, kill(pid, 0) != 0, errno == ESRCH else { continue }
            stale.append(name)
        }
        for name in stale {
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == owner else { continue }
            unlinkat(folder, name, 0)
        }
    }
}

private func socketAddress(_ path: String) -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { room in
        for (index, byte) in path.utf8.prefix(room.count - 1).enumerated() { room[index] = byte }
    }
    return address
}

private func sameUser(_ fd: Int32, _ owner: uid_t) -> Bool {
    var user: uid_t = 0, group: gid_t = 0
    return getpeereid(fd, &user, &group) == 0 && user == owner
}

private func prepared(_ fd: Int32) {
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
}

// A connected socket never blocks: measured on macOS 27, a `send` with MSG_DONTWAIT alone still waited for a
// reader that never read.
// False when the flag could not be set; such a socket is not used.
func unblocked(_ fd: Int32) -> Bool {
    let flags = fcntl(fd, F_GETFL)
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
}

// Waits until the descriptor can be read (or written), the deadline passes (nil) or the wait fails (nil).
private func waits(_ fd: Int32, _ events: Int32, until deadline: TimeInterval, now: () -> TimeInterval) -> Bool? {
    while true {
        let left = deadline - now()
        guard left > 0 else { return nil }
        var entry = pollfd(fd: fd, events: Int16(events), revents: 0)
        let ready = poll(&entry, 1, Int32((min(left, 1) * 1000).rounded(.up)))
        if ready > 0 { return true }
        if ready < 0, errno != EINTR { return nil }
    }
}

// Everything up to the end of input. nil when that takes past the deadline, fails, or is more than `limit` bytes.
// Each read follows a `poll`, so it never blocks, also on a descriptor that is not marked non-blocking.
func readAll(_ fd: Int32, limit: Int, until deadline: TimeInterval, now: () -> TimeInterval) -> [UInt8]? {
    var bytes = [UInt8](), chunk = [UInt8](repeating: 0, count: 65_536)
    while true {
        guard waits(fd, POLLIN, until: deadline, now: now) != nil else { return nil }
        // One byte more than allowed is asked for, so too much is seen and not left unread.
        let count = read(fd, &chunk, min(chunk.count, limit + 1 - bytes.count))
        if count == 0 { return bytes }
        if count < 0 {
            if errno == EINTR || errno == EAGAIN { continue }
            return nil
        }
        bytes += chunk[..<count]
        guard bytes.count <= limit else { return nil }
    }
}

// All the bytes, or false when that takes past the deadline or the other side is gone.
func writeAll(_ fd: Int32, _ bytes: [UInt8], until deadline: TimeInterval, now: () -> TimeInterval) -> Bool {
    var sent = 0
    while sent < bytes.count {
        guard waits(fd, POLLOUT, until: deadline, now: now) != nil else { return false }
        let count = bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        if count < 0 {
            if errno == EINTR || errno == EAGAIN { continue }
            return false
        }
        sent += count
    }
    return true
}

// A request on the socket is one command line and one line feed, nothing else.
func requestLine(_ bytes: [UInt8]) -> String? {
    guard bytes.last == 10, let line = String(bytes: bytes.dropLast(), encoding: .utf8), commandLine(line)
    else { return nil }
    return line
}

// What was typed to `send`: one command line, with or without a final line feed.
func typedLine(_ bytes: [UInt8]) -> String? {
    guard let line = String(bytes: bytes.last == 10 ? bytes.dropLast() : bytes[...], encoding: .utf8),
          commandLine(line) else { return nil }
    return line
}

// The last line of a complete reply is `DONE <number> <OUTCOME>`.
func doneLine(_ line: String?) -> (complete: Bool, ok: Bool) {
    guard let parts = line?.components(separatedBy: " "), parts.count == 3, parts[0] == "DONE",
          let number = Int(parts[1]), number > 0, String(number) == parts[1], !parts[2].isEmpty,
          parts[2].allSatisfy({ $0 == "_" || ($0.isASCII && $0.isUppercase) }) else { return (false, false) }
    return (true, parts[2] == "OK")
}

// Hands one command to the session loop and waits for its reply. nil when the loop does not answer.
func relay(_ line: String, to inbox: Inbox, within limit: TimeInterval = 35) -> [String]? {
    let reply = Asked<[String]>(), done = DispatchSemaphore(value: 0)
    inbox.put(.line(line) { lines in
        reply.lock.lock()
        reply.value = lines
        reply.lock.unlock()
        done.signal()
        return true
    })
    _ = done.wait(timeout: .now() + limit)
    reply.lock.lock()
    defer { reply.lock.unlock() }
    return reply.value
}

// The `serve` side: the lock that makes it the only one, and the socket.
final class Kept: @unchecked Sendable {
    private let parent: String
    private let folder: String
    // The folder itself, held open: what is done through this descriptor happens in the folder that was checked,
    // whatever its name leads to later.
    private let pinned: Int32
    private let home: (device: dev_t, inode: ino_t)
    private let owner: uid_t
    private let lockFile: Int32
    private var listener: Int32 = -1
    private var entry: (device: dev_t, inode: ino_t)?
    private let state = NSLock()
    private var stopped = false
    private var accepting = false
    private var ended = false
    private let finished = DispatchSemaphore(value: 0)

    private var path: String { folder + "/serve.sock" }

    // Takes the lock, which the kernel releases when the process ends however it ends. A `serve` does this before
    // it connects to Chrome, so a second one makes Chrome ask nothing.
    // (`step` is called once the folder is open; tests change the folder there.)
    init(parent: String, owner: uid_t = getuid(), step: () -> Void = {}) throws {
        folder = try keptFolder(parent: parent, create: true, owner: owner)
        self.parent = parent
        self.owner = owner
        // The checks are made again on the opened folder, and its identity is taken from there.
        pinned = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard pinned >= 0, fstat(pinned, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == owner,
              info.st_mode & 0o7777 == 0o700 else {
            if pinned >= 0 { close(pinned) }
            throw Outcome.place
        }
        home = (info.st_dev, info.st_ino)
        step()
        // What was opened is what the name leads to: nothing is created in a folder reached some other way.
        guard let named = keptFolderIdentity(parent: parent, owner: owner), named == (info.st_dev, info.st_ino) else {
            close(pinned)
            throw Outcome.place
        }
        lockFile = openat(pinned, "serve.lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFile >= 0, fstat(lockFile, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == owner else {
            if lockFile >= 0 { close(lockFile) }
            close(pinned)
            throw Outcome.place
        }
        guard flock(lockFile, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFile)
            close(pinned)
            throw Outcome.running
        }
    }

    // The name still leads to the pinned folder, and the folder still passes every check. Chrome's Allow window can
    // stand for two minutes between the start and the socket.
    // (One look by name gives the checks and the identity together; the identity it must have is the opened folder's.)
    private func folderHolds() -> Bool {
        guard let named = keptFolderIdentity(parent: parent, owner: owner) else { return false }
        return named == home
    }

    // The socket's entry in the pinned folder, never through a link.
    private func socketEntry() -> stat? {
        var info = stat()
        return fstatat(pinned, "serve.sock", &info, AT_SYMLINK_NOFOLLOW) == 0 ? info : nil
    }

    // Binds the socket. A socket of this user left by an earlier `serve` is replaced, anything else is refused.
    // No umask is needed: the folder lets nobody else in before the socket exists. Everything but the bind itself
    // goes through the pinned folder; macOS has no `bindat`, so the name is checked right before and right after.
    // (`step` is called before the bind, after it and after the mode is set; tests change the folder there.)
    func listen(step: (String) -> Void = { _ in }) throws {
        guard folderHolds() else { throw Outcome.place }
        if let old = socketEntry() {
            guard old.st_mode & S_IFMT == S_IFSOCK, old.st_uid == owner, unlinkat(pinned, "serve.sock", 0) == 0
            else { throw Outcome.place }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Outcome.place }
        prepared(fd)
        // An `accept` after a `poll` must come back when the client is gone again, to see a stop.
        guard unblocked(fd) else {
            close(fd)
            throw Outcome.place
        }
        step("bind")
        var address = socketAddress(path)
        guard folderHolds(), withUnsafePointer(to: &address, {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }) == 0 else {
            close(fd)
            throw Outcome.place
        }
        state.lock()
        listener = fd
        state.unlock()
        step("bound")
        // An entry counts as the bound socket only if it is in the pinned folder while the name still leads there
        // (otherwise the bind went somewhere else, and what is in the pinned folder is not ours). From here
        // `end()` removes it. That it is the very socket of `fd` cannot be shown: macOS has no `bindat`, and a
        // bound socket does not tell its entry. Only a program of the same user could put another one there in
        // between, and such a program can remove or change these entries itself.
        guard folderHolds(), let made = socketEntry(), made.st_mode & S_IFMT == S_IFSOCK, made.st_uid == owner else {
            end()
            throw Outcome.place
        }
        state.lock()
        entry = (made.st_dev, made.st_ino)
        state.unlock()
        guard fchmodat(pinned, "serve.sock", 0o600, AT_SYMLINK_NOFOLLOW) == 0 else {
            end()
            throw Outcome.place
        }
        step("mode")
        // Nobody is served unless the name still leads to the pinned folder (otherwise the bind went somewhere
        // else) and the entry there is still the same socket, now 0600.
        guard folderHolds(), let now = socketEntry(), now.st_mode & S_IFMT == S_IFSOCK, now.st_uid == owner,
              now.st_dev == made.st_dev, now.st_ino == made.st_ino, now.st_mode & 0o7777 == 0o600,
              Darwin.listen(fd, 8) == 0 else {
            end()
            throw Outcome.place
        }
    }

    // Serves one connection at a time, each from its first byte to its last, until `end()`. A request must arrive
    // whole within `reading` seconds and its reply is written within `writing` seconds; a client that is slow,
    // wrong or another user is closed unanswered. `handle` gives the reply, or nil for none. (`peer` is the user
    // the other side must be: this one, except in tests.)
    func accept(reading: TimeInterval = 2, writing: TimeInterval = 5, peer: uid_t? = nil,
                now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, _ handle: (String) -> [String]?) {
        state.lock()
        accepting = true
        state.unlock()
        defer { finished.signal() }
        while true {
            state.lock()
            let stopped = stopped, listener = listener
            state.unlock()
            if stopped || listener < 0 { return }
            guard waits(listener, POLLIN, until: now() + 0.2, now: now) != nil else { continue }
            let client = Darwin.accept(listener, nil, nil)
            guard client >= 0 else { continue }
            prepared(client)
            if unblocked(client), sameUser(client, peer ?? owner), let bytes = readAll(client, limit: 4097, until: now() + reading, now: now),
               let line = requestLine(bytes), let reply = handle(line) {
                _ = writeAll(client, Array((reply.joined(separator: "\n") + "\n").utf8), until: now() + writing, now: now)
            }
            close(client)
        }
    }

    // Stops accepting, removes the socket if it is still the one that was bound, and releases the lock last.
    // A second call does nothing.
    func end() {
        state.lock()
        let again = ended, busy = accepting, entry = entry, bound = listener
        ended = true
        stopped = true
        accepting = false
        self.entry = nil
        listener = -1
        state.unlock()
        if again { return }
        // The accepting thread must be off the descriptor before it is closed and its number can be reused.
        if busy { _ = finished.wait(timeout: .now() + 1) }
        // Through the pinned folder: the entry that is removed is in the folder that was checked.
        if let entry, let now = socketEntry(), now.st_mode & S_IFMT == S_IFSOCK, now.st_dev == entry.device,
           now.st_ino == entry.inode {
            unlinkat(pinned, "serve.sock", 0)
        }
        if bound >= 0 { close(bound) }
        close(pinned)
        close(lockFile)
    }
}

// The `send` side: one command to the kept session. Its reply lines, or the outcome that says why there are none.
// It creates nothing: without a folder or a listener the answer is NO_SESSION.
func sendKept(_ line: String, parent: String, owner: uid_t = getuid(), peer: uid_t? = nil,
              until deadline: TimeInterval, now: () -> TimeInterval) -> [String] {
    guard commandLine(line) else { return [Outcome.arguments.rawValue] }
    let none = [Outcome.noSession.rawValue], cut = [Outcome.incomplete.rawValue]
    guard let folder = try? keptFolder(parent: parent, create: false, owner: owner) else { return none }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return none }
    defer { close(fd) }
    prepared(fd)
    var address = socketAddress(folder + "/serve.sock")
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0, sameUser(fd, peer ?? owner) else { return none }
    guard unblocked(fd), writeAll(fd, Array((line + "\n").utf8), until: deadline, now: now), shutdown(fd, SHUT_WR) == 0,
          let bytes = readAll(fd, limit: 8 << 20, until: deadline, now: now),
          let text = String(bytes: bytes, encoding: .utf8) else { return cut }
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    return doneLine(lines.last).complete ? lines : lines + cut
}

// `send` itself: the command comes from standard input, so no address or typed text is in the process list.
func send(from input: Int32, parent: String, owner: uid_t = getuid(), within limit: TimeInterval = 40,
          now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> [String] {
    let deadline = now() + limit
    guard let bytes = readAll(input, limit: 4097, until: deadline, now: now), let line = typedLine(bytes)
    else { return [Outcome.arguments.rawValue] }
    return sendKept(line, parent: parent, owner: owner, until: deadline, now: now)
}
