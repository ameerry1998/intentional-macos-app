import Cocoa
import SwiftUI

/// Borderless NSWindow that can still become key/main. Plain borderless windows
/// return `canBecomeKey == false`, which would prevent the commit-screen TextField
/// from ever receiving keyboard focus (the user could see it but not type into it).
/// Non-skippability is unaffected: this only controls focusability, not dismissal.
final class KeyableBorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Non-skippable, full-screen "planless gate" — the app's first real teeth.
///
/// Shown after ~1 hour of active laptop use with NO focus declared all day
/// (no session, no scheduled block, nothing). It does NOT block websites — it is
/// a forced *choice* screen: declare a focus, or take a timed real break (after
/// which the gate re-asks). Mirrors `FocusOverlayWindowController`'s multi-screen
/// non-skippable window setup (`.borderless`, `.screenSaver` level, all-spaces).
///
/// NON-SKIPPABLE: no close button, Esc does nothing. It stays until the user
/// picks one of the two buttons.
class PlanlessGateOverlayController {

    weak var appDelegate: AppDelegate?
    private var overlayWindows: [NSWindow] = []
    /// Strong ref so the controller can mutate the view model after a cap-hit
    /// (`showNoReprievesLeft()`) while the overlay stays up.
    private var viewModel: PlanlessGateViewModel?

    /// "Plan my day →" tapped.
    var onPlanMyDay: (() -> Void)?
    /// "Take a real break" tapped.
    var onTakeRealBreak: (() -> Void)?

    /// Group C commit mode flag. When true (planOnTheFly — the DEFAULT), the
    /// overlay ALWAYS renders the "What's the next hour for?" chip picker + a
    /// primary Start + the "I'll plan later" reprieve, even with zero chips (the
    /// chip row falls back to just "No goal"). When false (legacy planAhead), it
    /// renders the "Plan my day / Snooze" pair. This is explicit and NOT inferred
    /// from chip-emptiness — a planOnTheFly user with no weekly goals must still
    /// get the commit screen (and its reprieve), not the legacy one. Set BEFORE
    /// calling show().
    var commitMode: Bool = false

