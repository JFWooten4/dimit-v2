import ColorSync
import CoreGraphics
import Foundation

struct BacklightDisplayIdentity: Equatable, Sendable {
    let vendor: UInt32
    let product: UInt32
    let serial: UInt32

    init(vendor: UInt32, product: UInt32, serial: UInt32) {
        self.vendor = vendor
        self.product = product
        self.serial = serial
    }

    init?(edid: Data) {
        let bytes = Array(edid.prefix(128))
        guard bytes.count == 128, bytes.prefix(8).elementsEqual([0, 255, 255, 255, 255, 255, 255, 0]),
              bytes.reduce(UInt8(0), &+) == 0
        else { return nil }
        self.init(edidIdentityBytes: Array(bytes[8..<16]))
    }

    init?(edidUUID: UUID) {
        // This framebuffer property encodes EDID manufacturer, product,
        // and serial in the first eight bytes (EDID offsets 8 through 15).
        var bytes = edidUUID.uuid
        self.init(edidIdentityBytes: withUnsafeBytes(of: &bytes) { Array($0.prefix(8)) })
    }

    private init?(edidIdentityBytes bytes: [UInt8]) {
        vendor = (UInt32(bytes[0]) << 8) | UInt32(bytes[1])
        product = UInt32(bytes[2]) | (UInt32(bytes[3]) << 8)
        serial = (0..<4).reduce(0) { $0 | (UInt32(bytes[4 + $1]) << ($1 * 8)) }
        guard vendor > 0, product > 0, serial != 0, serial != UInt32.max else { return nil }
    }

    init(_ id: CGDirectDisplayID) {
        self.init(vendor: CGDisplayVendorNumber(id), product: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
    }
}

/// Changes synchronously at the CoreGraphics callback boundary, including
/// while the main actor is waiting for the debounced display list refresh.
final class BacklightTopology: @unchecked Sendable {
    private let lock = NSLock()
    private var isConfiguring = false
    private var isAvailable = true
    private var generation: UInt64 = 0
    private var reconfiguringDisplays: Set<CGDirectDisplayID> = []
    private var connectionRevisions: [CGDirectDisplayID: UInt64] = [:]

    func update(displayID: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags) {
        lock.lock()
        defer { lock.unlock() }
        // Begin is delivered per online display. The first non-begin
        // notification marks a completed Core Graphics configuration.
        isConfiguring = flags.contains(.beginConfigurationFlag)
        generation &+= 1
        if isConfiguring {
            reconfiguringDisplays.insert(displayID)
        } else {
            reconfiguringDisplays.remove(displayID)
            if !flags.intersection([.addFlag, .removeFlag, .enabledFlag, .disabledFlag]).isEmpty {
                connectionRevisions[displayID] = generation
            }
        }
    }

    func connectionRevision(for displayID: CGDirectDisplayID) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        guard isAvailable, !isConfiguring, !reconfiguringDisplays.contains(displayID) else { return nil }
        return connectionRevisions[displayID, default: 0]
    }

    func disable() {
        lock.lock()
        defer { lock.unlock() }
        isAvailable = false
    }

    func snapshot() -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return isAvailable && !isConfiguring ? generation : nil
    }
}

final class BacklightHardware: Sendable {
    enum Method: Hashable, Sendable {
        case native
        case ddcStandby
    }

    struct Qualification: Equatable, Sendable {
        let method: Method
        let displayID: CGDirectDisplayID
        let uuid: String
        let topology: UInt64
        let registryID: UInt64?
    }

    private let native = DisplayServicesHardware()
    private let topology: BacklightTopology

    init(topology: BacklightTopology) {
        self.topology = topology
    }

    /// The qualification is scoped to a live configuration. A successful
    /// brightness or power query alone cannot prove that the panel goes dark
    /// or that it remains reachable while dark.
    func qualification(for display: DisplayInfo, method: Method) -> Qualification? {
        guard let generation = topology.snapshot(),
              let id = liveID(for: display), id == display.id,
              CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0
        else { return nil }
        let registryID: UInt64?
        switch method {
        case .native:
            guard native.supportsHardwareBrightness(id) else { return nil }
            // Native brightness already targets the verified Quartz display
            // directly. An EDID serial is needed to recognize a reconnect,
            // not to address the current physical connection.
            guard topology.connectionRevision(for: id) != nil else { return nil }
            registryID = nil
        case .ddcStandby:
            guard CGDisplayIsBuiltin(id) == 0, let endpoint = endpoint(for: id) else { return nil }
            registryID = endpoint.registryID
        }
        guard topology.snapshot() == generation else { return nil }
        return Qualification(method: method, displayID: id, uuid: display.uuid,
                             topology: generation, registryID: registryID)
    }

