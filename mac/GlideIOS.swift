import AppKit
import XPC

// `glide-ios`: the simulator behind `PhoneScreen`. It uses what Xcode's own tools use to read a simulator's
// accessibility and to send it touches and keys, inside this process, so no window opens and nothing on the Mac moves.
// These interfaces are private to Apple and undocumented; how they are called follows Meta's idb (MIT licence).

@objc private protocol SimContext {
    @objc(sharedServiceContextForDeveloperDir:error:) static func shared(_ path: String, _ error: NSErrorPointer) -> AnyObject?
    @objc(defaultDeviceSetWithError:) func devices(_ error: NSErrorPointer) -> AnyObject?
}
@objc private protocol SimSet { @objc var devices: [AnyObject] { get } }
@objc private protocol SimDevice {
    @objc(UDID) var udid: NSUUID { get }
    @objc var name: String { get }
    @objc var state: UInt64 { get }
    @objc(lookup:error:) func lookup(_ service: String, _ error: NSErrorPointer) -> mach_port_t
    @objc var io: AnyObject? { get }
    @objc(sendAccessibilityRequestAsync:completionQueue:completionHandler:)
    func ask(_ request: AnyObject, _ queue: DispatchQueue, _ answer: @escaping (AnyObject?) -> Void)
}
@objc private protocol SimPorts { @objc var ioPorts: [AnyObject] { get } }
@objc private protocol SimPort { @objc var descriptor: AnyObject? { get } }
@objc private protocol SimScreen {
    @objc var screenProperties: AnyObject? { get }
    @objc(registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:)
    func watch(_ id: NSUUID, _ queue: DispatchQueue, _ drew: @escaping @convention(block) () -> Void,
               _ surfaces: @escaping @convention(block) (AnyObject?, AnyObject?) -> Void, _ properties: @escaping @convention(block) (AnyObject?) -> Void)
}
@objc private protocol SimScreenProperties { @objc var uiOrientation: UInt32 { get } }
@objc private protocol Question {
    @objc var parameters: NSDictionary? { get set }
    @objc var translation: AnyObject? { get set }
    @objc var requestType: UInt64 { get }
    @objc var attributeType: UInt64 { get }
    @objc(copyWithZone:) func copied(_ zone: UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>
}
@objc private protocol Answer { @objc var translationResponse: AnyObject? { get } }
@objc private protocol Attributes {
    @objc(accessibilityMultipleAttributes:) func told(_ names: [String]) -> AnyObject?
    @objc(accessibilityAttributeValue:) func value(_ name: String) -> AnyObject?
    @objc(accessibilityAttributeValue:forParameter:) func value(_ name: String, _ parameter: [String: Any]) -> AnyObject?
}
@objc private protocol Translator {
    @objc(sharedInstance) static func shared() -> AnyObject
    @objc var supportsDelegateTokens: Bool { get set }
    @objc var bridgeTokenDelegate: AnyObject? { get set }
    @objc(frontmostApplicationWithDisplayId:bridgeDelegateToken:) func front(_ display: UInt32, _ token: String) -> AnyObject?
    @objc(objectAtPoint:displayId:bridgeDelegateToken:) func object(at spot: CGPoint, _ display: UInt32, _ token: String) -> AnyObject?
    @objc(translationApplicationObjectForPid:) func application(_ pid: Int32) -> AnyObject?
    @objc(macPlatformElementFromTranslation:) func element(_ object: AnyObject) -> AnyObject?
}
@objc private protocol Translation {
    @objc var bridgeDelegateToken: String? { get set }
    @objc var pid: Int32 { get }
    @objc var objectID: UInt64 { get }
}
@objc private protocol Translated { @objc var translation: AnyObject? { get } }

private let token = "glide"

private func partName(_ translation: AnyObject) -> String {
    let translation = unsafeBitCast(translation, to: Translation.self)
    return "\(translation.pid)/\(translation.objectID)"
}

private func loadedClass(_ name: String) throws -> AnyObject {
    guard let found = NSClassFromString(name) else { throw Outcome.noSimulators }
    return found as AnyObject
}

// Hands the translator's questions to the simulator and waits for each answer.
private final class Questions: NSObject {
    let device: SimDevice
    var unanswered = false
    var asked = [AnyObject]()   // The questions, as the translator put them.
    private typealias Sent = (answer: Asked<AnyObject>, done: DispatchSemaphore)
    private var ahead = [String: Sent]()

