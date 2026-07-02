// IntentionalTests/AccountabilityModeTests.swift
//
// Standalone test for AccountabilityMode (solo/partner/unset enum + local
// mirror + D8 one-shot migration). Compiled via:
//
//   swiftc -o /tmp/accountability-mode-tests \
//     Intentional/AccountabilityMode.swift \
//     IntentionalTests/AccountabilityModeTests.swift \
//     && /tmp/accountability-mode-tests
import Foundation

var passed = 0, failed = 0
func eq<T: Equatable>(_ a: T, _ b: T, _ m: String = "", line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  FAIL (line \(line)): expected \(b), got \(a). \(m)") }
}
func test(_ n: String, _ b: () -> Void) { print("  ▸ \(n)"); b() }

func freshDefaults(_ name: String) -> UserDefaults {
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

@main
struct AccountabilityModeTests {
    static func main() {
        print("AccountabilityMode — round trip")

        test("fresh defaults → current is nil (unset)") {
            let d = freshDefaults("am.fresh")
            eq(AccountabilityMode.current(defaults: d), nil)
        }
        test("set(.solo) → current == .solo") {
            let d = freshDefaults("am.solo")
            AccountabilityMode.set(.solo, defaults: d)
            eq(AccountabilityMode.current(defaults: d), .solo)
        }
        test("set(.partner) → current == .partner") {
            let d = freshDefaults("am.partner")
            AccountabilityMode.set(.partner, defaults: d)
            eq(AccountabilityMode.current(defaults: d), .partner)
        }
        test("set(nil) clears back to unset") {
            let d = freshDefaults("am.clear")
            AccountabilityMode.set(.partner, defaults: d)
            AccountabilityMode.set(nil, defaults: d)
            eq(AccountabilityMode.current(defaults: d), nil)
        }
        test("garbage raw value in defaults reads as unset") {
            let d = freshDefaults("am.garbage")
            d.set("nonsense", forKey: "accountabilityMode")
            eq(AccountabilityMode.current(defaults: d), nil)
        }

        print("AccountabilityMode — D8 migration truth table")

        test("confirmed partner (strict off) → .partner") {
            let d = freshDefaults("am.mig.partner")
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: true, strictOn: false, defaults: d)
            eq(AccountabilityMode.current(defaults: d), .partner)
        }
        test("confirmed partner wins even with strict on") {
            let d = freshDefaults("am.mig.partnerstrict")
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: true, strictOn: true, defaults: d)
            eq(AccountabilityMode.current(defaults: d), .partner)
        }
        test("strict on without partner → .solo (the un-trap)") {
            let d = freshDefaults("am.mig.solo")
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: false, strictOn: true, defaults: d)
            eq(AccountabilityMode.current(defaults: d), .solo)
        }
        test("neither → stays unset (user picks on the page)") {
            let d = freshDefaults("am.mig.unset")
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: false, strictOn: false, defaults: d)
            eq(AccountabilityMode.current(defaults: d), nil)
        }

        print("AccountabilityMode — migration stamps once")

        test("second call with different args changes nothing (partner branch)") {
            let d = freshDefaults("am.stamp.partner")
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: true, strictOn: false, defaults: d)
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: false, strictOn: true, defaults: d)
            eq(AccountabilityMode.current(defaults: d), .partner,
               "re-running migration must not overwrite the stamped result")
        }
        test("second call with different args changes nothing (unset branch)") {
            let d = freshDefaults("am.stamp.unset")
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: false, strictOn: false, defaults: d)
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: true, strictOn: true, defaults: d)
            eq(AccountabilityMode.current(defaults: d), nil,
               "stamped-unset must stay unset even if later args would migrate")
        }

        print("AccountabilityMode — user edit survives migration")

        test("user edit AFTER migration is not clobbered by a re-run") {
            let d = freshDefaults("am.useredit")
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: false, strictOn: true, defaults: d)
            eq(AccountabilityMode.current(defaults: d), .solo)
            AccountabilityMode.set(.partner, defaults: d)          // user flips on the page
            AccountabilityMode.migrateIfNeeded(partnerConfirmed: false, strictOn: true, defaults: d)
            eq(AccountabilityMode.current(defaults: d), .partner,
               "user's explicit choice must survive migration re-calls")
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