    /// Group C commit mode chips. One chip per this-week Weekly Goal. May be empty
    /// even in commit mode (then the chip row shows only "No goal"). Set BEFORE
    /// calling show().
    var commitChips: [(id: UUID, title: String)] = []
    /// Commit fired: (goalId, goalTitle, durationMinutes, saveAsGoal). goalId nil =
    /// "no goal" (freeform path). saveAsGoal only meaningful on the freeform path.
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?,
                    _ durationMinutes: Int, _ saveAsGoal: Bool) -> Void)?

    /// "I'll plan later" tapped — grants a 30-min reprieve (max 3/day).
    var onPlanLater: (() -> Void)?
    /// Reprieves remaining today, shown in the "I'll plan later (N× left)" label.
    /// Set by the caller before `show()`.
    var reprievesLeftToday: Int = 0

    init(appDelegate: AppDelegate?) {
        self.appDelegate = appDelegate
    }

    func show() {
        dismiss()

        let viewModel = PlanlessGateViewModel()
        viewModel.onPlanMyDay = { [weak self] in self?.onPlanMyDay?() }
        viewModel.onTakeRealBreak = { [weak self] in self?.onTakeRealBreak?() }
        viewModel.commitMode = commitMode
        viewModel.commitChips = commitChips
        viewModel.onCommit = { [weak self] id, title, mins, save in
            self?.onCommit?(id, title, mins, save)
        }
        viewModel.reprievesLeftToday = reprievesLeftToday
        viewModel.onPlanLater = { [weak self] in self?.onPlanLater?() }
        self.viewModel = viewModel

        for (index, screen) in NSScreen.screens.enumerated() {
            let view = PlanlessGateView(viewModel: viewModel)
            let hostingView = NSHostingView(rootView: view)
            let screenFrame = screen.frame
            hostingView.frame = screenFrame

            // Keyable borderless window — the commit screen hosts a TextField, so
            // the window MUST be able to become key for the field to receive
            // keyboard focus. Still non-skippable: borderless, no close button, and
            // we deliberately do NOT route Esc to anything that dismisses the gate.
            let window = KeyableBorderlessWindow(
                contentRect: screenFrame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.contentView = hostingView
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.level = .screenSaver
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.setFrame(screenFrame, display: true)
            window.makeKeyAndOrderFront(nil)
            overlayWindows.append(window)
            appDelegate?.postLog("🚧 PlanlessGate window shown (screen \(index))")
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismiss() {
        for window in overlayWindows { window.close() }
        overlayWindows.removeAll()
    }

    /// Called when "I'll plan later" was tapped but the daily cap is already
    /// spent. Keeps the wall up and surfaces a brief "no reprieves left today"
    /// note instead of dismissing.
    func showNoReprievesLeft() {
        viewModel?.reprievesLeftToday = 0
        viewModel?.noReprievesMessageVisible = true
    }

    var isShowing: Bool { !overlayWindows.isEmpty }
}

// MARK: - View Model

class PlanlessGateViewModel: ObservableObject {
    var onPlanMyDay: (() -> Void)?
    var onTakeRealBreak: (() -> Void)?
    var onPlanLater: (() -> Void)?

    /// Group C commit mode (set by the controller before show()). True =
    /// planOnTheFly → always render commitContent (chip picker + Start + reprieve),
    /// even with zero chips. False = legacy planAhead → render legacyContent.
    @Published var commitMode: Bool = false

    /// Group C commit mode chips (set by the controller before show()).
    var commitChips: [(id: UUID, title: String)] = []
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?,
                    _ durationMinutes: Int, _ saveAsGoal: Bool) -> Void)?
    /// nil = "No goal" pseudo-chip selected (the default).
    @Published var selectedChipIndex: Int? = nil

    // Group B reprieve state.
    @Published var reprievesLeftToday: Int = 0
    @Published var noReprievesMessageVisible: Bool = false
}

// MARK: - SwiftUI View

struct PlanlessGateView: View {
    @ObservedObject var viewModel: PlanlessGateViewModel

    @State private var typedObjective: String = ""
    @State private var saveAsGoal: Bool = false
    @State private var durationMinutes: Int = {
        let stored = UserDefaults.standard.integer(forKey: "committedHourDurationMinutes")
        return stored == 0 ? 60 : stored
    }()
    private let durationOptions = [15, 30, 60]

    private let cardBg = Color(red: 0.06, green: 0.06, blue: 0.08)
    private let textPrimary = Color(white: 0.95)
    private let textSecondary = Color(white: 0.55)
    private let accentStart = Color(red: 0.910, green: 0.455, blue: 0.380)  // #E87461 coral
    private let accentEnd = Color(red: 0.941, green: 0.690, blue: 0.376)    // #F0B060 gold