    init(_ device: SimDevice) { self.device = device }

    @objc(accessibilityTranslationDelegateBridgeCallbackWithToken:) func callback(_ token: String) -> Any {
        let ask: @convention(block) (AnyObject) -> AnyObject? = { [self] request in
            let empty = (NSClassFromString("AXPTranslatorResponse") as? NSObject.Type)?
                .perform(NSSelectorFromString("emptyResponse"))?.takeUnretainedValue()
            guard !unanswered else { return empty }
            asked.append(request)
            let (answer, done) = ahead.removeValue(forKey: Self.name(request)) ?? send(request)
            guard done.wait(timeout: .now() + 3) == .success, let value = answer.value else {
                unanswered = true
                return empty
            }
            return value
        }
        return ask
    }
    // Two questions with the same name have the same answer: what is asked, and about which element.
    private static func name(_ request: AnyObject) -> String {
        let question = unsafeBitCast(request, to: Question.self)
        return "\(question.requestType) \(question.attributeType) \(question.translation.map(partName) ?? "") \(question.parameters?.description ?? "")"
    }

    private func send(_ request: AnyObject) -> Sent {
        let answer = Asked<AnyObject>(), done = DispatchSemaphore(value: 0)
        device.ask(request, .global()) { answer.value = $0; done.signal() }
        return (answer, done)
    }

    // The translator puts one question after the other. Copies of `question` about these elements are sent already, and
    // when it comes to them their answers are on the way.
    func sendAhead(_ question: AnyObject, about elements: [AnyObject]) {
        for element in elements {
            let copy = unsafeBitCast(question, to: Question.self).copied(nil).takeRetainedValue()
            unsafeBitCast(copy, to: Question.self).translation = element
            ahead[Self.name(copy)] = send(copy)
        }
    }

    // Answers of an earlier reading are not used.
    func forget() { ahead = [:] }

    @objc(accessibilityTranslationConvertPlatformFrameToSystem:withToken:) func frame(_ frame: CGRect, _ token: String) -> CGRect { frame }
    @objc(accessibilityTranslationRootParentWithToken:) func parent(_ token: String) -> AnyObject? { nil }
}

private func privateFolder() throws -> String {
    try keptFolder(parent: NSHomeDirectory() + "/Library/Application Support", create: true)
}

// Runs a tool of Xcode's and gives what it printed.
@discardableResult private func simctl(_ arguments: [String], failing: Outcome = .incomplete) throws -> Data {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["simctl"] + arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw failing }
    return data
}

final class Simulator: PhoneScreen {
    private let device: SimDevice
    private let udid: String
    private let questions: Questions
    private let translator: Translator
    private var connecting: (made: Asked<Result<xpc_connection_t, Error>>, done: DispatchGroup)?
    private var elements = [String: NSObject]()
    private var known = [String: Part]()     // Of this reading, so that a page's empty space is asked about once.
    private var everything: AnyObject?      // The question for all of an element, and the one for a spot.
    private var spot: AnyObject?
    private var displays = [SimScreen]()
    private let drew = Asked<TimeInterval>()
    private static let service = "com.apple.coredevice.feature.remote.hid.digitizer"

