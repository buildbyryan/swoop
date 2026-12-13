import AppKit
import SwiftUI

/// Owns the shelf panel: native-glass chrome, slide-in/out from the screen edge,
/// and the visibility state machine (drag activity + shelf contents + manual pin).
@MainActor
final class PanelController {
    /// 168, not the original 280 (2026-08-05). The problem: a shelf
    /// holding one image covered too much of whatever app the user switched to. The
    /// log settled what to change — 56 loaded sessions, median visible time 8
    /// seconds, always emptied, never left lying around. So the shelf is only
    /// ever up while the user is actively working around it; hiding it on idle would
    /// have fixed nothing. Size was the only lever, and the target was
    /// under 15% of the screen width: 168 of a 1147-wide screen is 14.6%.
    ///
    /// The card shrank with it (ItemCardView) rather than the width alone —
    /// keeping the 140-tall thumbnail area inside a 168-wide panel would have
    /// turned it near-square, leaving a wide photo stranded in the top half.
    /// Same-basis comparison, one card aboard: 280×234 = 7.67% of the screen,
    /// 168×194 = 3.81%. Less than half.
    /// 168 is the value on the **baseline screen** (1147×719); the actual width is that
    /// times the current scale factor — see `ShelfScale`. On an external 4K display
    /// (2026-08-25) the shelf took only 8.75% of the screen width, against the 14.6% the
    /// laptop screen had. On the baseline screen the factor is exactly 1.0, and this number
    /// does not move.
    static var width: CGFloat { ShelfScale.scaled(168) }
    // 0 = flush with the screen edge (decided 2026-07-21): any gap is a drop dead
    // zone — a file flung at the screen edge must land ON the panel, not in a slit.
    static let edgeMargin: CGFloat = 0

    /// Bottom-edge shelf (added 2026-08-07). 12 + one card + 12, same gutters the
    /// upright shelf keeps at its sides — so the BAR'S HEIGHT IS ITS CARD'S
    /// HEIGHT, and nothing else can change it.
    ///
    /// 140 as of 2026-08-08, down from 172. A morning of real use on the bottom
    /// edge showed it was eating too much room; 140 was picked from six
    /// rendered candidates. The card behind it is `CardMetrics.bar`, and the
    /// evidence for stopping at 140 rather than going lower is the logged drops —
    /// see that property.
    static var barHeight: CGFloat { ShelfScale.scaled(12) + ItemCardView.CardMetrics.bar.cardHeight + ShelfScale.scaled(12) }
    /// Minimum width of the bottom shelf — 480, i.e. 25% of a 1920-wide display
    /// (2026-08-07, picked from three renders at 380/480/580).
    ///
    /// It is a MINIMUM, not an empty-state size, and that distinction is the whole
    /// point: one card only spans 230, so a shelf sized to its contents would
    /// *shrink* when the first file lands — the shelf getting smaller as it
    /// receives something reads as rejecting it. Holding the floor at 480 also
    /// keeps the catch area constant, and the gap left of the footer is where the
    /// next file goes. The upright shelf has no equivalent problem: empty 166 →
    /// one card 194 already grows.
    ///
    /// Same reasoning as the upright shelf's 166 floor, one axis over: the empty
    /// shelf is the target you are throwing at, and shrinking a target is backwards.
    static var barMinWidth: CGFloat { ShelfScale.scaled(480) }

    /// Placeholder size for the glass container at construction — the real frame
    /// arrives with the first `setFrame`. Sized per edge anyway so a first paint
    /// before that never flashes the wrong shape.
    static var initialContentSize: NSSize {
        SwoopSettings.dockEdge == .right
            ? NSSize(width: width, height: 160)
            : NSSize(width: barMinWidth, height: barHeight)
    }
    /// 14, down from 18 when the panel narrowed to 168 (2026-08-05): a radius
    /// tuned against a 280-wide sheet takes 10.7% of a 168-wide one and reads
    /// bulbous. Kept above the card's own 12 so the shelf still contains them.
    static var cornerRadius: CGFloat { ShelfScale.scaled(14) }

    private let store: ShelfStore
    private let uiState = ShelfUIState()
    private let panel: ShelfPanel
    /// The strip beside the shelf's open side that also catches drops, only while a file drag
    /// has summoned the shelf (2026-09-25; see `DropCatcherPanel`).
    private let catcher = DropCatcherPanel()
    private let quickLook = QuickLookCoordinator()
    /// The app the user was in before a card click activated Swoop — activation
    /// goes back there when the selection ends (programmatic makeKey from
    /// a never-active app proved unreliable on real hardware; keyboard routing
    /// was anarchic — sometimes Finder answered the user's space bar).
    private var previouslyActiveApp: NSRunningApplication?
    /// The app that was frontmost when the current drag began, and whether that was some app
    /// other than Swoop (2026-11-21). A drag held still over the shelf for about a second
    /// makes Swoop the active app although nothing here asks for it — seen in every repeated
    /// test drag and in one real hand drag. Nothing handed it back, so after the drop the
    /// keyboard stayed with Swoop and typing went nowhere. Which part of macOS does the
    /// activating is an inference: no Apple document describes it.
    private var dragSourceApp: NSRunningApplication?
    private var dragCameFromElsewhere = false
    private var currentScreen: NSScreen?
    private(set) var isShown = false
    private var dragActive = false
    private var pinned = false
    /// True once the shelf held items during this visible stretch — an emptied shelf
    /// always tucks away, even if it was summoned manually (pinned only protects a
    /// deliberately opened, never-used panel).
    private var hadEntriesWhileShown = false
    /// Visible-card count at the last change signal. A hidden panel only re-shows
    /// itself when this GROWS (a drop landed): timer-driven cleanups (receipt
    /// timeout, failed receipt) shrink the count and must never pop the panel —
    /// that would be an un-asked-for appearance minutes after any user action.
    private var lastVisibleCount = 0
    /// Every card id (placeholders included) as of the last change, to tell arrivals apart.
    private var lastVisibleIDs: Set<UUID> = []
    /// True while a stack expands or collapses: its members are new ids, but nothing arrived.
    private var restructuring = false
    private var animationGeneration = 0
    /// True from hide()'s slide-out start until its orderOut lands (or a show
    /// takes over). Self-owned state, deliberately not panel.isVisible: the
    /// judgement must hold in headless probes where windows are never ordered in.
    private var hideInFlight = false

