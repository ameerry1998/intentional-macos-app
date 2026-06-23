// SafetySetMigration.swift
//
// FIX D (June 2026) — one-shot seed of the developer-tool "safety set" into the
// unified `rules` table as ✅ allowed app rules, via RuleStore.
//
// WHY: the hardcoded `FocusMonitor.alwaysAllowedBundleIds` floor is being
// deleted (FIX D2). The user chose "fully editable, no hidden floor." To keep
// terminals / IDEs / password managers from becoming scorable-and-blockable for
// fresh accounts, we seed them ONCE as ✅ rules — which then render + edit in the
// Rules tab "✅ Always allowed" accordion like any other allow rule.
//
// MUST run on FIRST launch for fresh installs too (seed unconditionally once,
// receipt-gated): a new user has no rules.json, so without this seed they'd get
// no safety set at all once D2 lands.
//
// Idempotent + duplicate-safe:
//   - Receipt: migration_safety_set_v1.json ({"completed_at": ...} → no-op forever).
//   - Each create skips bundle ids that already have ANY rule for that target
//     (collision set built from RuleStore.all()), and treats the server's
//     409-duplicate as a logged skip (don't fail the whole run on a race).

import Foundation

/// Pure planner — which dev-tool bundle ids still need a ✅ rule created.
/// (Mirrored verbatim in IntentionalTests/SafetySetSeedPlanShim.swift for the
/// standalone swiftc test.)
enum SafetySetSeedPlan {
    static func targetsToCreate(allBundleIds: [String], existingAllowedTargets: Set<String>) -> [String] {
        allBundleIds.filter { !existingAllowedTargets.contains($0) }
    }
}

@MainActor
final class SafetySetMigration {

    /// The developer-tool / infrastructure safety set. This list was the value
    /// of FocusMonitor.alwaysAllowedBundleIds before FIX D2 deleted it. iTerm
    /// (com.googlecode.iterm2) is included per the pinned contract.
    static let safetySetBundleIds: [String] = [
        // ── Terminals ──
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "io.alacritty",
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
        "com.panic.Prompt",
        "se.king.Prompt3",
        // ── IDEs & Code Editors ──
        "com.apple.dt.Xcode",
        "com.microsoft.VSCode",
        "com.vscodium",
        "com.sublimetext.4",
        "com.sublimetext.3",
        "com.jetbrains.intellij",
        "com.jetbrains.intellij.ce",
        "com.jetbrains.WebStorm",
        "com.jetbrains.pycharm",
        "com.jetbrains.pycharm.ce",
        "com.jetbrains.CLion",
        "com.jetbrains.goland",
        "com.jetbrains.rider",
        "com.jetbrains.rubymine",
        "com.jetbrains.PhpStorm",
        "com.jetbrains.fleet",
        "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed",
        "com.panic.Nova",
        "com.barebones.bbedit",
        "co.noteplan.NotePlan3",
        "md.obsidian",
        "com.github.atom",
        // ── Password Managers ──
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.lastpass.LastPass",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        // ── Spotlight & Launchers ──
        "com.apple.Spotlight",
        "com.runningwithcrayons.Alfred",
        "com.raycast.macos",
        // ── Notification Center / System Processes ──
        "com.apple.notificationcenterui",
        "com.apple.controlcenter",
        // ── VPN & Network Security ──
        "com.wireguard.macos",
        "net.tunnelblick.tunnelblick",
        "com.tailscale.ipn.macos",
        // ── Clipboard Managers ──
        "com.sindresorhus.Paste",
        "com.p5sys.jump-desktop-connect",
        // ── Window Management ──
        "com.knollsoft.Rectangle",
        "com.hegenberg.BetterTouchTool",
        "com.manytricks.Moom",
        "com.crowdcafe.windowmagnet",
        // ── Screenshot & Recording ──
        "com.apple.Screenshot",
        "cc.ffitch.shottr",
        "com.cleanshot.CleanShot-X",
        "com.getdropzone.Dropzone5",
        // ── Virtualization & Containers ──
        "com.docker.docker",
        "com.docker.Docker",
        "com.utmapp.UTM",
        "com.parallels.desktop.console",
        "com.vmware.fusion",
        // ── Database Tools ──
        "com.tinyapp.TablePlus",
        "eu.sequel-ace.sequel-ace",
        "com.apple.dt.Instruments",
        // ── API & Dev Tools ──
        "com.postmanlabs.mac",
        "com.insomnia.app",
        "com.charlesproxy.Charles",
        "com.proxyman.NSProxy",
        // ── Git GUI ──
        "com.git-tower.Tower3",
        "com.sublimemerge",
        "com.github.GitHubClient",
        "com.RowDaBoat.GitX",
        "abz.SourceTree",
        // ── Calendar, Contacts, Reminders ──
        "com.apple.iCal",
        "com.apple.AddressBook",
        "com.apple.reminders",
        "com.apple.Notes",
        // ── File Management & Archiving ──
        "com.apple.archiveutility",
        "com.apple.dt.FileMerge",
    ]

    private let settingsDir: URL
    private let ruleStore: RuleStore
    private let receiptURL: URL

    init(settingsDir: URL, ruleStore: RuleStore) {
        self.settingsDir = settingsDir
        self.ruleStore = ruleStore
        self.receiptURL = settingsDir.appendingPathComponent("migration_safety_set_v1.json")
    }

    var isCompleted: Bool {
        guard let data = try? Data(contentsOf: receiptURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["completed_at"] is String else { return false }
        return true
    }

    /// Seed the safety set as ✅ rules. No-op once the receipt is stamped.
    func run(log: @escaping (String) -> Void = { _ in }) async {
        if isCompleted {
            log("🛟 SafetySetMigration: receipt present, skipping")
            return
        }

        // Build the collision set from any rule already targeting these apps —
        // not just .allowed ones: if the user already made one 🚫/⏳, don't
        // stomp it with a ✅ (their explicit choice wins; create would 409 anyway).
        _ = await ruleStore.pull()
        let existing = Set(await ruleStore.all()
            .filter { $0.targetKind == .app }
            .map { $0.target })

        let toCreate = SafetySetSeedPlan.targetsToCreate(
            allBundleIds: Self.safetySetBundleIds, existingAllowedTargets: existing)

        log("🛟 SafetySetMigration: \(Self.safetySetBundleIds.count) in safety set, " +
            "\(existing.count) app rules already exist, \(toCreate.count) to create")

        var created = 0
        var skipped = 0
        for bid in toCreate {
            do {
                _ = try await ruleStore.create(
                    RuleCreatePayload(targetKind: .app, target: bid, treatment: .allowed))
                created += 1
            } catch BackendClient.RuleError.duplicate {
                skipped += 1
                log("🛟   ⤫ \(bid) already a rule (409) — existing rule wins")
            } catch {
                // A single network blip should not block the whole seed or the
                // receipt — but DON'T stamp the receipt if anything failed, so
                // the next launch retries the stragglers.
                log("🛟   ✗ create failed for \(bid): \(error.localizedDescription) — will retry next launch")
                return
            }
        }

        stampReceipt(created: created, skipped: skipped)
        log("🛟 SafetySetMigration: COMPLETE — \(created) created, \(skipped) skipped (already existed)")
    }

    private func stampReceipt(created: Int, skipped: Int) {
        let body: [String: Any] = [
            "completed_at": ISO8601DateFormatter().string(from: Date()),
            "version": 1,
            "created": created,
            "skipped": skipped,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        try? data.write(to: receiptURL, options: .atomic)
    }
}
