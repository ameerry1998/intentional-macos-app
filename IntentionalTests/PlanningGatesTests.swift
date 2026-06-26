// IntentionalTests/PlanningGatesTests.swift
//
// Standalone test for PlanningGates (two-bool daily/hourly model + migration)
// and PlanlessGateComposition (which wall fires). Compiled via:
//
//   swiftc -o /tmp/planning-gates-tests \
//     Intentional/PlanningMode.swift \
//     IntentionalTests/PlanningGatesTests.swift \
//     && /tmp/planning-gates-tests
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
struct PlanningGatesTests {
    static func main() {
        print("PlanningGates — migration")

        test("legacy planningMode=off → (false,false)") {
            let d = freshDefaults("pg.off"); d.set("off", forKey: "planningMode")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), false)
        }
        test("legacy planningMode=planAhead → daily only") {
            let d = freshDefaults("pg.ahead"); d.set("planAhead", forKey: "planningMode")
            eq(PlanningGates.dailyEnabled(defaults: d), true)
            eq(PlanningGates.hourlyEnabled(defaults: d), false)
        }
        test("legacy planningMode=planOnTheFly → hourly only") {
            let d = freshDefaults("pg.fly"); d.set("planOnTheFly", forKey: "planningMode")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), true)
        }
        test("no planningMode, no legacy bool → default posture hourly only") {
            let d = freshDefaults("pg.default")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), true)
        }
        test("no planningMode, legacy bool=false → both off") {
            let d = freshDefaults("pg.legacyfalse"); d.set(false, forKey: "forceMorningPlanningEnabled")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), false)
        }
        test("no planningMode, legacy bool=true → hourly only") {
            let d = freshDefaults("pg.legacytrue"); d.set(true, forKey: "forceMorningPlanningEnabled")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), true)
        }
        test("unknown planningMode value falls through to legacy-bool path") {
            // Garbage mode + no legacy bool → safe default posture (hourly).
            let d = freshDefaults("pg.garbage"); d.set("nonsense", forKey: "planningMode")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), true)
        }
        test("setters persist + survive re-read (migration runs once)") {
            let d = freshDefaults("pg.set"); d.set("off", forKey: "planningMode")
            PlanningGates.setDaily(true, defaults: d)
            PlanningGates.setHourly(true, defaults: d)
            eq(PlanningGates.dailyEnabled(defaults: d), true)
            eq(PlanningGates.hourlyEnabled(defaults: d), true, "migration must not re-seed over user edits")
        }

        print("PlanningGates — loosening")
        test("disabling an enabled gate is loosening; enabling is not") {
            eq(PlanningGates.isLoosening(oldDaily: true, oldHourly: true, newDaily: false, newHourly: true), true)
            eq(PlanningGates.isLoosening(oldDaily: false, oldHourly: true, newDaily: true, newHourly: true), false)
            eq(PlanningGates.isLoosening(oldDaily: true, oldHourly: true, newDaily: true, newHourly: false), true)
        }

        print("PlanlessGateComposition — precedence")
        test("daily wins while unplanned; hourly fills once planned; both-off = none") {
            eq(PlanlessGateComposition.decide(dailyEnabled: true, hourlyEnabled: true,
                                              dailyPlanUnsatisfied: true, hourlyGuardsPass: true), .daily)
            eq(PlanlessGateComposition.decide(dailyEnabled: true, hourlyEnabled: true,
                                              dailyPlanUnsatisfied: false, hourlyGuardsPass: true), .hourly)
            eq(PlanlessGateComposition.decide(dailyEnabled: false, hourlyEnabled: true,
                                              dailyPlanUnsatisfied: true, hourlyGuardsPass: true), .hourly)
            eq(PlanlessGateComposition.decide(dailyEnabled: true, hourlyEnabled: false,
                                              dailyPlanUnsatisfied: false, hourlyGuardsPass: true), .none)
            eq(PlanlessGateComposition.decide(dailyEnabled: false, hourlyEnabled: false,
                                              dailyPlanUnsatisfied: true, hourlyGuardsPass: true), .none)
            // hourly enabled but its guards fail (in-session / bedtime / reprieve) → none.
            eq(PlanlessGateComposition.decide(dailyEnabled: false, hourlyEnabled: true,
                                              dailyPlanUnsatisfied: false, hourlyGuardsPass: false), .none)
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