    init(store: ShelfStore) {
        self.store = store
        // Cards restored at launch are not arrivals.
        lastVisibleIDs = Set(store.entries.map(\.id))
        panel = ShelfPanel()
        configureContent()
        panel.dropStore = store
        catcher.shelf = panel
        panel.onDropTargetChanged = { [weak self] targeted in
            self?.uiState.isDropTargeted = targeted
            // No card may answer this drag with a hover ✕ — not while it passes over, and not
            // for the card under the resting pointer after the drop, until the pointer moves.
            if targeted { ShelfItemNSView.freezeHover() }
        }
        panel.onDropLanding = { [weak self] in self?.noteLanding(viaShelf: true) }
        panel.quickLookCoordinator = quickLook
        panel.onSelectAll = { [weak self] in self?.selectAllEntries() }
        panel.onSpaceKey = { [weak self] in self?.toggleQuickLook() }
        panel.onEscapeKey = { [weak self] in self?.escapePressed() }
        panel.onArrowKey = { [weak self] delta in self?.arrowPressed(delta) }
        quickLook.onArrowKey = { [weak self] delta in self?.arrowPressed(delta) }
        quickLook.selectionIsStack = { [weak self] in
            guard let self, let id = self.uiState.selectedEntryID,
                  let entry = self.store.entries.first(where: { $0.id == id }) else { return false }
            return entry.isStack
        }
        uiState.onCardClicked = { [weak self] entryID, modifiers in
            self?.selectEntry(entryID, modifiers: modifiers, reason: "click")
        }
        uiState.onStackBadgeTapped = { [weak self] entryID in self?.toggleStack(entryID: entryID) }
        store.onEntriesChanged = { [weak self] in self?.entriesChanged() }
        // A drop of something already aboard (2026-09-25): bring that card into view and let it
        // answer, instead of skipping in silence. 35 such drops in ten days all read as "nothing
        // happened", some of them five in a row.
        store.onDuplicateDrop = { [weak self] ids in
            guard let first = ids.first else { return }
            self?.uiState.requestReveal(.entry(first))
        }

        // The user clicking ANOTHER app is the system-level end of our borrow:
        // clear the selection (a lit ring would lie — the keyboard is gone, space
        // would reach Finder) and drop the stale return address.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                SwoopLog.write("focus: app resigned active")
                self.previouslyActiveApp = nil
                self.clearSelection(releaseKey: false)
            }
        }
        // Diagnosis line for the hand-test: did cooperative activation get granted?
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: NSApp, queue: .main
        ) { _ in
            MainActor.assumeIsolated { SwoopLog.write("focus: app became active") }
        }
        // Every-Space hardening (seen in real use on a second Mac, 2026-07-17): a panel that was already
        // visible sometimes fails to surface in a full-screen Space entered
        // AFTERWARDS, despite canJoinAllSpaces — re-assert its order on every
        // Space switch. Only re-orders a VISIBLE panel; never summons a hidden
        // one (the panel re-shows itself only when cards grow).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isShown else { return }
                // Force a re-file when we are ordered-in but filed under another
                // Space — plain orderFront cannot fix that (you cannot bring a
                // window forward in a Space it is not a member of), which is why
                // the v0.2.1 version of this handler logged 4 hits with zero
                // effect. Same fault, same remedy as scheduleSpaceReassert.
                if self.panel.isVisible, !self.panel.isOnActiveSpace {
                    self.panel.orderOut(nil)
                }
                self.orderPanelFront()
                SwoopLog.write("panel: reasserted front (space change) \(self.visibilityDiagnostics())")
                // The membership verdict right after ordering front is unreliable;
                // re-check on the same schedule as a fresh show.
                self.scheduleSpaceReassert(generation: self.animationGeneration)
            }
        }
        // Park the panel on screen-edge-outside at alpha 0 and order it in RIGHT
        // NOW, at launch. This is the other half of hide()'s no-orderOut rule:
        // Space membership gets established once, while nothing else is going on,
        // instead of during a drag (where it fails ~30% of the time). Invisible
        // and inert: off-screen, fully transparent, key status still gated.
        if let screen = NSScreen.mainDisplay() {
            panel.setFrame(offscreenFrame(targetFrame(on: screen), on: screen), display: false)
        }
        panel.alphaValue = 0
        orderPanelFront()
        // The catch band too, and for the same reason: ordered in once, now, while no drag is
        // running; parked and inert until a drag needs it.
        #if DEBUG
        if ProcessInfo.processInfo.environment["SWOOP_PROBE_HOME"] == nil { catcher.orderFrontRegardless() }
        #else
        catcher.orderFrontRegardless()
        #endif

        // Display unplug / resolution / Dock change: a shown panel would keep
        // using a dead NSScreen — every frame computed in a coordinate space
        // that no longer exists.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersChanged() }
        }
    }

    /// Re-anchor after a screen-configuration change. The shelf lives on the main
    /// display only (decided 2026-08-13), so there is nothing to match by display ID
    /// any more — whichever display is the zero screen now is where it belongs.
    private func screenParametersChanged() {
        let live = NSScreen.mainDisplay() // nil during a clamshell transition: next show self-heals
        // Moving to a screen of a different size changes the scale factor, but card sizes and
        // font sizes are baked into the SwiftUI view tree at construction (the one in
        // `configureContent`); changing only the window frame would not carry them along —
        // the shelf would widen while the cards inside kept the old size. If the factor
        // changed, rebuild the whole thing.
        //
        // This runs BEFORE the shown check, deliberately (2026-09-07). The panel is hidden for
        // most of its life, so a rebuild that waited for `isShown` never ran on the common
        // case — plug in the external display with the shelf tucked away — and the tree kept
        // the old tier until the next `show` happened to re-adopt. That stale stretch is
        // exactly the soil the glass-corner mismatch of the same day grew in. Rebuilding
        // while hidden is safe: selection and drop state live in `uiState`, which survives
        // the rebuild; a hide still sliding out animates the WINDOW, not the content view.
        if let live, ShelfScale.adopt(live.visibleFrame) {
            configureContent()
            SwoopLog.write("panel: shelf scale now \(ShelfScale.current) after screen change"
                + (isShown ? "" : " (hidden)"))
        }
        guard isShown else {
            currentScreen = nil // stale reference; the next show derives fresh
            return
        }
        guard let live else { return }
        currentScreen = live
        // Land directly on the new frame — an animated hop between coordinate
        // spaces reads as a glitch, not motion. Generation bump kills any
        // in-flight slide so a stale completion can't order the panel out.
        animationGeneration += 1
        hideInFlight = false
        panel.setFrame(targetFrame(on: live), display: true)
        panel.alphaValue = 1
        SwoopLog.write("panel: repositioned after screen change frame=\(NSStringFromRect(panel.frame))")
    }

    /// Space-membership self-healing (2026-07-30, after three live failures on
    /// one machine in one morning).
    ///
    /// Symptom: right after orderFront the panel reports `isVisible=true` but
    /// `isOnActiveSpace=false` — open, yet filed under a Space the user is not
    /// looking at, so nothing appears. It is intermittent: the very same
    /// collectionBehavior succeeds on one drag and fails on the next, which is
    /// why this bug survived two weeks of hunting.
    ///
    /// Neither `.canJoinAllSpaces` nor `.canJoinAllApplications` *guarantees* the
    /// assignment lands on the active Space at order-front time (a control probe
    /// with identical behavior bits, kept permanently ordered-in, never failed —
    /// so the fragile moment is the assignment itself, not the bits). Rather than
    /// keep chasing why the window server does this, re-assert membership: nudge
    /// once cheaply, then force a full re-file if it is still wrong.
    ///
    /// Deliberately state-driven, not root-cause-driven: it self-heals whatever
    /// the underlying reason turns out to be, and every action is logged so the
    /// next report can be diagnosed from the log alone.
    private func scheduleSpaceReassert(generation: Int) {
        // Two cheap nudges, then one forced re-file. 0.15s lands inside the 0.34s
        // slide-in (the user has not finished the drag yet); 0.9s is the backstop.
        let steps: [(delay: TimeInterval, force: Bool)] = [(0.15, false), (0.4, true), (0.9, true)]
        for step in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + step.delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShown,
                          self.animationGeneration == generation else { return }
                    // Only act on the actual fault: ordered-in but filed elsewhere.
                    guard self.panel.isVisible, !self.panel.isOnActiveSpace else { return }
                    // NEVER order out while a drag is in flight. With the
                    // edge-zone trigger the panel appears with the cursor
                    // already on top of it, so these steps land exactly when the
                    // user is about to release — and ordering out a window being
                    // hovered makes the drop target vanish mid-drag. Re-ordering
                    // front is still safe.
                    if step.force, !self.dragActive {
                        // Ordering out and back in forces the window server to
                        // re-file the window against the CURRENT Space.
                        self.panel.orderOut(nil)
                    }
                    self.orderPanelFront()
                    SwoopLog.write("panel: space re-assert (+\(step.delay)s force=\(step.force))"
                        + " \(self.visibilityDiagnostics())")
                }
            }
        }
    }

    /// Self-evidence for the full-screen occlusion class of bug (2026-07-29).
    /// All three are plain AppKit properties — zero TCC, no window-list scan.
    /// `onActiveSpace=false` while the panel is supposed to be visible is the
    /// signature of "never joined that Space" (the .canJoinAllApplications
    /// story); `onActiveSpace=true, occluded` instead means something is
    /// genuinely stacked on top of us, which is a different fix entirely.
    private func visibilityDiagnostics() -> String {
        "onActiveSpace=\(panel.isOnActiveSpace) visible=\(panel.isVisible)"
            + " occlusion=\(panel.occlusionState.contains(.visible) ? "visible" : "occluded")"
            + " level=\(panel.level.rawValue)"
    }

    /// Probe seam: headless probes drive the real controller but must never
    /// flash a window on the user's screen (SWOOP_PROBE_HOME marks a probe
    /// session; same isolation family as SwoopPaths).
    private func orderPanelFront() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["SWOOP_PROBE_HOME"] != nil { return }
        #endif
        panel.orderFrontRegardless()
    }

    /// Cooperative activation for a selection (see applySelection).
    /// Same probe seam as orderPanelFront: a headless probe drives the real
    /// selection path, and a test run must never take focus from whoever is
    /// using the Mac. The gate itself
    /// (`allowsKeyStatus`) is set by the caller either way, so every assertion
    /// about the keyboard rule still measures the real thing.
    private func takeKeyboard() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["SWOOP_PROBE_HOME"] != nil { return }
        #endif
        NSApp.activate()
        panel.makeKey()
    }

    // MARK: - Selection + QuickLook

    /// Explicit card click (or arrow move) — the moment the keyboard rule allows Swoop to
    /// take the keyboard. (Since v0.5.0 there is a second, opt-in entrance:
    /// summoning the shelf by hotkey with "take the keyboard" enabled in
    /// Settings. It goes through applySelection too, so the invariant "the gate
    /// is only ever open while a card is selected" is unchanged.)
    /// This is a real, brief, cooperative app
    /// activation — programmatic makeKey without activation proved unreliable
    /// (keyboard split between Finder/QL/us on real hardware). Being LSUIElement,
    /// activation changes no menu bar; the only observable effect is that keys
    /// deterministically reach us. Deactivation hands focus back on selection end.
    /// Badge-as-button central gate (2026-07-21): every expand/collapse — badge,
    /// double-click, context menu — lands here, where panel state can veto and
    /// selection/preview stay coherent across the structural change.
    private func toggleStack(entryID: UUID) {
        // A hiding panel accepts no structural edits: clicks racing the slide-out
        // must not split a stack — the growth would re-summon the panel the user
        // just dismissed.
        guard isShown else { return }
        guard let entry = store.entries.first(where: { $0.id == entryID }) else { return }
        // Collapsing eats every member id except the first — an anchor/selection
        // pointing at another member would be misread as "card left the shelf"
        // by entriesChanged, killing the ring and returning borrowed focus while
        // the FILE is still aboard. Re-point them first.
        if let group = entry.stackGroup {
            let members = store.entries.filter { $0.stackGroup == group }.map(\.id)
            if let first = members.first {
                let memberSet = Set(members)
                if let anchor = uiState.selectedEntryID, memberSet.contains(anchor) {
                    uiState.selectedEntryID = first
                }
                let inGroup = uiState.selectedEntryIDs.intersection(memberSet)
                if !inGroup.isEmpty {
                    uiState.selectedEntryIDs = uiState.selectedEntryIDs
                        .subtracting(inGroup).union([first])
                }
            }
        }
        restructuring = true
        store.toggleStack(entryID: entryID)
        restructuring = false
        // Expansion/collapse restructures what the anchor MEANS: an open preview
        // must reload the anchor's current URL list, or it keeps paging a stale
        // set whose pages now belong to sibling cards — with arrow keys dead in
        // both routers on a collapsed 1-item list. Only when the
        // anchor IS the toggled card (badge and merged id both resolve to the
        // group's first member): a preview open on an unrelated card must not
        // have its paging position reset.
        if quickLook.isVisible, uiState.selectedEntryID == entryID,
           store.entries.contains(where: { $0.id == entryID }) {
            presentPreview(for: entryID)
        }
    }

    /// ⌘A (Finder convention, 2026-07-22): every card joins the selection. Only
    /// reachable while the panel already holds the keyboard (keyboard rule: selection is
    /// the sole gate) — i.e. after a card click. The anchor stays put, so an
    /// open preview neither moves nor reloads.
    private func selectAllEntries() {
        guard isShown else { return }
        let ids = store.entries.map(\.id)
        guard !ids.isEmpty else { return }
        let anchor = uiState.selectedEntryID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.last!
        applySelection(Set(ids), anchor: anchor, reason: "select-all")
    }

    /// Click router (Finder convention): plain click = single select; ⌘ toggles the card
    /// in and out of the set; ⇧ selects the range from the anchor. The anchor is
    /// what space previews and arrows move.
    private func selectEntry(_ entryID: UUID, modifiers: NSEvent.ModifierFlags = [], reason: String) {
        // Same discipline as moveSelection (and for the same reason): a panel
        // mid-slide-out still receives first-mouse clicks for 0.25s — selecting
        // then would re-open the keyboard gate and borrow focus for an invisible
        // panel; space would summon an ownerless preview (a hole in the keyboard rule).
        guard isShown else { return }
        let ids = store.entries.map(\.id)
        if modifiers.contains(.command), !uiState.selectedEntryIDs.isEmpty {
            var selection = uiState.selectedEntryIDs
            if selection.contains(entryID) {
                selection.remove(entryID)
                guard let fallback = ids.last(where: { selection.contains($0) }) else {
                    // ⌘-deselecting the LAST card is a selection gesture, not
                    // "interaction over": close the keyboard gate but leave
                    // activation in place — yanking the previous app's window
                    // forward mid-gesture reads as focus flicker.
                    // resignActive / Esc-hide still run the full return path.
                    uiState.selectedEntryID = nil
                    uiState.selectedEntryIDs = []
                    panel.allowsKeyStatus = false
                    quickLook.dismiss()
                    panel.relinquishKeyIfHeld()
                    SwoopLog.write("item: selection emptied by cmd-click, keyboard gate closed in place")
                    return
                }
                // Anchor falls back to the last still-selected card in shelf order.
                applySelection(selection, anchor: uiState.selectedEntryID == entryID ? fallback : uiState.selectedEntryID ?? fallback, reason: "\(reason)+cmd-off")
            } else {
                selection.insert(entryID)
                applySelection(selection, anchor: entryID, reason: "\(reason)+cmd")
            }
            return
        }
        if modifiers.contains(.shift), let anchor = uiState.selectedEntryID,
           let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: entryID) {
            // Range select; the anchor stays put so repeated ⇧ clicks re-pivot
            // around the same card, Finder-alike.
            applySelection(Set(ids[min(a, b)...max(a, b)]), anchor: anchor, reason: "\(reason)+shift")
            return
        }
        applySelection([entryID], anchor: entryID, reason: reason)
    }

    private func applySelection(_ selection: Set<UUID>, anchor: UUID, reason: String) {
        let previousAnchor = uiState.selectedEntryID
        // Always overwrite when someone else is frontmost: a stale value from an
        // earlier borrow would return focus to the WRONG app (the
        // user came from TextEdit, we'd resurrect Safari).
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previouslyActiveApp = front
        }
        uiState.selectedEntryIDs = selection
        uiState.selectedEntryID = anchor
        panel.allowsKeyStatus = true
        takeKeyboard()
        SwoopLog.write("item: selected \(selection.count) (\(reason)), app active=\(NSApp.isActive), panel key=\(panel.isKeyWindow)")
        // Finder mental model: with the preview open, moving the selection
        // retargets the preview — it does not linger on the old file.
        if quickLook.isVisible && previousAnchor != anchor {
            presentPreview(for: anchor)
        }
    }

    /// releaseKey: hand focus back when the selection dies while we hold it
    /// (✕/drag-out/Clear All). hide() passes false — it calls returnActivation
    /// itself after starting the slide-out.
    private func clearSelection(releaseKey: Bool) {
        guard uiState.selectedEntryID != nil || !uiState.selectedEntryIDs.isEmpty else { return }
        uiState.selectedEntryID = nil
        uiState.selectedEntryIDs = []
        panel.allowsKeyStatus = false
        quickLook.dismiss()
        if releaseKey {
            returnActivation()
            panel.relinquishKeyIfHeld()
        }
    }

    /// Give activation back to the app the user came from. No-op unless a card
    /// click activated us, or the system did while a drag was held over the shelf
    /// (auto-show itself never activates — the keyboard rule).
    private func returnActivation() {
        defer { previouslyActiveApp = nil }
        guard NSApp.isActive else { return }
        if let previous = previouslyActiveApp, !previous.isTerminated {
            // yieldActivation is the documented cooperative hand-off guarantee;
            // the follow-up activate() consumes it (bare activate()'s
            // success is not promised).
            NSApp.yieldActivation(to: previous)
            previous.activate()
            SwoopLog.write("focus: returned to \(previous.localizedName ?? "previous app")")
        } else {
            NSApp.deactivate()
            SwoopLog.write("focus: deactivated (no previous app recorded)")
        }
    }

    /// Arrows: stack previews page inside the stack; otherwise the selection
    /// moves across cards, Finder-style, and an open preview follows.
    private func arrowPressed(_ delta: Int) {
        if quickLook.isVisible, let id = uiState.selectedEntryID,
           store.entries.first(where: { $0.id == id })?.isStack == true {
            quickLook.step(by: delta)
            return
        }
        moveSelection(delta)
    }

    private func moveSelection(_ delta: Int) {
        // A hiding panel keeps key until its orderOut: a held arrow's repeats must
        // not conjure a fresh selection (and re-activation!) onto an invisible
        // panel — ghost previews and eaten typing follow.
        guard isShown else { return }
        let ids = store.entries.map(\.id)
        guard !ids.isEmpty else { return }
        let currentIndex = uiState.selectedEntryID.flatMap { ids.firstIndex(of: $0) }
            ?? (delta > 0 ? -1 : ids.count)
        let next = min(max(currentIndex + delta, 0), ids.count - 1)
        guard ids[next] != uiState.selectedEntryID else { return }
        selectEntry(ids[next], reason: "arrow")
    }

    private func toggleQuickLook() {
        guard let entryID = uiState.selectedEntryID else { return }
        // visible= in the log: a failed live round showed a re-present while the
        // panel LOOKED open (05:10:29) — this line settles who was right.
        SwoopLog.write("quicklook: space toggle (visible=\(quickLook.isVisible))")
        if quickLook.isVisible {
            quickLook.dismiss()
            return
        }
        presentPreview(for: entryID)
    }

    private func presentPreview(for entryID: UUID) {
        // Bookmark-fresh URLs: a file renamed while aboard previews at its live
        // path. Unreachable files (ejected volume) are filtered — a gentle
        // no-op beats opening a "cannot preview" error page.
        let urls = store.refreshResolvedURLs(entryID: entryID)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            SwoopLog.write("quicklook: no reachable file to preview")
            // Retargeting to an unreachable card must not leave the OLD card's
            // preview on screen under the NEW card's ring.
            quickLook.dismiss()
            return
        }
        quickLook.sourceFrameProvider = { CardViewRegistry.view(for: entryID)?.screenFrame ?? .zero }
        quickLook.transitionImageProvider = { url in
            CardViewRegistry.view(for: entryID)?.previewThumbnail(for: url)
        }
        quickLook.present(urls: urls)
    }

    /// Escape: first press closes the preview, second tucks the shelf away —
    /// hiding orders the panel out, which hands the keyboard straight back to
    /// the app the user was typing in (it never stopped being the active app).
    private func escapePressed() {
        if quickLook.isVisible {
            quickLook.dismiss()
        } else {
            hide(reason: "escape")
        }
    }

    /// True Liquid Glass on macOS 26+ (wallpaper tint bleeds through, by design);
    /// frosted NSVisualEffectView fallback on macOS 14–15.
    static var usesLiquidGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// Park the panel just outside its docked edge — the hidden position. Which
    /// way "outside" is depends on the edge, and getting it wrong would slide the
    /// shelf off sideways while it is docked at the bottom.
    private func offscreenFrame(_ frame: NSRect, on screen: NSScreen?) -> NSRect {
        var out = frame
        guard let screen else { return out }
        switch SwoopSettings.dockEdge {
        case .right:  out.origin.x = screen.frame.maxX
        case .bottom: out.origin.y = screen.frame.minY - frame.height
        }
        return out
    }

    /// The dock edge changed in Settings. The content view is rebuilt because the
    /// card flow direction is baked into it at construction, then the panel is
    /// re-laid-out on the new edge. A visible shelf lands directly on the new
    /// frame — animating a shelf from the right edge to the bottom edge would
    /// read as the window escaping, not as a setting taking effect.
    func dockEdgeChanged() {
        configureContent()
        guard isShown, let screen = currentScreen ?? NSScreen.mainDisplay() else {
            // Hidden: re-park on the correct side so the next show slides in from
            // the right direction instead of flying across the screen.
            if let screen = NSScreen.mainDisplay() {
                panel.setFrame(offscreenFrame(targetFrame(on: screen), on: screen), display: false)
            }
            return
        }
        animationGeneration += 1
        hideInFlight = false
        panel.setFrame(targetFrame(on: screen), display: true)
        panel.alphaValue = 1
        SwoopLog.write("panel: dock edge changed to \(SwoopSettings.dockEdge.rawValue)"
            + " frame=\(NSStringFromRect(panel.frame))")
    }

    private func configureContent() {
        let host = FirstMouseHostingView(
            rootView: ShelfContentView(store: store, ui: uiState,
                                       showsRim: !Self.usesLiquidGlass,
                                       axis: SwoopSettings.dockEdge.axis)
        )
        // PanelController owns the window frame exclusively — without this, NSHostingView
        // injects min-size constraints and the rendered panel outgrows the logical frame
        // (observed in a screenshot: clipped bottom corners on the empty state).
        host.sizingOptions = []

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = Self.cornerRadius
            glass.frame = NSRect(origin: .zero, size: Self.initialContentSize)
            glass.contentView = host
            panel.contentView = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.maskImage = .roundedRectMask(radius: Self.cornerRadius)
            effect.frame = NSRect(origin: .zero, size: Self.initialContentSize)
            host.frame = effect.bounds
            host.autoresizingMask = [.width, .height]
            effect.addSubview(host)
            panel.contentView = effect
        }
    }

    /// Re-point the glass sheet's corner at the CURRENT scale factor.
    ///
    /// The radius is a stored property on the effect view, not a computed one, and the only
    /// place that ever wrote it was `configureContent()` — which runs from `init`, long
    /// before any screen has been adopted. `ShelfScale.current` is still the 1.0 floor there,
    /// so the sheet was cut with the baseline radius of 14 and kept it for the life of the
    /// process. Everything drawn on top reads `PanelController.cornerRadius` at render time
    /// and does follow the factor, so on a display that scales up the two curves no longer
    /// coincide: the drop wash (a 23pt-radius rounded rectangle on the external display)
    /// pulls in tighter than the 14pt sheet under it, and the gap between them lights up as a
    /// bright crescent at every corner the moment a drag hovers. Reported 2026-09-07 from the
    /// external display; invisible on the baseline screen, where the factor IS 1.0 and the two
    /// numbers agree.
    ///
    /// Called from `targetFrame(on:)` immediately after `ShelfScale.adopt`. Every path that
    /// puts the panel somewhere goes through `targetFrame` (init, the screen-change handler,
    /// `dockEdgeChanged`, `show`, `entriesChanged`; only `hide` bypasses it, and it just
    /// translates the frame it already has). `screenParametersChanged()` adopts a second time
    /// on its own, but its very next statement is a `targetFrame`, so that path is covered too
    /// — do not move this call to sit BEFORE the adopt, or it re-cuts the sheet with the
    /// outgoing factor and the mismatch comes straight back (2026-09-07).
    ///
    /// Writes only when the number actually moved. `targetFrame` runs on every content change
    /// — a measured 10 times over one show / five drops / five removals session, nine of them
    /// with an unchanged radius — and each write is an AppKit invalidation we do not control
    /// the internals of. On the fallback path it would also rebuild the mask image every time.
    private func syncGlassCorner() {
        let radius = Self.cornerRadius
        if #available(macOS 26.0, *) {
            guard let glass = panel.contentView as? NSGlassEffectView,
                  glass.cornerRadius != radius else { return }
            glass.cornerRadius = radius
        } else {
            // `roundedRectMask` builds the image at radius×2+1 on a side, so the side length
            // identifies the radius without keeping a second copy of it around.
            guard let effect = panel.contentView as? NSVisualEffectView,
                  effect.maskImage?.size.width != radius * 2 + 1 else { return }
            effect.maskImage = .roundedRectMask(radius: radius)
        }
    }

    // MARK: - Events

    /// A drop is about to be ingested: the cards it produces slide in from the side of the
    /// shelf the drag came through. No coordinate is kept — the direction follows the docked
    /// edge, which is why this can no longer go stale when the shelf grows (see
    /// `ShelfMotion.entryOffset`).
    private func noteLanding(viaShelf: Bool) {
        uiState.noteLanding(viaShelf: viaShelf, existing: store.entries.map(\.id))
    }

    func dragBegan(on screen: NSScreen?) {
        dragActive = true
        show(on: screen, reason: "drag")
        placeCatcher()
    }

    /// Put the catch band against the shelf's open side — only while a file drag is running and
    /// the shelf is out. Called again whenever the shelf's frame changes during the drag, so the
    /// band keeps its length as cards land.
    private func placeCatcher(beside target: NSRect? = nil) {
        guard dragActive, isShown, let screen = currentScreen ?? NSScreen.mainDisplay() else { return }
        let shelf = target ?? targetFrame(on: screen)
        let edge = SwoopSettings.dockEdge
        catcher.deploy(at: DropCatcherPanel.bandFrame(beside: shelf, edge: edge, thickness: DropCatcherPanel.thickness),
                       edge: edge)
    }

    /// Every drag session, file or not, summoned or not — the shelf may already be out.
    func dragSessionBegan(source: NSRunningApplication?) {
        dragCameFromElsewhere = source?.processIdentifier != ProcessInfo.processInfo.processIdentifier
        dragSourceApp = dragCameFromElsewhere ? source : nil
    }

    func dragEnded() {
        dragActive = false
        // Activation the system handed us during the drag goes back to the app that
        // was frontmost when it began. A drag that started while Swoop itself was frontmost
        // (a card already selected) keeps its borrow, return address and all. Done at
        // mouse-up rather than after the drop lands: drops reach this panel while Swoop is
        // inactive anyway — every quick drop does exactly that.
        if dragCameFromElsewhere, NSApp.isActive {
            previouslyActiveApp = dragSourceApp
            returnActivation()
        }
        dragCameFromElsewhere = false
        dragSourceApp = nil
        // The band is NOT parked on the spot. The mouse-up reaches us before the system delivers
        // the drop (the same race the empty-shelf check below waits out), and a band moved away
        // in that gap loses the drop — the first real-drag run caught exactly that: entered,
        // accepted, then nothing. Same 0.4s grace; a new drag in the meantime keeps it in place.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.dragActive else { return }
                self.catcher.park()
            }
        }
        // The mouse-up signal can arrive *before* the drop callback delivers files
        // (observed in E2E) — delay the empty check so a landing drop wins the race.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                // isVisiblyEmpty, not entries.isEmpty: a promised drop still being
                // written (placeholder card) must keep the panel on screen.
                guard let self, !self.dragActive, self.store.isVisiblyEmpty else { return }
                guard self.hadEntriesWhileShown || !self.pinned else { return }
                self.hide(reason: "drag-ended-empty")
            }
        }
    }

    func toggle() {
        if isShown {
            hide(reason: "toggle")
        } else {
            pinned = true
            show(on: nil, reason: "toggle")
            // The keyboard rule's second gate (off by default; the settings screen opens it).
            // Deliberately routed through applySelection rather than flipping
            // allowsKeyStatus directly:
            //
            // 1. Space previewing is what the setting actually promises, and
            //    toggleQuickLook() returns immediately without an anchor card —
            //    so "hold the keyboard" and "select the first card" are the same
            //    act in this codebase.
            // 2. Opening the gate WITHOUT a selection creates a gate that cannot
            //    be closed: clearSelection() early-returns when nothing is
            //    selected, so allowsKeyStatus would survive hide() and a hidden
            //    panel would keep canBecomeKey == true (probe6's hidden-state
            //    contract, and the keyboard rule itself, both broken).
            //
            // An empty shelf never claims the keyboard: there is nothing to
            // preview, and stealing the caret out of whatever the user is typing in
            // to show an empty tray is exactly the distraction the keyboard rule forbids.
            // Order matters — show() relinquishes key when the gate is shut, so
            // this must come after it, never before.
            if SwoopSettings.claimKeyboardOnSummon, let first = store.entries.first {
                applySelection([first.id], anchor: first.id, reason: "hotkey-claim")
            }
        }
    }

    /// The settings window is about to take key inside our own app. A same-app
    /// key change fires no didResignActive, so the selection ring would stay lit
    /// while the keyboard is gone — the panel would be lying, and space would
    /// reach the settings window. Close the gate but leave activation alone
    /// (we are still the active app, and the settings window owns the hand-back).
    func relinquishKeyboardForSettings() {
        clearSelection(releaseKey: false)
        panel.relinquishKeyIfHeld()
    }

    /// True while the shelf itself holds the keyboard. The settings window asks
    /// before handing activation back on close: if the user clicked a card while
    /// settings were open, yanking the previous app forward would steal focus
    /// from the shelf they just reached for.
    var shelfHoldsKeyboard: Bool { panel.isKeyWindow }

    private func entriesChanged() {
        let visibleCount = store.entries.count + store.pendingDrops.count
        let grew = visibleCount > lastVisibleCount
        lastVisibleCount = visibleCount
        // Arrivals always join the END of the flow (entries append, placeholders trail). Once the
        // shelf is at its cap that end is out of sight, and 42 of the 70 drops made onto a full
        // shelf in ten days landed where they could not be seen (2026-09-25). Ask the list to
        // bring the end into view; it decides whether anything is actually hidden.
        let visibleIDs = Set(store.entries.map(\.id)).union(store.pendingDrops.map(\.id))
        let arrived = !visibleIDs.subtracting(lastVisibleIDs).isEmpty
        lastVisibleIDs = visibleIDs
        if arrived && !restructuring {
            uiState.requestReveal(.end)
        }
        // Selected cards left the shelf (dragged out, removed, cleared): prune the
        // set; when the anchor itself is gone the whole selection ends and any
        // open preview goes with it, and the keyboard gate closes.
        let liveIDs = Set(store.entries.map(\.id))
        uiState.pruneSettled(keeping: liveIDs)
        // Growth with no drop on record (menu-bar icon, Finder service, a promised drop that
        // outlived its window): the arrivals still spring in, just with no direction to come from.
        if grew && !uiState.landingIsFresh {
            uiState.noteLanding(viaShelf: false, existing: [])
        }
        if let selected = uiState.selectedEntryID, !liveIDs.contains(selected) {
            clearSelection(releaseKey: true)
        } else if !uiState.selectedEntryIDs.isEmpty {
            let pruned = uiState.selectedEntryIDs.intersection(liveIDs)
            if pruned != uiState.selectedEntryIDs { uiState.selectedEntryIDs = pruned }
        }
        if !store.isVisiblyEmpty {
            hadEntriesWhileShown = true
        }
        if !store.isVisiblyEmpty && !isShown && grew {
            // A drop can land while (or just after) the panel is sliding away — items
            // on the shelf must always be visible somewhere. Only growth qualifies:
            // shrinking changes on a hidden panel (timeout/failure cleanup) stay silent.
            show(on: currentScreen, reason: "items-added")
            return
        }
        if isShown, let screen = currentScreen {
            let target = targetFrame(on: screen)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
            if catcher.isDeployed { placeCatcher(beside: target) }
            SwoopLog.write("panel: resized frame=\(NSStringFromRect(target))")
        }
        if store.isVisiblyEmpty && isShown {
            // Last item left the shelf — let the card's leave play, keep the empty shelf for
            // a beat (2026-09-05, `ShelfMotion.emptyHideDelay`), then tuck away. If a drag
            // session is still active at fire time, dragEnded() picks up the hide instead.
            DispatchQueue.main.asyncAfter(deadline: .now() + ShelfMotion.emptyHideDelay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.store.isVisiblyEmpty, !self.dragActive, self.isShown else { return }
                    self.hide(reason: "empty")
                }
            }
        }
    }

    // MARK: - Show / hide

    func show(on screen: NSScreen?, reason: String) {
        // Always dock to the main display's chosen edge (decided 2026-08-13,
        // checked again 2026-08-16): the laptop sitting to the right of the external screen is a
        // doorway, not a second home for the shelf. The incoming `screen` is still the
        // drag's screen for telemetry; placement ignores it.
        // `mainDisplay()`, not `NSScreen.main` — the latter is "screen with key window"
        // and follows the frontmost OTHER app around. See the note on that helper.
        guard let screen = NSScreen.mainDisplay() ?? screen else { return }
        currentScreen = screen
        let target = targetFrame(on: screen)
        animationGeneration += 1

        if isShown {
            panel.setFrame(target, display: true)
            return
        }
        isShown = true
        // A hide cancelled mid-animation by this show never reaches its orderOut —
        // if the panel still holds the keyboard with the gate closed (selection
        // was cleared on hide), hand it back before re-presenting, or typing
        // would be swallowed by a panel that looks freshly summoned.
        if panel.isKeyWindow && !panel.allowsKeyStatus { panel.relinquishKeyIfHeld() }
        // Re-showing with items already aboard counts as "held items while shown" —
        // otherwise dragging everything out of a re-summoned panel never tucks it away.
        if !store.isVisiblyEmpty { hadEntriesWhileShown = true }

        // Mid-hide takeover: a show that interrupts the
        // slide-out reverses from the CURRENT frame — NSWindow animation writes
        // the real frame each tick, so panel.frame is the live takeover point.
        // Resetting to the screen edge at alpha 0 here is the visible flash-jump.
        let takeover = hideInFlight
        hideInFlight = false
        // Frame lands INSTANTLY, only opacity animates (2026-07-31, with the
        // edge-zone trigger). AppKit decides which window a drop hits from the
        // window's frame at that instant — not from how far an animation has
        // played. The shelf now appears when the drag is already near the edge,
        // so the user can release within ~100ms; a 0.34s slide-in would still be
        // half-way across and the file would sail past it into whatever sits
        // below — with a maximised messaging app underneath, straight into a chat.
        // The slide is preserved visually by translating the content LAYER,
        // which does not affect the window's hit region.
        // Zero-duration animator, not a plain setFrame: a hide interrupted
        // mid-flight still has a frame animation running, and a plain setFrame
        // does not cancel it — the panel would land on target and then get
        // dragged back off-screen by the leftover animation (caught by probe6).
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().setFrame(target, display: false)
        }
        if !takeover { panel.alphaValue = 0 }
        orderPanelFront()
        if !takeover, let layer = panel.contentView?.layer {
            // Slide in FROM the docked edge: rightwards-in at the right edge,
            // upwards-in at the bottom. In layer coordinates y grows downward,
            // so "from below" is a positive y translation.
            let bottom = SwoopSettings.dockEdge == .bottom
            let slide = CABasicAnimation(
                keyPath: bottom ? "transform.translation.y" : "transform.translation.x")
            slide.fromValue = 30
            slide.toValue = 0
            slide.duration = 0.26
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            layer.add(slide, forKey: "swoopSlideIn")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        SwoopLog.write("panel: shown reason=\(reason) frame=\(NSStringFromRect(target)) screen=\(Int(screen.frame.width))x\(Int(screen.frame.height)) \(visibilityDiagnostics())")
        scheduleSpaceReassert(generation: animationGeneration)
    }

    func hide(reason: String) {
        guard isShown else { return }
        isShown = false
        catcher.park()
        pinned = false
        hadEntriesWhileShown = false
        uiState.isDropTargeted = false
        clearSelection(releaseKey: false)
        // Esc/tuck-away with focus borrowed: give it back as the slide-out starts.
        returnActivation()
        animationGeneration += 1
        let generation = animationGeneration
        hideInFlight = true

        // The shelf only ever lives on the main display, so every place that has to
        // pick a screen without one in hand picks that one — not `NSScreen.main`, which
        // follows whichever app is frontmost. Four of these were missed on 2026-08-17
        // when the three decision sites were converted.
        let screen = currentScreen ?? NSScreen.mainDisplay()
        let out = offscreenFrame(panel.frame, on: screen)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(out, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { [weak self] in
                // Generation check also protects hideInFlight: a stale completion
                // must not clear the flag of a NEWER hide still in flight.
                guard let self, self.animationGeneration == generation else { return }
                self.hideInFlight = false
                // DELIBERATELY NOT orderOut (2026-07-30 root cause). Ordering the
                // panel out means the next show has to re-join the user's current
                // Space — and doing that WHILE A DRAG IS IN FLIGHT fails about a
                // third of the time on a full-screen Space. Measured on a real
                // machine: reason=drag → 8 of 27 shows reported
                // onActiveSpace=false (invisible shelf); reason=toggle (no drag
                // running) → 0 failures. A control probe kept permanently
                // ordered-in never failed once across hundreds of samples.
                //
                // So the panel now STAYS ordered-in for the whole session and
                // hides purely by sitting off-screen at alpha 0: Space membership
                // is established once, at launch, and never renegotiated at the
                // one moment the system cannot service it. An off-screen window
                // at alpha 0 draws nothing, takes no clicks (alpha 0 fails hit
                // testing) and cannot take key (allowsKeyStatus is false while
                // hidden), so nothing else about the hidden state changes.
                self.panel.alphaValue = 0
            }
        })
        // Memory in use, once per hide (2026-09-25): 39 MB after eight days was fine, but one
        // reading cannot tell a plateau from a slow leak; ordinary use now draws the curve.
        SwoopLog.write("panel: hidden reason=\(reason) footprint=\(MemoryFootprint.megabytesText)")
    }

    // MARK: - Geometry

    private func targetFrame(on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        // Settle the factor for this screen first, then compute sizes — every constant below
        // goes through it.
        ShelfScale.adopt(visible)
        // The sheet's corner is cut once, at construction; the factor settles here. See the note
        // on this method for what the mismatch looks like when it is left alone.
        syncGlassCorner()
        // Whole points on every edge (lesson from 2026-07-22: any fractional frame
        // dimension renders every border fuzzy).
        switch SwoopSettings.dockEdge {
        case .right:
            let height = preferredLength(clampedTo: visible)
            // The list is the panel minus its footer row; the fade mask measures the end
            // against this settled length, not the animating one (see `overhang`).
            uiState.scrollEdges.restingViewport = height - ShelfScale.scaled(32)
            // Round the docked edge UP: on a scaled display with a fractional
            // maxX, half a point clipped off-screen beats a half-point slit at
            // the edge — the slit is a drop dead zone, the clip is invisible.
            return NSRect(
                x: (visible.maxX - Self.width - Self.edgeMargin).rounded(.up),
                y: (visible.midY - height / 2).rounded(),
                width: Self.width,
                height: height
            )
        case .bottom:
            let width = preferredLength(clampedTo: visible)
            // Minus the 72-wide end cap, same reason as above.
            uiState.scrollEdges.restingViewport = width - ShelfScale.scaled(72)
            // visible.minY, not frame.minY: a Dock along the bottom must push the
            // shelf above it, or half the shelf would sit under the Dock and the
            // drop would land on whatever icon is there. (With the Dock on the
            // left and auto-hiding these coincide — but the shelf must
            // not silently depend on that.) Round DOWN for the same reason the
            // right edge rounds up: bias the docked edge into the screen border.
            return NSRect(
                x: (visible.midX - width / 2).rounded(),
                y: (visible.minY + Self.edgeMargin).rounded(.down),
                width: width,
                height: Self.barHeight
            )
        }
    }

    #if DEBUG
    // Probe seams: headless assertions read window state and geometry that stay
    // private on production paths. DEBUG builds only.
    var probePanel: NSPanel { panel }
    /// The shelf's UI state, so a probe can read what a real drop recorded.
    var probeUIState: ShelfUIState { uiState }
    var probeCatcher: DropCatcherPanel { catcher }
    func probeTargetFrame(on screen: NSScreen) -> NSRect { targetFrame(on: screen) }
    /// The screen-change handler, so a probe can fire it on a HIDDEN panel — the case the
    /// handler used to skip entirely (2026-09-07).
    func probeScreenParametersChanged() { screenParametersChanged() }
    /// Identity of the content view, to tell a rebuilt tree from the one that was there.
    var probeContentView: NSView? { panel.contentView }
    /// The radius the glass sheet is ACTUALLY cut with, read off the live effect view —
    /// not the constant it was supposed to get. The 2026-09-07 defect was exactly the gap
    /// between those two, and only a reading of the view itself can see it.
    var probeGlassCornerRadius: CGFloat? {
        if #available(macOS 26.0, *) {
            return (panel.contentView as? NSGlassEffectView)?.cornerRadius
        }
        // The fallback path carries the radius in the mask image's size: `roundedRectMask`
        // builds it at radius×2+1 on a side, so the radius reads back as (side − 1) / 2.
        guard let mask = (panel.contentView as? NSVisualEffectView)?.maskImage else { return nil }
        return (mask.size.width - 1) / 2
    }
    #endif

    /// The shelf's length along its flow: height when docked right, width when docked at the
    /// bottom. Three rules shared by both axes — an empty shelf has a floor, it grows with the
    /// card count, and it caps at 75% of the screen (beyond that it scrolls).
    ///
    /// **Production and the render scripts share this one copy.** It used to be copied in
    /// three places (here, render-panel-audit, render-horizontal-audit), each carrying a
    /// "change one, change the other" comment — when screen scaling was added on 2026-08-25,
    /// two of the three were missed, and two rounds of renders in a row showed a phantom
    /// "the scaled-up shelf cannot fit the last card" that never existed in the product. Now
    /// there is only this one.
    ///
    /// `cap` is a parameter rather than a screen query: the render scripts feed synthetic
    /// sizes per screen tier, and the probes need to cover both the clamped and the
    /// unclamped side (assertions must not depend on the screen currently attached).
    static func contentLength(cards: Int, edge: SwoopSettings.DockEdge, cap: CGFloat) -> CGFloat {
        let cardExtent = edge == .right
            ? ItemCardView.CardMetrics.upright.cardHeight
            : ItemCardView.cardWidth
        return contentLength(cardExtents: Array(repeating: cardExtent, count: cards), edge: edge, cap: cap)
    }

    /// Same rules, one extent per card: since 2026-09-14 upright cards are not all the same
    /// height (a lone picture is as tall as it needs, see `CardMetrics.upright(for:)`), so
    /// the shelf's length is the sum, not a count times a constant. The bar still passes a
    /// uniform width through the overload above.
    static func contentLength(cardExtents: [CGFloat], edge: SwoopSettings.DockEdge, cap: CGFloat) -> CGFloat {
        // The upright footer is a 32-tall row; the bar's is a 72-wide end cap at the right.
        let footer = edge == .right ? ShelfScale.scaled(32) : ShelfScale.scaled(72)
        // Floor for an empty shelf. Upright 166 was measured from 46 real drop points
        // (2026-08-05: shrinking to 130 sent about 9% of drops outside the frame); the bar's
        // 480 was picked from three candidate renders.
        let floor = edge == .right ? ShelfScale.scaled(166) : barMinWidth
        guard !cardExtents.isEmpty else { return floor }
        let content = listLead + cardExtents.reduce(0, +)
            + CGFloat(cardExtents.count - 1) * cardGap
            + listTail + footer
        return min(max(content, floor), cap)
    }

    /// The list's padding before the first card, between cards, and after the last one, along
    /// the flow axis. **One copy, read by both this formula and the list itself**
    /// (`ShelfContentView.listContent`): the list used to spell out its own 10 / 10 / 4 with a
    /// "must match" comment, which is how the 20pt hole of 2026-08-26 happened.
    static var listLead: CGFloat { ShelfScale.scaled(10) }
    static var cardGap: CGFloat { ShelfScale.scaled(10) }
    static var listTail: CGFloat { ShelfScale.scaled(4) }

    /// Each card's length along the flow axis, in shelf order, placeholders last — the terms
    /// `contentLength(for:)` sums.
    static func cardExtents(for store: ShelfStore, edge: SwoopSettings.DockEdge) -> [CGFloat] {
        let pending = store.pendingDrops.count
        guard edge == .right else {
            return Array(repeating: ItemCardView.cardWidth, count: store.entries.count + pending)
        }
        return store.entries.map { ItemCardView.CardMetrics.upright(for: $0).cardHeight }
            + Array(repeating: ItemCardView.CardMetrics.upright.cardHeight, count: pending)
    }

    /// Where a card sits inside the list's content, from its leading edge to its trailing
    /// edge along the flow axis (2026-09-25, so the list can tell whether a card is in view
    /// without asking the view tree — a lazy list may not have built it). Same terms as
    /// `contentLength`; nil when the card is not aboard.
    static func cardSpan(of id: UUID, in store: ShelfStore,
                         edge: SwoopSettings.DockEdge) -> ClosedRange<CGFloat>? {
        guard let index = store.entries.firstIndex(where: { $0.id == id }) else { return nil }
        let extents = cardExtents(for: store, edge: edge)
        let start = listLead + extents[..<index].reduce(0) { $0 + $1 + cardGap }
        return start...(start + extents[index])
    }

    /// The shelf's length for what is actually on it. **Production and the render scripts
    /// share this one copy** (like `contentLength` itself): on the right edge every card has
    /// its own height since 2026-09-14, and a script that still multiplied a count by 148
    /// drew a shelf with a hole above the footer that the product never shows.
    /// Placeholder cards (promised drops still being written) take the tuned upright card.
    static func contentLength(for store: ShelfStore, edge: SwoopSettings.DockEdge, cap: CGFloat) -> CGFloat {
        contentLength(cardExtents: cardExtents(for: store, edge: edge), edge: edge, cap: cap)
    }

    /// The length of the shelf along its flow axis — height when docked right,
    /// width when docked bottom. Both directions follow the same three rules:
    /// a floor that the empty shelf sits at, growth with the cards, and a
    /// 75%-of-screen ceiling beyond which the list scrolls.
    private func preferredLength(clampedTo visible: NSRect) -> CGFloat {
        guard SwoopSettings.dockEdge == .right else {
            let cap = (visible.width * 0.75).rounded(.down)
            return Self.contentLength(for: store, edge: .bottom, cap: cap)
        }
        return preferredHeight(clampedTo: visible)
    }

    private func preferredHeight(clampedTo visible: NSRect) -> CGFloat {
        // Placeholder cards occupy a full card slot while their files are written.
        // The EMPTY shelf keeps its full 166 even though the panel narrowed —
        // this one is not a card, it is the target you are throwing at, and
        // shrinking a target is backwards.
        //
        // Measured against 46 real landed drops (2026-08-05): at 166 the panel
        // covers y 277–443 and every single one of them lands inside — but only
        // just, with 6–8pt to spare at the extremes. Scaling it down to 130
        // narrows the band to y 295–425 and **four of those 46 fall outside**
        // (y = 285, 432, 435, 437), i.e. roughly 9% of real drops would sail
        // past the shelf into whatever sits behind it — usually a maximised
        // source window, which is the exact failure the 2026-07-31 edge rule was
        // built to avoid.
        //
        // Free bonus: 166 → 194 is a 28pt settle when the first card lands,
        // where 130 → 194 would have been a visible 64pt jump. (The numbers said
        // 178/12/48 until 2026-08-08; 178 was never a value this formula produces —
        // one card is 10 + 148 + 4 + 32 = 194.)
        // The formula itself lives in `contentLength`, shared by both axes. Whole-point cap:
        // the 75% limit lands on a fraction (745×0.75=558.75), and a window sitting on a half
        // pixel renders every stroke fuzzy (seen 2026-07-22; the number-one cause of jagged
        // drop rings).
        let cap = (visible.height * 0.75).rounded(.down)
        return Self.contentLength(for: store, edge: .right, cap: cap)
    }
}