    init(_ udid: String) throws {
        for path in ["/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
                     "/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation"] {
            guard dlopen(path, RTLD_NOW) != nil else { throw Outcome.noSimulators }
        }
        let xcode = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
            ?? "/Applications/Xcode.app/Contents/Developer"
        guard let context = unsafeBitCast(try loadedClass("SimServiceContext"), to: SimContext.Type.self).shared(xcode, nil),
              let set = unsafeBitCast(context, to: SimContext.self).devices(nil),
              let found = unsafeBitCast(set, to: SimSet.self).devices.first(where: {
                  unsafeBitCast($0, to: SimDevice.self).udid.uuidString == udid
              }) else { throw Outcome.notFound }
        device = unsafeBitCast(found, to: SimDevice.self)
        guard device.state == 3 else { throw Outcome.notBooted }
        self.udid = udid
        questions = Questions(device)
        translator = unsafeBitCast(unsafeBitCast(try loadedClass("AXPTranslator"), to: Translator.Type.self).shared(), to: Translator.self)
        translator.supportsDelegateTokens = true
        translator.bridgeTokenDelegate = questions
        let ports = device.io.map { unsafeBitCast($0, to: SimPorts.self).ioPorts } ?? []
        displays = ports.compactMap { unsafeBitCast($0, to: SimPort.self).descriptor }
            .filter { $0.responds(to: NSSelectorFromString("screenProperties")) }.map { unsafeBitCast($0, to: SimScreen.self) }
        for display in displays {
            display.watch(NSUUID(), DispatchQueue(label: "glide.display"), { [drew] in
                drew.lock.withLock { drew.value = ProcessInfo.processInfo.systemUptime }
            }, { _, _ in }, { _ in })
        }
    }

    // MARK: Reading

    private func element(_ object: AnyObject) -> NSObject? {
        unsafeBitCast(object, to: Translation.self).bridgeDelegateToken = token
        return translator.element(object) as? NSObject
    }

    private static let names = ["AXRole", "AXSubrole", "AXDescription", "AXValue", "AXIdentifier", "AXEnabled", "AXSelected", "AXFocused",
                                "AXFrame", "AXActivationPoint", "AXChildren"]

    // One question for all of it.
    private func part(_ element: NSObject, holding: ((NSObject) -> Void)? = nil) -> Part? {
        guard let object = unsafeBitCast(element, to: Translated.self).translation else { return nil }
        let translation = unsafeBitCast(object, to: Translation.self)
        translation.bridgeDelegateToken = token
        let key = partName(object)
        if let part = known[key] { return part }
        questions.asked = []
        let told = unsafeBitCast(element, to: Attributes.self).told(Self.names) as? [String: Any] ?? [:]
        // It may put a question of its own about the role beside the one for all.
        everything = everything ?? questions.asked.first { unsafeBitCast($0, to: Question.self).parameters?["attributes"] != nil }
        func text(_ name: String) -> String {
            let value = told[name]
            return value as? String ?? (value as? NSAttributedString)?.string ?? (value as? NSNumber)?.stringValue ?? ""
        }
        func flag(_ name: String) -> Bool { (told[name] as? NSNumber)?.boolValue ?? false }
        let children = told["AXChildren"] as? [NSObject] ?? [], secure = text("AXSubrole") == "AXSecureTextField"
        elements[key] = element
        var part = Part(key: key, pid: translation.pid, role: text("AXRole"), subrole: text("AXSubrole"), label: text("AXDescription"),
                        value: secure ? "" : text("AXValue"), id: text("AXIdentifier"),
                        enabled: flag("AXEnabled"), selected: flag("AXSelected"), focused: flag("AXFocused"),
                        frame: (told["AXFrame"] as? NSValue)?.rectValue ?? .zero, spot: (told["AXActivationPoint"] as? NSValue)?.pointValue,
                        leaf: children.isEmpty)
        // Written as dots, one for each.
        if secure { part.held = text("AXValue").filter { $0 == "•" }.count }
        let frame = part.frame      // One that is no place at all would not fit a number later.
        if ![frame.minX, frame.minY, frame.width, frame.height].allSatisfy({ abs($0) < 1_000_000 }) { part.frame = .zero }
        if part.spot == .zero { part.spot = nil }    // None told.
        known[key] = part
        if let holding {
            sendAhead(children)
            children.reversed().forEach(holding)
        }
        return part
    }

