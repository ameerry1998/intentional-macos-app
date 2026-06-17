import SwiftUI

/// The conversational-coach "Plan it → chat" panel rendered in the pill's
/// `.coachChat` mode. A scrollable thread (coach left, user right), a typing
/// indicator while a reply is in flight, an inline "▶ Start: …" accent button
/// when the coach has proposed a concrete focus, and a composer at the bottom.
///
/// Observes `CoachChatData` directly so its @Published mutations (new message,
/// awaiting toggle, proposed focus) drive re-render. AppDelegate owns the
/// network turns + accept/close chains via the data's callbacks.
struct CoachChatView: View {
    @ObservedObject var chat: CoachChatData

    /// Flips the copy icon to a checkmark briefly after a successful copy.
    @State private var didCopy: Bool = false

    // Match the pill palette (kept in sync with DeepWorkTimerView).
    private let bgColor = Color(red: 0.09, green: 0.09, blue: 0.11)
    private let textPrimary = Color(red: 0.95, green: 0.95, blue: 0.95)
    private let textSecondary = Color(red: 0.70, green: 0.70, blue: 0.70)
    private let fieldBg = Color.white.opacity(0.07)
    private let fieldBorder = Color.white.opacity(0.12)
    private let coachBubbleBg = Color.white.opacity(0.06)
    private let focusedStart = Color(red: 0.910, green: 0.455, blue: 0.380)  // #E87461 coral
    private let focusedEnd = Color(red: 0.941, green: 0.690, blue: 0.376)    // #F0B060 gold
    private let distractedColor = Color(red: 0.95, green: 0.25, blue: 0.25)

    private var trimmedDraft: String {
        chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 10)

            ZStack {
                thread
                if chat.isShowingHistory {
                    historyList
                }
            }

            if let err = chat.errorText {
                Text(err)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(distractedColor)
                    .lineLimit(2)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
            }

            if let proposed = chat.proposed {
                proposedButton(proposed)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }

            if let plan = chat.proposedPlan {
                planSection(plan)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }

            if let rules = chat.proposedRules {
                rulesSection(rules)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }

