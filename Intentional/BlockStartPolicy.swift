import Foundation

/// Coach-Period-Plan (Slice C, 2026-06-17) — block-time start behavior.
///
/// When a LOCALLY-scheduled work block's time arrives, we used to hard
/// auto-start an enforced focus session. The product direction (ask-to-start,
/// with a strict hook — see `docs/superpowers/specs/2026-06-17-coach-period-plan-design.md`
/// §"Mac — block-time behavior") is: prompt the user *unless* they're already
/// active at the computer.
///
/// `BlockStartPolicy` is the seam that decides which it is, so a future "strict"
/// mode can escalate to hard auto-start without reworking the call site.
///
/// SCOPE: this only governs locally-scheduled **work-block** starts
/// (`ScheduleManager.onBlockChanged` → `.focus`). It does NOT touch bedtime
/// (separate lock-loop path) or cross-device / manual / puck activations
/// (those reach `FocusModeController.activate` directly, not through this seam).
enum BlockStartDecision: Equatable {
    /// Start the enforced session immediately (the legacy behavior).
    case autoStart
    /// Show the ask-to-start prompt ("Start / Snooze 15 / Skip"). Don't enforce yet.
    case prompt
    /// Don't start and don't prompt (not produced by the gentle policy; the
    /// call site still handles it defensively).
    case skip
}

/// Inputs a policy may consider when deciding how a scheduled block should
/// start. Kept as a small struct so future conditions (strict mode, consecutive
/// skips, deadline imminence) can be threaded through without changing the
/// `decide` signature again.
struct BlockStartContext {
    /// The block whose time just arrived.
    let block: ScheduleManager.FocusBlock
    /// Whether the user is actively using the computer *right now* (recent
    /// keyboard / mouse / trackpad input). Read fresh at decision time.
    let isUserActive: Bool
}

/// The decision seam. Implementations are pure (no side effects) — the call
/// site performs the actual activate / prompt / skip.
protocol BlockStartPolicy {
    func decide(_ context: BlockStartContext) -> BlockStartDecision
}

/// v1 default. If the user is already at the computer when the block fires,
/// auto-start (they're here, they planned this, no need to interrupt with a
/// modal). Otherwise prompt, so we never silently engage enforcement on an
/// empty desk / a user who walked away.
struct GentleBlockStartPolicy: BlockStartPolicy {
    func decide(_ context: BlockStartContext) -> BlockStartDecision {
        return context.isUserActive ? .autoStart : .prompt
    }
}

/// STUB for a later "strict" mode. NOT wired in v1.
///
/// Always hard auto-starts today. The future conditions that will *select* this
/// policy (rather than change its behavior) are documented here so the plumbing
/// is obvious when they land:
///   - account-level strict-mode is on, OR
///   - the user has skipped N consecutive scheduled blocks (anti-avoidance), OR
///   - a Weekly Goal's deadline is imminent and the user is behind target.
///
/// When those land, `activeBlockStartPolicy(...)` returns this instead of the
/// gentle policy under the matching conditions — the call site stays unchanged.
struct StrictBlockStartPolicy: BlockStartPolicy {
    func decide(_ context: BlockStartContext) -> BlockStartDecision {
        return .autoStart
    }
}

/// D6 (planOnTheFly, 2026-06-22). When the user has chosen "plan on the fly",
/// a scheduled block's arrival must NEVER hard auto-start — even if they're
/// active at the computer. The session *is* the commitment, so starting one is
/// always a deliberate act. This policy unconditionally prompts; the call site
/// shows the ask-to-start affordance instead of engaging enforcement.
struct AlwaysPromptBlockStartPolicy: BlockStartPolicy {
    func decide(_ context: BlockStartContext) -> BlockStartDecision {
        return .prompt
    }
}

/// The one place that returns the active policy. v1 always returns the gentle
/// policy; swapping in the strict policy under future conditions is a one-line
/// change here. `context` is passed so the *selection* itself can later depend
/// on the block / strict flags without touching call sites.
func activeBlockStartPolicy(for context: BlockStartContext) -> BlockStartPolicy {
    // D6 (2026-06-22; C1 two-gate model, 2026-06-26): when the hourly "commit by
    // the hour" gate is on, a scheduled block must ask-to-start, never hard
    // auto-start — the focus session is the user's commitment, so it's always
    // opt-in. Reads PlanningGates (the source of truth) rather than the retired
    // 3-state PlanningMode, whose legacy key no longer has a writer. Otherwise
    // fall back to the gentle policy (auto-start when active, prompt when away).
    if PlanningGates.hourlyEnabled {
        return AlwaysPromptBlockStartPolicy()
    }
    return GentleBlockStartPolicy()
}