    private func sendAhead(_ elements: [NSObject]) {
        guard let everything else { return }
        var seen = Set<String>()
        questions.sendAhead(everything, about: elements.compactMap { unsafeBitCast($0, to: Translated.self).translation }
            .filter { known[partName($0)] == nil && seen.insert(partName($0)).inserted })
    }

    private func answered<T>(_ work: () throws -> T) throws -> T {
        questions.unanswered = false
        let result = try work()
        guard !questions.unanswered else { throw Outcome.incomplete }
        return result
    }

    func parts() throws -> [Part] {
        try answered {
            guard let front = translator.front(0, token), let root = element(front) else { throw Outcome.incomplete }
            var all = [Part](), waiting = [root], seen = Set<String>()
            if elements.count > 5000 { elements = [:] }     // A quick look does not find again all that is known.
            known = [:]
            questions.forget()
            while let next = waiting.popLast() {
                guard all.count < 2000 else { throw Outcome.incomplete }
                guard let part = part(next, holding: { waiting.append($0) }), seen.insert(part.key).inserted else { continue }
                all.append(part)
            }
            return all
        }
    }

    // The translator puts the first question there is; the others are copies of it, sent without waiting for each other.
    func parts(at spots: [CGPoint]) throws -> [Part?] {
        try answered {
            questions.forget()
            if spot == nil {
                questions.asked = []
                _ = translator.object(at: .zero, 0, token)
                spot = questions.asked.first { unsafeBitCast($0, to: Question.self).parameters?["point"] is NSValue }
            }
            guard let spot, let given = unsafeBitCast(spot, to: Question.self).parameters as? [String: Any] else { throw Outcome.incomplete }
            let answers = Asked<[Int: AnyObject]>(), group = DispatchGroup()
            answers.value = [:]
            for (place, point) in spots.enumerated() {
                let copy = unsafeBitCast(spot, to: Question.self).copied(nil).takeRetainedValue()
                unsafeBitCast(copy, to: Question.self).parameters = given.merging(["point": NSValue(point: point)]) { $1 } as NSDictionary
                group.enter()
                device.ask(copy, .global()) { answer in
                    answers.lock.withLock { answers.value?[place] = answer }
                    group.leave()
                }
            }
            guard group.wait(timeout: .now() + 3) == .success else { throw Outcome.incomplete }
            let all = answers.lock.withLock { answers.value ?? [:] }
            guard all.count == spots.count else { throw Outcome.incomplete }
            let there = spots.indices.map { unsafeBitCast(all[$0]!, to: Answer.self).translationResponse.flatMap(element) }
            sendAhead(there.compactMap { $0 })
            return there.map { $0.flatMap { part($0) } }
        }
    }

    func part(at spot: CGPoint) throws -> Part? {
        known = [:]
        return try parts(at: [spot])[0]
    }

    // A page is one element that names no children, but it answers what VoiceOver asks to find the next one.
    func page(of pid: Int32) throws -> [Part]? {
        try answered {
            questions.forget()
            guard let object = translator.application(pid), let root = element(object),
                  let tops = unsafeBitCast(root, to: Attributes.self).value("AXChildren") as? [NSObject] else { return nil }
            var shown: [NSObject]?
            for top in tops where part(top)?.hollow == true {
                let every: [String: Any] = ["AXSearchKey": "AXAnyTypeSearchKey", "AXDirection": "AXDirectionNext", "AXResultsLimit": 500,
                                            "AXVisibleOnly": true, "AXImmediateDescendantsOnly": false]
                guard let found = unsafeBitCast(top, to: Attributes.self).value("AXUIElementsForSearchPredicate", every) as? [NSObject] else { return nil }
                shown = (shown ?? []) + found
            }
            guard let shown, shown.count < 500 else { return nil }
            sendAhead(shown)
            return shown.compactMap { part($0) }.filter(\.leaf)
        }
    }

    func again(_ part: Part) throws -> Part? {
        guard let element = elements[part.key] else { return nil }
        known[part.key] = nil
        questions.forget()
        return try answered { self.part(element) }
    }