/// Observable UI flags shared between AppKit (panel) and SwiftUI (content view).
@MainActor
final class ShelfUIState: ObservableObject {
    @Published var isDropTargeted = false
    /// Where the list's content sits against its viewport, for the edge fades (2026-09-07).
    /// A separate object, not a published property here: it changes at scroll-tick rate, and
    /// only the fade mask should re-render for it, not every view that watches this state.
    let scrollEdges = ScrollEdgeModel()
    /// The ANCHOR card — space previews it, arrows move it. Selection is the
    /// ONLY gate through which the panel may take the keyboard (the keyboard rule).
    @Published var selectedEntryID: UUID?
    /// Multi-select (Finder convention): every ring-lit card. Always contains the anchor
    /// when non-empty; dragging any member drags the whole batch.
    @Published var selectedEntryIDs: Set<UUID> = []
    /// Card click, reported up to PanelController (selection + key handover).
    /// Modifiers carry ⌘ toggle / ⇧ range semantics.
    var onCardClicked: ((UUID, NSEvent.ModifierFlags) -> Void)?
    /// Stack badge tap, routed through PanelController — expansion/collapse must
    /// coordinate with selection, QuickLook and the hide animation, so the store
    /// is never toggled directly from the view (2026-07-21).
    var onStackBadgeTapped: ((UUID) -> Void)?

