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

/// Static facts about one connected display. Real enumeration
/// (`CGGetActiveDisplayList` etc.) lives in `DisplayManager`
/// (`Dimit/Display/DisplayManager.swift`); this stays a plain, mockable
/// struct so `Renderer` and `Applier` can be tested without touching
/// hardware.
struct DisplayInfo: Equatable, Identifiable, Sendable {
    var id: CGDirectDisplayID
    var uuid: String
    var name: String
    var isBuiltin: Bool
    var isAppleDisplay: Bool
    var supportsDDC: Bool
    var hardwareIdentity: BacklightDisplayIdentity?

    init(
        id: CGDirectDisplayID,
        uuid: String,
        name: String,
        isBuiltin: Bool = false,
        isAppleDisplay: Bool = false,
        supportsDDC: Bool = false,
        hardwareIdentity: BacklightDisplayIdentity? = nil
    ) {
        self.id = id
        self.uuid = uuid
        self.name = name
        self.isBuiltin = isBuiltin
        self.isAppleDisplay = isAppleDisplay
        self.supportsDDC = supportsDDC
        self.hardwareIdentity = hardwareIdentity
    }
}

/// What `GammaController` should apply to one display. `dim` is the
/// software-brightness multiplier and is always within
/// `[Config.gammaDimFloor, 1.0]` — the C3 overlay carries brightness below
/// the floor, not gamma.
struct GammaSpec: Equatable {
    var multiplier: WarmthCurve.RGB
    var dim: Double
}

/// The full set of instructions for one display. `nil` fields mean "leave
/// this alone" so `Applier` can diff against the last-applied command and
/// only touch what changed.
struct DisplayCommand: Equatable {
    var displayID: CGDirectDisplayID
    /// `nil` means "restore to the original table" (OFF). `Applier` then
    /// leaves gamma alone until a non-nil spec arrives.
    var gamma: GammaSpec?
    /// 0 = no overlay window needed. Nonzero only below
    /// `Config.gammaDimFloor`, where a black overlay carries the rest of
    /// the dimming (CLAUDE.md §3.5). The overlay is always black: a
    /// red-tinted "Fallback mode" variant existed from C3 until
    /// 2026-09-10, when the owner removed the mode as too confusing.
    var overlayAlpha: Double
    /// Intent, not a guarantee: the real pin/verify/retry state machine is
    /// `PWMSafeCoordinator`. `nil` = leave hardware brightness alone.
    var hardwareBrightness: Double?
}