    func turn() throws -> Turn {
        // 0 stands for a screen that is not lit. Two that are, or one turned another way, and it would be a guess where a
        // touch lands.
        let turns = displays.compactMap(\.screenProperties).map { unsafeBitCast($0, to: SimScreenProperties.self).uiOrientation }.filter { $0 != 0 }
        guard turns.count == 1, let turn = [1: Turn.portrait, 2: .upsideDown, 3: .left, 4: .right][turns[0]] else { throw Outcome.ambiguous }
        return turn
    }

    func drawn() -> TimeInterval? { drew.lock.withLock { drew.value } }

    // MARK: Touches and keys

    private typealias FromPort = @convention(c) (mach_port_t, UInt64, UInt64) -> Unmanaged<AnyObject>?
    private typealias FromEndpoint = @convention(c) (xpc_object_t) -> Unmanaged<AnyObject>?
    private typealias Enable = @convention(c) (xpc_connection_t) -> Void

    // Connecting takes a while, and the screen can be read meanwhile.
    func ready() {
        guard connecting == nil else { return }
        let made = Asked<Result<xpc_connection_t, Error>>(), done = DispatchGroup()
        connecting = (made, done)
        DispatchQueue.global().async(group: done) { made.value = Result { try self.connect() } }
    }

    private func connected() throws -> xpc_connection_t {
        ready()
        connecting?.done.wait()
        guard let made = connecting?.made.value else { throw Outcome.incomplete }
        return try made.get()
    }

    private func connect() throws -> xpc_connection_t {
        let here = dlopen(nil, RTLD_NOW)
        guard let port = dlsym(here, "xpc_endpoint_create_mach_port_4sim"),
              let endpoint = dlsym(here, "xpc_connection_create_from_endpoint"),
              let enable = dlsym(here, "xpc_connection_enable_sim2host_4sim") else { throw Outcome.noSimulators }
        let found = device.lookup(Self.service, nil)
        guard found != 0, let end = unsafeBitCast(port, to: FromPort.self)(found, 0, 0)?.takeRetainedValue() as? xpc_object_t,
              let made = unsafeBitCast(endpoint, to: FromEndpoint.self)(end)?.takeRetainedValue() as? xpc_connection_t
        else { throw Outcome.noSimulators }
        unsafeBitCast(enable, to: Enable.self)(made)
        xpc_connection_set_event_handler(made) { _ in }
        xpc_connection_resume(made)
        // The port is there even when nobody answers behind it, so a key that does nothing is sent and waited for.
        let done = DispatchSemaphore(value: 0), alive = Asked<Bool>()
        xpc_connection_send_message_with_reply(made, message("IndigoKeyboardButtonEvent", ["usageCode": 0, "state": 2], barrier: true),
                                               .global()) { reply in
            alive.value = xpc_get_type(reply) == XPC_TYPE_DICTIONARY
            done.signal()
        }
        guard done.wait(timeout: .now() + 6) == .success, alive.value == true else {
            xpc_connection_cancel(made)
            throw Outcome.incomplete
        }
        Thread.sleep(forTimeInterval: 0.2)
        return made
    }

    private func message(_ type: String, _ payload: [String: UInt64], spot: CGPoint? = nil, barrier: Bool = false) -> xpc_object_t {
        let fields = xpc_dictionary_create(nil, nil, 0), whole = xpc_dictionary_create(nil, nil, 0)
        for (name, value) in payload { xpc_dictionary_set_uint64(fields, name, value) }
        if let spot {
            let point = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_double(point, "x", spot.x)
            xpc_dictionary_set_double(point, "y", spot.y)
            xpc_dictionary_set_value(fields, "pointOne", point)
        }
        xpc_dictionary_set_string(whole, "messageType", type)
        xpc_dictionary_set_string(whole, "featureIdentifier", Self.service)
        xpc_dictionary_set_bool(whole, "isBarrier", barrier)
        xpc_dictionary_set_value(whole, "payload", fields)
        return whole
    }

    func touch(_ spot: CGPoint, _ contact: Contact) throws {
        xpc_connection_send_message(try connected(), message("IndigoDigitizerEvent", ["eventType": contact.rawValue, "edge": 0, "target": 0], spot: spot))
    }