    // MARK: Reveal and nudge (2026-09-25)

    /// Something the list should bring into view: the end of the flow after an arrival, or one
    /// card that a drop of an already-aboard file matched. The token makes two identical
    /// requests in a row still count as two changes.
    struct RevealRequest: Equatable {
        enum Target: Equatable {
            case end
            case entry(UUID)
        }
        let target: Target
        let token: Int
    }
    @Published private(set) var revealRequest: RevealRequest?

    /// The card answering a drop of a file it already holds: it springs up and back once.
    /// `delay` lets a reveal scroll finish first.
    struct Nudge: Equatable {
        let id: UUID
        let token: Int
        let delay: Double
    }
    @Published private(set) var nudge: Nudge?
    private var requestSerial = 0

    func requestReveal(_ target: RevealRequest.Target) {
        requestSerial += 1
        revealRequest = RevealRequest(target: target, token: requestSerial)
    }

    func requestNudge(_ id: UUID, delay: Double) {
        requestSerial += 1
        nudge = Nudge(id: id, token: requestSerial, delay: delay)
    }

    // MARK: Landing (2026-09-05, direction reworked 2026-09-06)

    /// The last drop and when it happened. `viaShelf` is true when it came through the shelf
    /// itself — those cards slide in from the side it came through — and false for a drop that
    /// never crossed it (menu-bar icon, Finder service), which springs in place. A card claims
    /// it once, on first appearance, inside `ShelfMotion.landingWindow`.
    private(set) var landing: (viaShelf: Bool, time: Date)?
    /// Every card that has already appeared once. A card re-created later (a lazy stack
    /// rebuilding an off-screen row) must not fly in again.
    private var settledIDs: Set<UUID> = []

