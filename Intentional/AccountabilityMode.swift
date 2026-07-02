import Foundation

/// Account-level accountability mode (spec 2026-06-30,
/// docs/superpowers/specs/2026-06-30-accountability-modes-design.md).
/// unset (nil) = the user must choose on the Accountability page before Strict
/// Mode is available. The mode is THE key for every strict-gated loosening:
///   .solo    — loosening waits behind a visible 24h countdown
///   .partner — loosening needs the partner's code (existing flows)
enum AccountabilityMode: String {
    case solo, partner

    private static let key = "accountabilityMode"          // local mirror
    private static let migratedKey = "accountabilityModeMigratedV1"

    static func current(defaults: UserDefaults = .standard) -> AccountabilityMode? {
        defaults.string(forKey: key).flatMap(AccountabilityMode.init)
    }

    static func set(_ mode: AccountabilityMode?, defaults: UserDefaults = .standard) {
        if let mode { defaults.set(mode.rawValue, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }

    /// D8 one-shot migration. Deliberately requires LIVE values (call after the
    /// partner-status sync resolves): confirmed partner → .partner; strict ON
    /// without a partner (the lockout-trap state) → .solo, which un-traps by
    /// design; neither → stays unset (the user picks on the page).
    /// Idempotent via the receipt key; re-callable until it stamps.
    static func migrateIfNeeded(partnerConfirmed: Bool, strictOn: Bool,
                                defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        if partnerConfirmed { set(.partner, defaults: defaults) }
        else if strictOn { set(.solo, defaults: defaults) }
        defaults.set(true, forKey: migratedKey)
    }
}