    func press(usage: UInt64, shift: Bool) throws {
        let connection = try connected()
        func send(_ code: UInt64, _ state: UInt64) {
            xpc_connection_send_message(connection, message("IndigoKeyboardButtonEvent", ["usageCode": code, "state": state]))
        }
        if shift { send(225, 1) }
        send(usage, 1)
        Thread.sleep(forTimeInterval: 0.01)
        send(usage, 2)
        if shift { send(225, 2) }
        Thread.sleep(forTimeInterval: 0.012)
    }

    func set(_ text: String, in part: Part) throws {
        guard let element = elements[part.key] else { throw Outcome.stale }
        let setter = NSSelectorFromString("setAccessibilityValue:")
        guard element.responds(to: setter) else { throw Outcome.notEditable }
        try answered { _ = element.perform(setter, with: text) }
    }

    func home() throws {
        let connection = try connected()
        for state in [1, 2] as [UInt64] {
            xpc_connection_send_message(connection, message("IndigoButtonEvent", ["usagePage": 12, "usageCode": 0x40, "state": state]))
            Thread.sleep(forTimeInterval: 0.06)
        }
    }

    // MARK: Xcode's own tool

    func open(_ target: String) throws { try simctl([target.contains(":") ? "openurl" : "launch", udid, target], failing: .notFound) }

    // One file per simulator, replaced by the next, in the folder only this user can open; as many pixels wide as the screen has points.
    func picture() throws -> String {
        let path = try privateFolder() + "/ios-\(udid).png"
        guard let app = try parts().first, app.role == "AXApplication", (1...20_000).contains(app.frame.width),
              (1...20_000).contains(app.frame.height) else { throw Outcome.incomplete }
        let size = app.frame.size
        try? FileManager.default.removeItem(atPath: path)
        try simctl(["io", udid, "screenshot", "--type=png", path])
        guard chmod(path, 0o600) == 0 else { throw Outcome.place }
        guard let image = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path))),
              let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: small) else { throw Outcome.incomplete }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: CGRect(origin: .zero, size: size))
        context.flushGraphics()
        guard let data = small.representation(using: .png, properties: [:]) else { throw Outcome.incomplete }
        try data.write(to: URL(fileURLWithPath: path))
        return "\(small.pixelsWide) \(small.pixelsHigh) \(path)"
    }
}

@main
enum GlideIOS {
    static func devices() throws {
        let data = try simctl(["list", "devices", "available", "-j"])
        let runtimes = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["devices"] as? [String: [[String: Any]]] ?? [:]
        for (runtime, devices) in runtimes.sorted(by: { $0.key < $1.key }) {
            for device in devices {
                print(device["udid"] as? String ?? "", device["state"] as? String ?? "",
                      runtime.components(separatedBy: ".").last ?? "", quoted(device["name"] as? String ?? ""))
            }
        }
    }

    static func main() {
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        signal(SIGALRM) { _ in _exit(3) }
        alarm(25)
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            guard arguments.count == 1 else { throw Outcome.arguments }
            if arguments[0] == "devices" { return try devices() }
            guard let udid = UUID(uuidString: arguments[0])?.uuidString else { throw Outcome.arguments }
            // One at a time on a simulator: two operators would act on each other's screens.
            let lock = Darwin.open(try privateFolder() + "/ios-\(udid).lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard lock >= 0 else { throw Outcome.place }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Outcome.running }
            let phone = Phone(try Simulator(udid), now: { ProcessInfo.processInfo.systemUptime },
                              pause: { Thread.sleep(forTimeInterval: $0) })
            while let line = readLine() {
                alarm(120)
                let (lines, ok) = phone.run(line)
                print(lines.joined(separator: "\n"))
                fflush(stdout)
                // What follows was meant for the screen the failed command would have led to.
                if !ok { exit(2) }
                alarm(600)
            }
        } catch {
            print((error as? Outcome ?? .incomplete).rawValue)
            exit(2)
        }
    }
}