    func prepare(_ display: DisplayInfo, approved: Qualification) -> BacklightPreparation {
        guard qualification(for: display, method: approved.method) == approved else { return .unsupported }
        let identity = display.isBuiltin ? nil : BacklightDisplayIdentity(display.id)
        guard let registryID = approved.registryID else {
            guard let connection = topology.connectionRevision(for: display.id),
                  let original = native.get(display), original.isFinite, (0...1).contains(original),
                  topology.snapshot() == approved.topology
            else { return .unsupported }
            guard original > 0 else { return .alreadyOff }
            let reconnectIdentity = identity.flatMap { identity in
                guard let online = Self.onlineDisplays(),
                      Self.uniqueMatch(identity, in: online.map(BacklightDisplayIdentity.init))
                else { return nil as BacklightDisplayIdentity? }
                return identity
            }
            return .ready(BacklightTarget(
                turnOff: { [self] in
                    guard qualification(for: display, method: approved.method) == approved,
                          native.get(display) == original,
                          topology.snapshot() == approved.topology
                    else { return .unchanged }
                    guard native.set(display, 0) == .ok, native.get(display) == 0 else { return .unverified }
                    return .off
                },
                restore: { [self] in
                    guard let id = nativeRestoreID(for: display, connection: connection, identity: reconnectIdentity)
                    else { return false }
                    var current = display
                    current.id = id
                    if let value = native.get(current), value > 0 { return true }
                    guard nativeRestoreID(for: display, connection: connection, identity: reconnectIdentity) == id,
                          native.set(current, original) == .ok
                    else { return false }
                    return native.get(current).map { $0 > 0 } ?? false
                }
            ))
        }

        guard let identity, let endpoint = endpoint(for: display.id), endpoint.registryID == registryID,
              let power = DDCLink.readVCP(service: endpoint.service, code: DDCLink.powerVCP)
        else { return .unsupported }
        switch power.current {
        case 0x01: break
        case 0x02...0x04: return .alreadyOff
        default: return .unsupported
        }

        return .ready(BacklightTarget(
            turnOff: { [self] in
                // Use standby only. Full power-off can remove the DDC receiver.
                guard DDCLink.readVCP(service: endpoint.service, code: DDCLink.powerVCP)?.current == 0x01 else {
                    return .unchanged
                }
                var issued = false
                _ = DDCLink.writeVCP(service: endpoint.service, code: DDCLink.powerVCP, value: 0x02, stillCurrent: {
                    issued = qualification(for: display, method: approved.method) == approved &&
                        topology.snapshot() == approved.topology
                    return issued
                })
                guard issued else { return .unchanged }
                guard let reading = DDCLink.readVCP(service: endpoint.service, code: DDCLink.powerVCP) else {
                    return .unverified
                }
                // A monitor may continue reporting ON until its standby
                // transition finishes. Keep the restore owed after any write.
                return reading.current == 0x02 ? .off : .unverified
            },
            restore: { [self] in
                guard let id = liveID(for: display, identity: identity),
                      let current = self.endpoint(for: id)
                else { return false }
                if DDCLink.readVCP(service: current.service, code: DDCLink.powerVCP)?.current == 0x01 {
                    return true
                }
                guard DDCLink.writeVCP(service: current.service, code: DDCLink.powerVCP, value: 0x01, stillCurrent: {
                    liveID(for: display, identity: identity) == id &&
                        self.endpoint(for: id)?.registryID == current.registryID
                }) else { return false }
                return DDCLink.readVCP(service: current.service, code: DDCLink.powerVCP)?.current == 0x01
            }
        ))
    }

    private func nativeRestoreID(for display: DisplayInfo, connection: UInt64,
                                 identity: BacklightDisplayIdentity?) -> CGDirectDisplayID? {
        if let id = liveID(for: display), (CGDisplayIsBuiltin(id) != 0) == display.isBuiltin {
            if display.isBuiltin { return id }
            if id == display.id, topology.connectionRevision(for: id) == connection { return id }
        }
        guard let identity else { return nil }
        return liveID(for: display, identity: identity)
    }

    private func endpoint(for id: CGDirectDisplayID) -> DDCLink.PowerEndpoint? {
        let identity = BacklightDisplayIdentity(id)
        guard let online = Self.onlineDisplays(),
              Self.uniqueMatch(identity, in: online.map(BacklightDisplayIdentity.init)),
              online.contains(id)
        else { return nil }
        return DDCLink.powerEndpoint(matching: identity)
    }

    static func uniqueMatch(_ identity: BacklightDisplayIdentity, in candidates: [BacklightDisplayIdentity]) -> Bool {
        identity.vendor > 0 && identity.product > 0 &&
            identity.serial != 0 && identity.serial != UInt32.max &&
            candidates.filter { $0 == identity }.count == 1
    }

    private func liveID(for display: DisplayInfo, identity: BacklightDisplayIdentity? = nil) -> CGDirectDisplayID? {
        guard let generation = topology.snapshot(), let online = Self.onlineDisplays() else { return nil }
        if let identity {
            let matches = online.filter { CGDisplayIsBuiltin($0) == 0 && BacklightDisplayIdentity($0) == identity }
            return matches.count == 1 && topology.snapshot() == generation ? matches.first : nil
        }
        let matches = online.filter { id in
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return false }
            return CFUUIDCreateString(nil, uuid) as String == display.uuid
        }
        return matches.count == 1 && topology.snapshot() == generation ? matches.first : nil
    }

    private static func onlineDisplays() -> [CGDirectDisplayID]? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success, count <= displays.count else { return nil }
        return Array(displays.prefix(Int(count)))
    }
}