    var body: some View {
        ZStack {
            // Full-screen glassmorphic blur + dark tint.
            ZStack {
                VisualEffectBlur(material: .fullScreenUI, blendingMode: .behindWindow)
                Color.black.opacity(0.82)
            }
            .ignoresSafeArea()

            VStack {
                Spacer()

                Group {
                    if viewModel.commitMode {
                        commitContent
                    } else {
                        legacyContent
                    }
                }
                .padding(40)
                .frame(maxWidth: 460)
                .background(
                    ZStack {
                        VisualEffectBlur(material: .hudWindow, blendingMode: .withinWindow)
                        cardBg.opacity(0.7)
                    }
                )
                .cornerRadius(20)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.6), radius: 40, x: 0, y: 12)

                Spacer()
            }
        }
    }

    @ViewBuilder private var legacyContent: some View {
        VStack(spacing: 0) {
            Text("PLAN YOUR DAY")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.5)
                .foregroundColor(accentStart.opacity(0.9))
                .padding(.bottom, 18)

            Text("You haven't planned today.")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(textPrimary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 10)

            Text("Pick what you're working on. Until you plan most of your day, your web browsers stay locked — everything else works.")
                .font(.system(size: 15))
                .foregroundColor(textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(maxWidth: 380)
                .padding(.bottom, 30)

            Button(action: { viewModel.onPlanMyDay?() }) {
                Text("Plan my day →")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(colors: [accentStart, accentEnd],
                                       startPoint: .leading, endPoint: .trailing)
                    )
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 320)
            .padding(.bottom, 12)

            Button(action: { viewModel.onTakeRealBreak?() }) {
                Text("Snooze (browsers stay locked)")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.05))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 320)

            Button(action: { viewModel.onPlanLater?() }) {
                Text("I'll plan later (\(viewModel.reprievesLeftToday)× left today)")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 320)
            .padding(.top, 8)
            .disabled(viewModel.reprievesLeftToday <= 0)
            .opacity(viewModel.reprievesLeftToday <= 0 ? 0.4 : 1.0)

            if viewModel.noReprievesMessageVisible {
                Text("No reprieves left today — pick something to work on.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(accentStart.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .padding(.top, 10)
            }
        }
    }

    @ViewBuilder private var commitContent: some View {
        VStack(spacing: 0) {
            Text("COMMIT TO AN HOUR")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.5)
                .foregroundColor(accentStart.opacity(0.9))
                .padding(.bottom, 18)

            Text("What's the next hour for?")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(textPrimary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 22)

            // Chip row OR empty state. When this week has no goals (D4) we drop the
            // chip row entirely and make the freeform field the primary path.
            if viewModel.commitChips.isEmpty {
                Text("No goals set for this week — just tell me what you're working on.")
                    .font(.system(size: 14))
                    .foregroundColor(textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                    .padding(.bottom, 16)
            } else {
                FlowChips(
                    titles: ["No goal"] + viewModel.commitChips.map { $0.title },
                    selectedIndex: chipSelectionBinding,
                    accent: accentStart
                )
                .padding(.bottom, 18)
            }

            // Freeform objective: when no goal chip is selected, the text becomes the
            // session intention (period.intention) so AI scoring runs against it.
            TextField("What are you working on?", text: $typedObjective)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundColor(textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(textSecondary.opacity(0.25), lineWidth: 1)
                )
                .cornerRadius(10)
                .frame(maxWidth: 320)
                .padding(.bottom, 12)

            // D5: opt-in "save as a goal for this week". Only relevant on the freeform
            // path (no chip selected); hidden when a goal chip is chosen.
            if viewModel.selectedChipIndex == nil {
                Toggle(isOn: $saveAsGoal) {
                    Text("Save as a goal for this week")
                        .font(.system(size: 13))
                        .foregroundColor(textSecondary)
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: 320, alignment: .leading)
                .padding(.bottom, 16)
            }

            // D7: duration picker (15 / 30 / 60). Remembered across sessions.
            // Extracted into `durationPicker` to keep commitContent's VStack under
            // SwiftUI's 10-child @ViewBuilder ceiling.
            durationPicker
                .padding(.bottom, 18)

            Button(action: {
                UserDefaults.standard.set(durationMinutes, forKey: "committedHourDurationMinutes")
                if let idx = viewModel.selectedChipIndex {
                    let chip = viewModel.commitChips[idx]
                    viewModel.onCommit?(chip.id, chip.title, durationMinutes, false)
                } else {
                    let t = typedObjective.trimmingCharacters(in: .whitespacesAndNewlines)
                    viewModel.onCommit?(nil, t.isEmpty ? nil : t, durationMinutes, saveAsGoal)
                }
            }) {
                Text(startLabel)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(colors: [accentStart, accentEnd],
                                       startPoint: .leading, endPoint: .trailing)
                    )
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 320)

            Text("\(durationMinutes) minutes. Your browsers unlock for this goal until it's up.")
                .font(.system(size: 12))
                .foregroundColor(textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .padding(.top, 14)

            // Secondary action: the spec-mandated "I'll plan later" reprieve
            // (D10/D15). Grants a 30-min reprieve (max 3/day); disabled + dimmed
            // at the daily cap. Mirrors the legacyContent reprieve button exactly.
            Button(action: { viewModel.onPlanLater?() }) {
                Text("I'll plan later (\(viewModel.reprievesLeftToday)× left today)")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 320)
            .padding(.top, 8)
            .disabled(viewModel.reprievesLeftToday <= 0)
            .opacity(viewModel.reprievesLeftToday <= 0 ? 0.4 : 1.0)

            if viewModel.noReprievesMessageVisible {
                Text("No reprieves left today — pick something to work on.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(accentStart.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .padding(.top, 10)
            }
        }
    }

    /// 15 / 30 / 60 pill row. Extracted from commitContent to keep that VStack
    /// under SwiftUI's 10-child @ViewBuilder ceiling.
    @ViewBuilder private var durationPicker: some View {
        HStack(spacing: 10) {
            ForEach(durationOptions, id: \.self) { mins in
                Button(action: { durationMinutes = mins }) {
                    Text("\(mins) min")
                        .font(.system(size: 13, weight: durationMinutes == mins ? .semibold : .medium))
                        .foregroundColor(durationMinutes == mins ? .white : textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            Group {
                                if durationMinutes == mins {
                                    LinearGradient(colors: [accentStart, accentStart.opacity(0.85)],
                                                   startPoint: .leading, endPoint: .trailing)
                                } else {
                                    Color.white.opacity(0.06)
                                }
                            }
                        )
                        .cornerRadius(20)
                        .overlay(
                            RoundedRectangle(cornerRadius: 20)
                                .stroke(durationMinutes == mins ? Color.clear : Color.white.opacity(0.14), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 320)
    }

    /// Maps the view-model's optional selectedChipIndex (nil = "No goal", at UI
    /// index 0) to a non-optional UI index for the chip row binding.
    private var chipSelectionBinding: Binding<Int> {
        Binding(
            get: { (viewModel.selectedChipIndex.map { $0 + 1 }) ?? 0 },
            set: { uiIndex in
                viewModel.selectedChipIndex = uiIndex == 0 ? nil : uiIndex - 1
            }
        )
    }

    private var startLabel: String {
        if let idx = viewModel.selectedChipIndex {
            return "Start: \(viewModel.commitChips[idx].title) →"
        }
        return "Start the hour →"
    }
}

// MARK: - Chip row

/// A simple wrapping chip selector. Single-select; index 0 is always present
/// (the caller seeds a "No goal" chip there). Kept dependency-free (no external
/// flow-layout package) since the chip count is small (this-week Weekly Goals).
private struct FlowChips: View {
    let titles: [String]
    @Binding var selectedIndex: Int
    let accent: Color

    private let textPrimary = Color(white: 0.95)
    private let textSecondary = Color(white: 0.55)

    var body: some View {
        // Rows of up to 3 chips so long goal titles don't overflow the 460-wide card.
        let rows = stride(from: 0, to: titles.count, by: 3).map {
            Array($0..<min($0 + 3, titles.count))
        }
        VStack(spacing: 10) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    ForEach(row, id: \.self) { i in
                        chip(at: i)
                    }
                }
            }
        }
        .frame(maxWidth: 380)
    }

    @ViewBuilder private func chip(at i: Int) -> some View {
        let isSelected = i == selectedIndex
        Button(action: { selectedIndex = i }) {
            Text(titles[i])
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .white : textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    Group {
                        if isSelected {
                            LinearGradient(colors: [accent, accent.opacity(0.85)],
                                           startPoint: .leading, endPoint: .trailing)
                        } else {
                            Color.white.opacity(0.06)
                        }
                    }
                )
                .cornerRadius(20)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(isSelected ? Color.clear : Color.white.opacity(0.14), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}