    /// Record a landing. `existing` are the cards already on the shelf at that moment; they
    /// are settled so that only the arrivals animate.
    func noteLanding(viaShelf: Bool, existing: [UUID]) {
        settledIDs.formUnion(existing)
        landing = (viaShelf, Date())
    }

    var landingIsFresh: Bool {
        guard let landing else { return false }
        return Date().timeIntervalSince(landing.time) < ShelfMotion.landingWindow
    }

    /// The card's one chance to animate in.
    func claimLanding(for id: UUID) -> ShelfMotion.Arrival {
        guard !settledIDs.contains(id) else { return .settled }
        settledIDs.insert(id)
        guard landingIsFresh, let landing else { return .settled }
        return landing.viaShelf ? .throughOpening : .inPlace
    }

    /// Cards that left the shelf need no memory.
    func pruneSettled(keeping live: Set<UUID>) {
        settledIDs.formIntersection(live)
    }

    #if DEBUG
    /// Probe seam: push the recorded landing back in time, so the staleness rule can be
    /// asserted without the probe sleeping through the whole window.
    func probeAgeLanding(by seconds: TimeInterval) {
        guard let landing else { return }
        self.landing = (landing.viaShelf, landing.time.addingTimeInterval(-seconds))
    }
    #endif
}

/// Content in a nonactivating panel of a background app: the first click must land
/// without waiting for (never-happening) activation.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension NSImage {
    /// Stretchable rounded-rect mask for NSVisualEffectView — proper rounded glass
    /// with a correct window shadow (a cap-insets mask image stretched to any size).
    static func roundedRectMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.set()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
