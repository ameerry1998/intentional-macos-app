import Cocoa
import SwiftUI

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

    /// "Plan my day →" tapped.
    var onPlanMyDay: (() -> Void)?
    /// "Take a real break" tapped.
    var onTakeRealBreak: (() -> Void)?

    init(appDelegate: AppDelegate?) {
        self.appDelegate = appDelegate
    }

    func show() {
        dismiss()

        let viewModel = PlanlessGateViewModel()
        viewModel.onPlanMyDay = { [weak self] in self?.onPlanMyDay?() }
        viewModel.onTakeRealBreak = { [weak self] in self?.onTakeRealBreak?() }

        for (index, screen) in NSScreen.screens.enumerated() {
            let view = PlanlessGateView(viewModel: viewModel)
            let hostingView = NSHostingView(rootView: view)
            let screenFrame = screen.frame
            hostingView.frame = screenFrame

            // Plain NSWindow (not Keyable) — there is no text input here and we
            // deliberately do NOT route Esc to anything: the gate is non-skippable.
            let window = NSWindow(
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

    var isShowing: Bool { !overlayWindows.isEmpty }
}

// MARK: - View Model

class PlanlessGateViewModel: ObservableObject {
    var onPlanMyDay: (() -> Void)?
    var onTakeRealBreak: (() -> Void)?
}

// MARK: - SwiftUI View

struct PlanlessGateView: View {
    @ObservedObject var viewModel: PlanlessGateViewModel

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
}