            composer
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
        }
        .frame(width: 460, height: 420, alignment: .top)
        .background(bgColor)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(focusedStart.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: 4)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(LinearGradient(colors: [focusedStart, focusedEnd],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 7, height: 7)
            Text("YOUR COACH")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(focusedStart)
                .tracking(1.2)
            Spacer()

            // History — reopen a past saved chat. Lazily loads the list on tap.
            Button(action: {
                if chat.isShowingHistory {
                    chat.isShowingHistory = false
                } else {
                    chat.isShowingHistory = true
                    chat.onLoadHistory()
                }
            }) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(chat.isShowingHistory ? focusedStart : textSecondary)
            }
            .buttonStyle(.plain)
            .help("Recent chats")

            // Copy — put the whole conversation on the clipboard.
            Button(action: copyConversation) {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(didCopy ? focusedStart : textSecondary)
            }
            .buttonStyle(.plain)
            .disabled(chat.messages.isEmpty)
            .opacity(chat.messages.isEmpty ? 0.4 : 1.0)
            .help("Copy conversation")

            Button(action: { chat.onClose() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(textSecondary)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Copy

    /// Serialize the thread to plain text and write it to the pasteboard.
    private func copyConversation() {
        guard !chat.messages.isEmpty else { return }
        let text = chat.messages.map { turn -> String in
            let speaker = turn.role == "user" ? "You" : "Coach"
            return "\(speaker): \(turn.content)"
        }.joined(separator: "\n\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        withAnimation(.easeOut(duration: 0.15)) { didCopy = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation(.easeOut(duration: 0.2)) { didCopy = false }
        }
    }

    // MARK: - Thread

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(chat.messages.enumerated()), id: \.offset) { idx, turn in
                        bubble(turn)
                            .id(idx)
                    }
                    if chat.isAwaitingReply {
                        typingIndicator
                            .id("typing")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: chat.messages.count) { _ in
                scrollToBottom(proxy)
            }
            .onChange(of: chat.isAwaitingReply) { _ in
                scrollToBottom(proxy)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - History list (resume a past chat)

    private var historyList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("RECENT CHATS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(focusedStart)
                    .tracking(1.2)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)

            if chat.recentChats.isEmpty {
                Text("No saved chats yet.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(textSecondary)
                    .padding(.horizontal, 18)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(Array(chat.recentChats.enumerated()), id: \.offset) { _, summary in
                            Button(action: { chat.onResume(summary.id) }) {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "bubble.left.and.bubble.right")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(textSecondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(summary.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(textPrimary)
                                            .lineLimit(1)
                                        if !shortDate(summary.updatedAt).isEmpty {
                                            Text(shortDate(summary.updatedAt))
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(textSecondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(coachBubbleBg)
                                .cornerRadius(10)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(fieldBorder, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 6)
        .background(bgColor)
    }

    /// Render an ISO-8601 `updated_at` as a compact "Jun 16" / "Jun 16, 2025".
    /// Returns "" if it can't be parsed (we just hide the line then).
    private func shortDate(_ iso: String) -> String {
        guard !iso.isEmpty else { return "" }
        let parsers: [ISO8601DateFormatter] = {
            let withFrac = ISO8601DateFormatter()
            withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            return [withFrac, plain]
        }()
        for p in parsers {
            if let date = p.date(from: iso) {
                let out = DateFormatter()
                let cal = Calendar.current
                out.dateFormat = cal.isDate(date, equalTo: Date(), toGranularity: .year)
                    ? "MMM d" : "MMM d, yyyy"
                return out.string(from: date)
            }
        }
        return ""
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if chat.isAwaitingReply {
                proxy.scrollTo("typing", anchor: .bottom)
            } else if !chat.messages.isEmpty {
                proxy.scrollTo(chat.messages.count - 1, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func bubble(_ turn: BackendClient.CoachChatTurn) -> some View {
        let isUser = turn.role == "user"
        HStack {
            if isUser { Spacer(minLength: 40) }
            Text(turn.content)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(textPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    isUser
                    ? AnyView(LinearGradient(colors: [focusedStart, focusedEnd],
                                             startPoint: .leading, endPoint: .trailing)
                                .opacity(0.85))
                    : AnyView(coachBubbleBg)
                )
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(isUser ? Color.clear : fieldBorder, lineWidth: 1)
                )
            if !isUser { Spacer(minLength: 40) }
        }
    }

    private var typingIndicator: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { _ in
                Circle()
                    .fill(textSecondary)
                    .frame(width: 5, height: 5)
            }
            Spacer(minLength: 40)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    // MARK: - Proposed focus

    private func proposedButton(_ proposed: BackendClient.CoachProposedFocus) -> some View {
        Button(action: { chat.onAcceptProposed(proposed) }) {
            HStack(spacing: 8) {
                Text(proposedLabel(proposed))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: [focusedStart, focusedEnd],
                               startPoint: .leading, endPoint: .trailing)
            )
            .cornerRadius(10)
        }
        .buttonStyle(.plain)
        .disabled(chat.isAwaitingReply)
        .opacity(chat.isAwaitingReply ? 0.5 : 1.0)
    }

    private func proposedLabel(_ p: BackendClient.CoachProposedFocus) -> String {
        if p.targetMinutes > 0 {
            let hours = Double(p.targetMinutes) / 60.0
            let target: String
            if p.targetMinutes % 60 == 0 {
                target = "\(p.targetMinutes / 60)h"
            } else {
                target = String(format: "%.1fh", hours)
            }
            return "▶ Start: \(p.title) · target \(target)"
        }
        return "▶ Start: \(p.title)"
    }

    // MARK: - Proposed day plan
    //
    // Renders the whole-day plan as a stack of toggle-able session cards. The
    // checkbox toggles membership in `chat.selectedSessions`. "Add N sessions"
    // creates auto-starting scheduled blocks for the checked sessions only.
    // (Per-card EDIT of times is a follow-up — checkbox accept/reject for now.)

    private func planSection(_ plan: BackendClient.CoachProposedPlan) -> some View {
        Group {
            if plan.horizon == .multiDay {
                multiDayPlanSection(plan)
            } else {
                singleDayPlanSection(plan)
            }
        }
    }

    // MARK: single_day — the original compact day list (unchanged behavior).

    private func singleDayPlanSection(_ plan: BackendClient.CoachProposedPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("YOUR DAY")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(focusedStart)
                .tracking(1.2)

            VStack(spacing: 6) {
                ForEach(Array(plan.sessions.enumerated()), id: \.offset) { idx, _ in
                    sessionCard(index: idx)
                }
            }

            planFooter(plan)
        }
    }

    // MARK: multi_day — Weekly-Goal header card + day-grouped editable sessions.

    private func multiDayPlanSection(_ plan: BackendClient.CoachProposedPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let goal = plan.weeklyGoal {
                        weeklyGoalCard(goal)
                    }

                    // Group sessions by date, ordered by date then by start time.
                    let groups = dayGroups(plan)
                    ForEach(groups, id: \.0) { date, indices in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(dayHeader(date))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(focusedStart)
                                .tracking(1.0)
                            ForEach(indices, id: \.self) { idx in
                                sessionCard(index: idx)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 240)

            // Footer is PINNED below the scroll so the primary "Add N sessions to
            // my week" action is ALWAYS visible. It used to live inside the scroll,
            // buried under the tall weekly-goal card — users couldn't find it, so
            // the whole plan felt like a dead end after choosing the goal link.
            planFooter(plan)
        }
    }

    /// Date → session indices, sorted by date asc then by effective start time.
    private func dayGroups(_ plan: BackendClient.CoachProposedPlan) -> [(String, [Int])] {
        var byDate: [String: [Int]] = [:]
        for idx in plan.sessions.indices {
            let s = chat.effectiveSession(idx) ?? plan.sessions[idx]
            byDate[s.date, default: []].append(idx)
        }
        return byDate
            .map { (date, idxs) in
                let sorted = idxs.sorted {
                    let a = chat.effectiveSession($0) ?? plan.sessions[$0]
                    let b = chat.effectiveSession($1) ?? plan.sessions[$1]
                    return (a.startHour * 60 + a.startMinute) < (b.startHour * 60 + b.startMinute)
                }
                return (date, sorted)
            }
            .sorted { $0.0 < $1.0 }
    }

    /// "Wed Jun 18" header from a yyyy-MM-dd string.
    private func dayHeader(_ date: String) -> String {
        let inFmt = DateFormatter()
        inFmt.dateFormat = "yyyy-MM-dd"
        inFmt.locale = Locale(identifier: "en_US_POSIX")
        guard let d = inFmt.date(from: date) else { return date.uppercased() }
        let out = DateFormatter()
        out.dateFormat = "EEE MMM d"
        return out.string(from: d).uppercased()
    }

    // MARK: Weekly-Goal header card

    private func weeklyGoalCard(_ goal: BackendClient.CoachWeeklyGoal) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("WEEKLY GOAL")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(focusedStart)
                .tracking(1.2)

            HStack(alignment: .firstTextBaseline) {
                Text(goal.title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Text(targetHoursLabel(goal.targetHours))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(focusedStart)
            }

            // Monthly-goal link confirm (only when the backend suggested one
            // AND we resolved its name from the cache).
            if let name = chat.suggestedMonthlyGoalName {
                HStack(spacing: 8) {
                    Text("Link to “\(name)”?")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(textSecondary)
                    Spacer(minLength: 4)
                    linkChoiceButton(title: "Link", on: chat.monthlyLinkConfirmed == true) {
                        chat.monthlyLinkConfirmed = true
                    }
                    linkChoiceButton(title: "No", on: chat.monthlyLinkConfirmed == false) {
                        chat.monthlyLinkConfirmed = false
                    }
                }
            }

            // "Why does this matter?" — editable; prompts when empty.
            VStack(alignment: .leading, spacing: 3) {
                Text("Why does this matter?")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(textSecondary)
                TextField("e.g. the interview is Monday and I want the offer", text: $chat.weeklyGoalWhy)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(fieldBg)
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(fieldBorder, lineWidth: 1)
                    )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(coachBubbleBg)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(focusedStart.opacity(0.4), lineWidth: 1)
        )
    }

    private func linkChoiceButton(title: String, on: Bool, action: @escaping () -> Void) -> some View {
        // Selected = solid coral fill + checkmark; unselected = clear with an
        // outline. The old version filled BOTH states with a near-identical dark
        // bg, so tapping looked like nothing happened.
        Button(action: action) {
            HStack(spacing: 4) {
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundColor(on ? .white : textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(on ? focusedStart : Color.clear)
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(on ? Color.clear : fieldBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func targetHoursLabel(_ hours: Double) -> String {
        if hours == hours.rounded() { return "\(Int(hours))h target" }
        return String(format: "%.1fh target", hours)
    }

    // MARK: Shared footer (running total + primary action)

    private func planFooter(_ plan: BackendClient.CoachProposedPlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // Running total of CHECKED sessions (effective durations).
            let totalMin = chat.selectedSessions.reduce(0) { acc, idx in
                acc + ((chat.effectiveSession(idx)?.durationMinutes) ?? 0)
            }
            HStack {
                Text("Total: \(durationLabel(totalMin))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(textSecondary)
                Spacer()
                if !chat.overlapFlags.isEmpty {
                    Text("Resolve overlaps to continue")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(distractedColor)
                }
            }

            HStack(spacing: 8) {
                let blocked = chat.selectedSessions.isEmpty
                    || chat.isAwaitingReply
                    || !chat.overlapFlags.isEmpty
                Button(action: {
                    guard !blocked else { return }
                    // Resolve indices to sessions FIRST, no force-unwrap. A stale
                    // selected index (e.g. a newer/shorter plan arrived between this
                    // view's render and the tap) used to crash on
                    // `effectiveSession(idx)!`. idx ∈ plan.sessions.indices here, so
                    // plan.sessions[idx] is always a safe fallback.
                    let ordered = plan.sessions.indices
                        .filter { chat.selectedSessions.contains($0) }
                        .map { chat.effectiveSession($0) ?? plan.sessions[$0] }
                        .sorted {
                            if $0.date != $1.date { return $0.date < $1.date }
                            return ($0.startHour * 60 + $0.startMinute) < ($1.startHour * 60 + $1.startMinute)
                        }
                    guard !ordered.isEmpty else { return }
                    chat.onAcceptPlan(ordered)
                }) {
                    Text(addButtonTitle(plan))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            LinearGradient(colors: [focusedStart, focusedEnd],
                                           startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
                .disabled(blocked)
                .opacity(blocked ? 0.5 : 1.0)

                Button(action: {
                    chat.proposedPlan = nil
                    chat.selectedSessions = []
                    chat.sessionEdits = [:]
                    chat.overlapFlags = []
                }) {
                    Text("Not now")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(textSecondary)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                        .background(fieldBg)
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func addButtonTitle(_ plan: BackendClient.CoachProposedPlan) -> String {
        let n = chat.selectedSessions.count
        let noun = n == 1 ? "session" : "sessions"
        if plan.horizon == .multiDay {
            return "Add \(n) \(noun) to my week →"
        }
        return "Add \(n) \(noun) →"
    }

    // MARK: Session card (checkbox + tap-to-edit time/duration)

    private func sessionCard(index: Int) -> some View {
        let session = chat.effectiveSession(index)
        let isChecked = chat.selectedSessions.contains(index)
        let overlaps = chat.overlapFlags.contains(index)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Button(action: {
                    if isChecked { chat.selectedSessions.remove(index) }
                    else { chat.selectedSessions.insert(index) }
                    // Re-run the overlap pass: it only flags CHECKED sessions,
                    // so toggling changes the set.
                    chat.onSessionEdited?()
                }) {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(isChecked ? focusedStart : textSecondary)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 4) {
                    Text(session?.title ?? "")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    // Tap-to-edit time/duration: a compact stepper row.
                    if let s = session {
                        HStack(spacing: 8) {
                            stepper(label: timeRange(s) + " · " + durationLabel(s.durationMinutes))
                            timeStepperControls(index: index, session: s)
                        }
                        if overlaps {
                            Text("Overlaps an existing block — adjust the time")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(distractedColor)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(coachBubbleBg)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(overlaps ? distractedColor.opacity(0.7)
                        : (isChecked ? focusedStart.opacity(0.4) : fieldBorder),
                        lineWidth: 1)
        )
    }

    private func stepper(label: String) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(textSecondary)
    }

    /// −15 / +15 on start time and on duration. Mutates chat.sessionEdits and
    /// calls the controller hook so AppDelegate re-runs the overlap check.
    private func timeStepperControls(index: Int, session s: BackendClient.CoachPlanSession) -> some View {
        HStack(spacing: 6) {
            miniStep("−15m start") {
                applyEdit(index, s) { e in
                    var t = e.startHour * 60 + e.startMinute - 15
                    if t < 0 { t = 0 }
                    e.startHour = t / 60; e.startMinute = t % 60
                }
            }
            miniStep("+15m start") {
                applyEdit(index, s) { e in
                    var t = e.startHour * 60 + e.startMinute + 15
                    if t > 23 * 60 + 45 { t = 23 * 60 + 45 }
                    e.startHour = t / 60; e.startMinute = t % 60
                }
            }
            miniStep("−15m") {
                applyEdit(index, s) { e in
                    e.durationMinutes = max(5, e.durationMinutes - 15)
                }
            }
            miniStep("+15m") {
                applyEdit(index, s) { e in
                    e.durationMinutes = min(600, e.durationMinutes + 15)
                }
            }
        }
    }

    private func miniStep(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(textSecondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(fieldBg)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
    }

    /// Seed an edit from the current effective values, mutate it, store it, and
    /// notify the controller hook so overlaps re-run.
    private func applyEdit(_ index: Int,
                           _ s: BackendClient.CoachPlanSession,
                           _ mutate: (inout CoachChatData.SessionEdit) -> Void) {
        var edit = chat.sessionEdits[index]
            ?? .init(startHour: s.startHour, startMinute: s.startMinute,
                     durationMinutes: s.durationMinutes)
        mutate(&edit)
        chat.sessionEdits[index] = edit
        chat.onSessionEdited?()
    }

    /// "12:00 PM – 1:30 PM" computed from start + duration.
    private func timeRange(_ s: BackendClient.CoachPlanSession) -> String {
        let startTotal = s.startHour * 60 + s.startMinute
        let endTotal = min(startTotal + s.durationMinutes, 23 * 60 + 59)
        return clockLabel(minutesOfDay: startTotal) + " – " + clockLabel(minutesOfDay: endTotal)
    }

    /// 12-hour clock label, e.g. 14*60 → "2:00 PM".
    private func clockLabel(minutesOfDay: Int) -> String {
        let h24 = (minutesOfDay / 60) % 24
        let m = minutesOfDay % 60
        let period = h24 < 12 ? "AM" : "PM"
        var h12 = h24 % 12
        if h12 == 0 { h12 = 12 }
        return String(format: "%d:%02d %@", h12, m, period)
    }

    private func durationLabel(_ minutes: Int) -> String {
        if minutes >= 60 {
            let h = minutes / 60
            let m = minutes % 60
            return m == 0 ? "\(h)h" : "\(h)h \(m)m"
        }
        return "\(minutes)m"
    }

    // MARK: - Proposed block/limit rules
    //
    // Renders the coach's proposed rules as toggle-able confirm cards. Each card
    // shows a checkbox, a treatment badge (🚫 Block / ⏳ Limit), the target, and
    // the reason. "Apply N limits" creates real Rules (via RuleStore) for the
    // checked rows only; "Not now" dismisses the cards without closing the chat.

    private func rulesSection(_ rules: BackendClient.CoachProposedRules) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("BLOCK / LIMIT")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(focusedStart)
                .tracking(1.2)

            VStack(spacing: 6) {
                ForEach(Array(rules.rules.enumerated()), id: \.offset) { idx, rule in
                    ruleCard(index: idx, rule: rule)
                }
            }

            HStack(spacing: 8) {
                Button(action: {
                    let ordered = rules.rules.enumerated()
                        .filter { chat.selectedRules.contains($0.offset) }
                        .map { $0.element }
                    guard !ordered.isEmpty else { return }
                    chat.onAcceptRules(ordered)
                }) {
                    Text("Apply \(chat.selectedRules.count) limit\(chat.selectedRules.count == 1 ? "" : "s") →")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            LinearGradient(colors: [focusedStart, focusedEnd],
                                           startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
                .disabled(chat.selectedRules.isEmpty || chat.isAwaitingReply)
                .opacity((chat.selectedRules.isEmpty || chat.isAwaitingReply) ? 0.5 : 1.0)

                Button(action: {
                    chat.proposedRules = nil
                    chat.selectedRules = []
                }) {
                    Text("Not now")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(textSecondary)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                        .background(fieldBg)
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func ruleCard(index: Int, rule: BackendClient.CoachProposedRule) -> some View {
        let isChecked = chat.selectedRules.contains(index)
        let isBlock = rule.treatment == "blocked"
        return Button(action: {
            if isChecked { chat.selectedRules.remove(index) }
            else { chat.selectedRules.insert(index) }
        }) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(isChecked ? focusedStart : textSecondary)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(isBlock ? "🚫 Block" : "⏳ Limit")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(textPrimary)
                        Text(rule.target)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if !rule.reason.isEmpty {
                        Text(rule.reason)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(coachBubbleBg)
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isChecked ? focusedStart.opacity(0.4) : fieldBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Composer

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("Reply to your coach…", text: $chat.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(textPrimary)
                .padding(10)
                .background(fieldBg)
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(fieldBorder, lineWidth: 1))
                .disabled(chat.isAwaitingReply)
                .onSubmit(send)

            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(
                        LinearGradient(colors: [focusedStart, focusedEnd],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .opacity(canSend ? 1.0 : 0.35)
                    )
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
    }

    private var canSend: Bool {
        !chat.isAwaitingReply && !trimmedDraft.isEmpty
    }

    private func send() {
        guard canSend else { return }
        let text = trimmedDraft
        chat.draft = ""
        chat.onSend(text)
    }
}
