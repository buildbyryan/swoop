import SwiftUI

/// "System Glass" layout, per the chosen design: no header — big
/// thumbnail cards flow from the top, a slim footer holds the count and Clear.
/// The glass itself is the panel's NSVisualEffectView; this view stays transparent.
struct ShelfContentView: View {
    @ObservedObject var store: ShelfStore
    @ObservedObject var ui: ShelfUIState
    /// Liquid Glass (macOS 26) draws its own edge highlights — the hairline rim is
    /// only for the frosted-glass fallback.
    var showsRim: Bool = true
    /// Which screen edge the shelf is docked to, and therefore which way the cards
    /// flow (added 2026-08-07). `.vertical` = the original right-edge shelf, cards
    /// top to bottom. `.horizontal` = docked to the bottom edge, cards left to right.
    ///
    /// The bottom edge exists because of a two-display setup: an external 1920
    /// panel sits at x 0–1920 and the MacBook screen starts at exactly x = 1920,
    /// so the external display's right edge is not a wall at all — a drag aimed at
    /// it sails straight into the other screen. Measured: 3 drags during the
    /// two-display session, 0 landed, against 4 of 4 on a single screen.
    ///
    /// Turning the shelf sideways rather than just moving it is deliberate: docked
    /// at the bottom, a 168-wide upright shelf would offer under 9% of the screen
    /// width as a catch area, where the right edge offers ~18% of the height. Cards
    /// flowing sideways put that area back.
    var axis: Axis = .vertical

    /// Card proportions follow the edge: the bottom bar's height IS its card's
    /// height, so its card is shorter (2026-08-08). See ItemCardView.CardMetrics.
    private var metrics: ItemCardView.CardMetrics { .forAxis(axis) }
    /// Per card since 2026-09-14: a lone picture on the upright shelf is as tall as its
    /// picture needs (`CardMetrics.upright(for:)`); everything else is the axis's card.
    private func metrics(for entry: ShelfEntry) -> ItemCardView.CardMetrics {
        .forAxis(axis, entry: entry)
    }

    var body: some View {
        ZStack {
            // Drop highlight, part 1 of 2 — the wash, and it sits UNDER the
            // content on purpose (2026-08-05).
            //
            // Glass brightening (decided 2026-07-22, after trying and dropping every
            // drawn-outline option):
            // no ring. The shelf itself wakes up — a faint wash shifts the glass
            // one notch and the edge hairline picks it up. Signal rides on
            // luminance only: no hue to clash with whatever the wallpaper bleeds
            // through the glass (the reason the blue-ring option looked dirty).
            //
            // "The whole sheet wakes up" was always about the GLASS, so the wash
            // has no business dimming the cards and labels riding on it. While it
            // sat above the content it taxed everything: thumbnails lost 6% of
            // their luminance and the footer's contrast slipped. Underneath, the
            // signal is unchanged — the part it used to paint over the cards was
            // never visible as signal anyway, it was just a tax — and the content
            // pays nothing.
            //
            // The DIRECTION flips with the appearance (decided 2026-08-05). Both
            // signals used to be white in both modes, and that barely works in
            // light: on the worst square — an EMPTY shelf, which is also the most
            // frequent one — it measured 1.22 levels of change with 2.47 on the
            // hairline, against dark's 17.40 / 37.10. Below the ~1–2 levels the
            // eye can resolve, i.e. no feedback at all. White has nowhere to go
            // on glass that is already bright. Darkening reaches 20.19 / 35.44 —
            // same wordless, hueless vocabulary, just the other way up.
            //
            // On the STRENGTH: the direction is darken (out of three candidates), and the
            // amount is 0.08/0.26 rather than 0.06/0.20 — as long as it still looks
            // good, more contrast reads better, because the states are easier to tell
            // apart.
            //
            // Worth knowing if this is ever retuned: raw luminance levels
            // flatter light mode. On the perceptual L* scale it still reaches
            // only ~40% of dark's strength (ΔL* 3.10 vs 7.89; hairline 6.11 vs
            // 14.62), and that gap cannot be closed by turning the dial — L* is
            // a cube-root curve, so an equal luminance step buys far less
            // perceived change up at the bright end. Matching dark would need a
            // wash around 0.21, which stops reading as glass waking up and starts
            // reading as a grey card. 3.1× and 6.1× the ~1.0 discrimination
            // threshold is the right target here, not parity with dark.
            //
            // Dark mode is deliberately untouched: it was already strong enough.
            RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                .fill(highlightTint.opacity(ui.isDropTargeted ? washOpacity : 0))
                .animation(.easeOut(duration: 0.15), value: ui.isDropTargeted)
                .allowsHitTesting(false)

            if store.isVisiblyEmpty {
                emptyState
            } else if axis == .vertical {
                VStack(spacing: 0) {
                    list
                    footer
                }
            } else {
                // Bottom-edge layout: cards run sideways, the footer stands at the
                // right end instead of underneath. Keeping it underneath would add
                // 32pt to a shelf that is already the full width of the drop zone,
                // and the count/Clear pair reads fine as a narrow end-cap.
                HStack(spacing: 0) {
                    list
                    footer
                }
            }

            // Part 2 of 2 — the edge hairline, and this one stays ABOVE: it hugs
            // the panel's outer edge, where the content never reaches (cards keep
            // a 12pt gutter), so it costs the content nothing and cannot be
            // clipped by a card that grows. It is also the dominant cue of the
            // two — 27 levels against the wash's 13.
            RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                .strokeBorder(highlightTint.opacity(ui.isDropTargeted ? rimOpacity : 0), lineWidth: 1)
                .animation(.easeOut(duration: 0.15), value: ui.isDropTargeted)
                .allowsHitTesting(false)
        }
        .overlay {
            if showsRim {
                // Hairline rim so the frosted glass reads as a distinct sheet on any background
                RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: ShelfScale.scaled(8)) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: ShelfScale.scaledFont(27), weight: .light))
                .foregroundStyle(.tertiary)
            Text("Drop files here")
                .font(.system(size: ShelfScale.scaledFont(12)))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView(axis == .vertical ? .vertical : .horizontal, showsIndicators: false) {
            ScrollViewReader { proxy in
                listContent
                    // Arrow-moved selection must stay visible: scroll the ring into
                    // view (off-screen selection reads as a dead panel).
                    .onChange(of: ui.selectedEntryID) { _, selected in
                        guard let selected else { return }
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(selected)
                        }
                    }
                    // An arrival, or a drop of something already aboard (2026-09-25). One
                    // run-loop turn later: the arrival has to be laid out, and the panel has to
                    // have written its resting length, before anything can be judged hidden.
                    .onChange(of: ui.revealRequest) { _, request in
                        guard let request else { return }
                        DispatchQueue.main.async { reveal(request, with: proxy) }
                    }
                    // Where the content sits relative to the viewport, re-read on every scroll
                    // tick and every reflow. Nothing here is kept for later: the frame is
                    // consumed by the mask at the moment it is reported, so it can never go
                    // stale the way a stored landing point did (2026-09-06). It is written
                    // into `ui.scrollEdges`, a model only the mask observes — a @State up here
                    // would re-run this whole body, cards and all, at scroll-tick rate.
                    .background(GeometryReader { geo in
                        Color.clear
                            .onChange(of: geo.frame(in: .named(Self.scrollSpace)), initial: true) { _, frame in
                                ui.scrollEdges.contentFrame = frame
                            }
                            // A rebuilt tree (`configureContent`, or leaving the empty state)
                            // must not inherit the old tree's frame for its first frame.
                            .onDisappear { ui.scrollEdges.contentFrame = .zero }
                    })
            }
        }
        .coordinateSpace(name: Self.scrollSpace)
        .mask(ScrollEdgeFadeMask(edges: ui.scrollEdges, axis: axis))
    }

    /// The scroll view's own coordinate space: the content's frame in it is the scroll
    /// position (negative origin = scrolled past the start) plus the content length.
    static let scrollSpace = "shelfScroll"

    /// A zero-length marker after the last card's trailing padding. Scrolling to it shows the
    /// list's true end; scrolling to the last card instead would leave the 4pt tail hidden and
    /// a 4pt fade across the card's edge.
    static let listEndID = "shelf-list-end"

    private var edge: SwoopSettings.DockEdge { axis == .vertical ? .right : .bottom }

    private func reveal(_ request: ShelfUIState.RevealRequest, with proxy: ScrollViewProxy) {
        let frame = ui.scrollEdges.contentFrame
        let window = ui.scrollEdges.restingViewport
        let motion: Animation? = ShelfMotion.enabled ? .easeOut(duration: ShelfMotion.revealDuration) : nil
        switch request.target {
        case .end:
            // Only when the end really is out of sight: a shelf that still fits is about to grow
            // to show it, and scrolling during that 0.2s growth would jolt the list.
            let over = Self.overhang(contentFrame: frame, viewport: .zero, axis: axis, restingViewport: window)
            guard over.trailing >= 0.5 else { return }
            withAnimation(motion) {
                proxy.scrollTo(Self.listEndID, anchor: axis == .vertical ? .bottom : .trailing)
            }
        case .entry(let id):
            guard let span = PanelController.cardSpan(of: id, in: store, edge: edge) else { return }
            let hidden = Self.needsReveal(span: span, contentFrame: frame, window: window, axis: axis)
            if hidden {
                withAnimation(motion) { proxy.scrollTo(id, anchor: .center) }
            }
            ui.requestNudge(id, delay: hidden && ShelfMotion.enabled ? ShelfMotion.revealDuration : 0)
        }
    }

    /// Whether a card needs scrolling to before it can answer: any part of it out of view, or
    /// under an edge fade (a card half-dissolved into the glass is a weak answer). `span` is the
    /// card in content coordinates (`PanelController.cardSpan`); `window` the list's resting
    /// length — unknown (0) counts as hidden, and the scroll view clamps the harmless case.
    static func needsReveal(span: ClosedRange<CGFloat>, contentFrame: CGRect,
                            window: CGFloat, axis: Axis) -> Bool {
        guard window > 0 else { return true }
        let offset = -(axis == .vertical ? contentFrame.minY : contentFrame.minX)
        let over = overhang(contentFrame: contentFrame, viewport: .zero, axis: axis, restingViewport: window)
        let lead = fadeLength(for: over.leading)
        let trail = fadeLength(for: over.trailing)
        return span.lowerBound < offset + lead - 0.5 || span.upperBound > offset + window - trail + 0.5
    }

    /// How far a fade reaches back from the list's edge at most. 40 on the baseline screen,
    /// picked 2026-09-07 from four rendered candidates (24 / 40 / 64 / 40-eased).
    static var endFadeSpan: CGFloat { ShelfScale.scaled(40) }

    /// How much of the content lies beyond the viewport on each side, in points, for a
    /// content frame expressed in the scroll view's coordinate space. Pure, so the probes can
    /// feed synthetic geometry; the mask feeds it the live frame.
    ///
    /// `restingViewport` is the list's length once the panel has finished resizing (the
    /// panel writes it in `targetFrame`; 0 when nothing wrote it). The window is the larger
    /// of the live and the resting length: when a card lands, the content grows at once while
    /// the window frame animates over 0.2 s, and measured against the live viewport the end
    /// would overhang by up to a card's height for the first ~100 ms — a full fade flashing on
    /// the very card springing in (2026-09-07). Against the resting length a
    /// shelf that fits after the growth never fades during it, and a shelf that reaches its
    /// cap shows its end fade at the length it will have, not a transient one.
    static func overhang(contentFrame: CGRect, viewport: CGSize, axis: Axis,
                         restingViewport: CGFloat = 0) -> ScrollOverhang {
        let start = axis == .vertical ? contentFrame.minY : contentFrame.minX
        let length = axis == .vertical ? contentFrame.height : contentFrame.width
        let window = max(axis == .vertical ? viewport.height : viewport.width, restingViewport)
        return ScrollOverhang(leading: max(0, -start), trailing: max(0, start + length - window))
    }

    /// The fade for a given overhang: as long as the hidden stretch, capped at the span. A
    /// list one point short of its end fades one point, and a list AT its end fades nothing —
    /// the fade withdraws into the edge as the end arrives instead of dimming a card that is
    /// fully on screen. Under half a point counts as nothing: that is layout rounding, not
    /// hidden content.
    static func fadeLength(for overhang: CGFloat) -> CGFloat {
        overhang < 0.5 ? 0 : min(overhang, endFadeSpan)
    }

    @ViewBuilder private var listContent: some View {
        if axis == .vertical {
            // The flow-axis padding and gap are `PanelController`'s own constants, the terms its
            // length formula sums (they were copies until 2026-09-25; a copy that missed scaling
            // once left 20pt of empty space at the bottom of the shelf, 2026-08-26).
            VStack(spacing: 0) {
                LazyVStack(spacing: PanelController.cardGap) { cells }
                    .padding(.horizontal, ShelfScale.scaled(12))
                    .padding(.top, PanelController.listLead)
                    .padding(.bottom, PanelController.listTail)
                    .animation(leaveAnimation, value: entryIDs)
                Color.clear.frame(height: 0).id(Self.listEndID)
            }
        } else {
            // Mirrored padding: the 12pt gutter now runs along the top and bottom,
            // and the 10/4 pair (generous at the start of the flow, tight where the
            // footer takes over) runs leading/trailing.
            HStack(spacing: 0) {
                LazyHStack(spacing: PanelController.cardGap) { cells }
                    .padding(.vertical, ShelfScale.scaled(12))
                    .padding(.leading, PanelController.listLead)
                    .padding(.trailing, PanelController.listTail)
                    .animation(leaveAnimation, value: entryIDs)
                Color.clear.frame(width: 0).id(Self.listEndID)
            }
        }
    }

    /// The list re-flows when a card leaves: the gap closes over `ShelfMotion.leaveDuration`
    /// while the leaving card shrinks and fades (its removal transition, below). Arrivals are
    /// NOT animated here — a landing card is a `LandingEffect` spring, not a list re-flow.
    private var entryIDs: [UUID] { store.entries.map(\.id) + store.pendingDrops.map(\.id) }
    private var leaveAnimation: Animation? {
        ShelfMotion.enabled ? .easeOut(duration: ShelfMotion.leaveDuration) : nil
    }

    @ViewBuilder private var cells: some View {
        ForEach(store.entries) { entry in
            let cardMetrics = metrics(for: entry)
            ShelfItemCell(
                entry: entry,
                // While a drag hovers the panel, the panel's drop ring is the
                // only accent ring on screen — a lit selection ring would read
                // as "drop onto THIS card" (same vocabulary, wrong promise).
                selected: ui.selectedEntryIDs.contains(entry.id) && !ui.isDropTargeted,
                badge: badge(for: entry),
                onRemove: { store.remove(entryID: entry.id) },
                onDragOutCompleted: { store.settleDragOut(entryIDs: [entry.id]) },
                onResolveForDrag: { store.refreshResolvedURLs(entryID: entry.id) },
                onSelect: { modifiers in ui.onCardClicked?(entry.id, modifiers) },
                // Routed via PanelController: expansion must coordinate
                // with selection/QL/hide state, never hit the store raw.
                onBadgeTapped: { ui.onStackBadgeTapped?(entry.id) },
                batchPayload: { batchPayload(anchoredAt: entry.id) },
                wholeShelfPayload: { Self.wholeShelfPayload(store: store) },
                onMultiDragCompleted: { ids in store.settleDragOut(entryIDs: ids) },
                onTrashCompleted: { ids in store.remove(entryIDs: ids, recordRecall: false) },
                onToggleLock: { store.toggleLock(entryID: entry.id) },
                onReveal: { index in store.revealInFinder(entryID: entry.id, fileIndex: index) },
                metrics: cardMetrics
            )
            .frame(width: axis == .horizontal ? ItemCardView.cardWidth : nil,
                   height: cardMetrics.cardHeight)
            .modifier(LandingEffect(entryID: entry.id, ui: ui, axis: axis))
            .modifier(NudgeEffect(entryID: entry.id, ui: ui))
            .transition(.asymmetric(insertion: .identity,
                                    removal: .scale(scale: ShelfMotion.leaveScale).combined(with: .opacity)))
        }
        // In-flight promised drops — placeholders where the entry will land.
        ForEach(store.pendingDrops) { drop in
            PendingDropCardView(drop: drop, metrics: metrics)
                .frame(width: axis == .horizontal ? ItemCardView.cardWidth : nil,
                       height: metrics.cardHeight)
        }
    }

    /// A stack advertises its size (the count doubles as the expand button);
    /// the first member of an expanded group carries the collapse disc; every
    /// other card is clean.
    private func badge(for entry: ShelfEntry) -> CardBadge {
        if entry.isStack { return .count(entry.files.count) }
        if let group = entry.stackGroup,
           store.entries.first(where: { $0.stackGroup == group })?.id == entry.id {
            return .collapse
        }
        return .none
    }

    /// What a plain drag on this card carries, when it is more than the card itself
    /// (2026-09-30): grabbing a card that is NOT selected takes the whole shelf;
    /// grabbing a selected one takes the selection. So "just this one" is click, then drag,
    /// and picking a few is ⌘-click as before. Nil means the single-card path.
    ///
    /// Why the default flipped: 26 days of logs, 84 drag-outs with two or more cards aboard,
    /// 74 took everything; since build 51 it was 22 of 22. The footer handle that used to do
    /// this was small and sat under the whole list, and "click a card, ⌘A, drag" kept winning.
    /// The cost is the other ten: six of them were plain drags of one card, which now need a
    /// click first.
    ///
    /// Runs synchronously inside mouseDragged — refreshResolvedURLs deliberately fires no
    /// change signal there.
    private func batchPayload(anchoredAt entryID: UUID) -> [(id: UUID, urls: [URL])]? {
        let selection = ui.selectedEntryIDs
        switch Self.dragOutScope(grabbed: entryID, selection: selection, shelfCount: store.entries.count) {
        case .single:
            return nil
        case .selection:
            return store.entries.filter { selection.contains($0.id) }
                .map { ($0.id, store.refreshResolvedURLs(entryID: $0.id)) }
        case .wholeShelf:
            SwoopLog.write("dragout: unselected card — whole shelf (\(store.entries.count) entries)")
            return Self.wholeShelfPayload(store: store)
        }
    }

    enum DragOutScope: Equatable { case single, selection, wholeShelf }

    /// The rule behind `batchPayload`, kept pure so the probe can pin it.
    static func dragOutScope(grabbed: UUID, selection: Set<UUID>, shelfCount: Int) -> DragOutScope {
        if selection.contains(grabbed) { return selection.count > 1 ? .selection : .single }
        return shelfCount > 1 ? .wholeShelf : .single
    }

    @Environment(\.colorScheme) private var colorScheme

    /// Drop-highlight direction: lift the dark glass, deepen the light one.
    /// See the long note at the ZStack for the measurements behind the flip.
    private var highlightTint: Color { colorScheme == .dark ? .white : .black }
    /// The whole-sheet wash. The light/dark asymmetry is not a typo, though the
    /// reason is not "darkening bites harder" (that was the original guess and it
    /// is wrong, caught on a second look). At equal alpha the strength of
    /// either direction depends on how far the surface sits from the colour being
    /// mixed in: a dark wash on a sheet of luminance B yields a signal of α·B, a
    /// white one yields α·(255−B). The frosted sheet measures 239 in light (239
    /// from black) and 37 in dark (218 from white) — only 9% apart. The first
    /// light value, 0.06, very nearly cancelled that gap; 0.08 is deliberately
    /// about a quarter stronger than the dark side.
    ///
    /// The same arithmetic says where this choice stops paying: darkening and
    /// lightening break even at B = 119 for the wash and **B = 146 for the rim**.
    /// Above that a dark signal wins, below it the old white one does. The sheet
    /// is nowhere near 146 on any surface measured so far, but that is the number
    /// to check against if the glass ever renders darker than expected.
    private var washOpacity: Double { colorScheme == .dark ? 0.07 : 0.08 }
    /// The edge hairline — the dominant cue of the two. Break-even at B = 146;
    /// see washOpacity.
    private var rimOpacity: Double { colorScheme == .dark ? 0.35 : 0.26 }

    /// The count is plain text again (2026-09-30). From 2026-09-05 it doubled as a handle for
    /// the whole shelf, and from 2026-09-25 it showed an open hand; both went when a plain drag
    /// on any unselected card started taking the whole shelf (see `batchPayload`).
    private var countLabel: some View {
        Text(store.displayFileCount == 1 ? "1 item" : "\(store.displayFileCount) items")
            .font(.system(size: ShelfScale.scaledFont(11)))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize()
    }

    /// Every card, in shelf order, bookmark-fresh — what an unselected-card drag (or ⌥) carries.
    static func wholeShelfPayload(store: ShelfStore) -> [(id: UUID, urls: [URL])] {
        store.entries.map { ($0.id, store.refreshResolvedURLs(entryID: $0.id)) }
    }

    private var clearButton: some View {
        Button("Clear") {
            store.removeAll()
        }
        .buttonStyle(.plain)
        .font(.system(size: ShelfScale.scaledFont(12), weight: .semibold))
        // System accent blue reads ~2.2:1 on tinted dark glass — lift it in dark mode
        .foregroundStyle(ItemCardView.CardChrome.LockTint.accentOnGlass(dark: colorScheme == .dark))
    }

    /// Icon-only: the 168-wide upright footer cannot fit "Unlock all" next to
    /// the count and Clear. Same toggle as a card lock — mixed/unlocked locks
    /// every file, fully locked unlocks every file.
    private var lockAllButton: some View {
        Button(action: { store.toggleLockAll() }) {
            Image(systemName: lockAllSymbol)
                .font(.system(size: ShelfScale.scaledFont(12), weight: .semibold))
                .foregroundStyle(lockAllTint)
                .frame(width: ShelfScale.scaled(20), height: ShelfScale.scaled(20))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(store.shelfLockState == .locked ? "Unlock all" : "Lock all")
        .accessibilityLabel(store.shelfLockState == .locked ? "Unlock all" : "Lock all")
    }

    private var lockAllSymbol: String {
        switch store.shelfLockState {
        case .unlocked: return "lock.open"
        case .mixed: return "lock"
        case .locked: return "lock.fill"
        }
    }

    /// Colour encodes what the next click does, not how much is locked.
    /// Unlocked and mixed both mean "clicking locks everything", so they share the
    /// quiet tint; only fully-locked — the one state where clicking *unlocks* — is
    /// accent. Before this, mixed and locked were both accent and differed only by
    /// `lock` vs `lock.fill` at 12pt, so the two states the button behaves
    /// oppositely in looked the same.
    ///
    /// Unlocked used to be `.primary`, which made a zero-information glyph
    /// ("nothing is locked", the default) the heaviest ink in the footer — heavier
    /// than the count beside it and than Clear, the only real action here.
    /// The tint rule lives in `CardChrome.LockTint`; the card's lock and this one take it
    /// from the same place. The footer's lock sits directly on the glass, so it uses
    /// `onGlass`; the card's sits on a white disc and uses `onDisc`.
    private var lockAllTint: Color {
        ItemCardView.CardChrome.LockTint.onGlass(
            locked: store.shelfLockState == .locked,
            dark: colorScheme == .dark
        )
    }

    @ViewBuilder private var footer: some View {
        if axis == .vertical {
            // The lock stands on the count's side, Clear alone at the other end, a Spacer
            // between them.
            //
            // The old order was "count — space — lock Clear": the lock right next to Clear
            // with only SwiftUI's default 8pt between, and with the shelf fully locked both
            // were the same accent blue, so they read as one group of controls. The trouble
            // is that these two buttons do opposite things: one locks everything, the other
            // clears everything including what is locked (`removeAll()` ignores lock state;
            // its comment says that is a deliberate emergency exit).
            //
            // Regrouping by meaning fixes it without adding anything: the left is the shelf's
            // state (how many files, locked or not), the right is the footer's only action.
            HStack(spacing: ShelfScale.scaled(6)) {
                countLabel
                if !store.entries.isEmpty {
                    lockAllButton
                }
                Spacer(minLength: ShelfScale.scaled(8))
                clearButton
            }
            .padding(.horizontal, ShelfScale.scaled(14))
            .frame(height: ShelfScale.scaled(32))   // 32, not 36: on the shorter panel the old row took a fifth of it
            .overlay(alignment: .top) {
                // Hairline divider separating the footer from the card flow (anchor detail)
                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    // The line itself stays 1pt: a hairline should be the thinnest step on
                    // any screen, and scaling it up turns it into a thick edge that looks
                    // dirty. The margins at both ends scale as usual.
                    .frame(height: 1)
                    .padding(.horizontal, ShelfScale.scaled(12))
            }
        } else {
            // Bottom-edge shelf: the same two controls stand at the right end as a
            // narrow end-cap. 72 wide fits "100 items" at 11pt with room to spare;
            // stacking them keeps the shelf only as tall as one card.
            // Clear is likewise separated from the group above, but this axis does not use a
            // Spacer to fill: the end cap is only 72 wide and one card tall, and pushing Clear
            // to the very bottom leaves it hanging alone in the corner, no longer reading as
            // one footer with the count and the lock (seen in the 2026-08-26 renders; the
            // first version did exactly that). Keep a compact column instead, with one extra
            // step of spacing above Clear.
            VStack(spacing: ShelfScale.scaled(6)) {
                countLabel
                if !store.entries.isEmpty {
                    lockAllButton
                }
                clearButton
                    .padding(.top, ShelfScale.scaled(10))
            }
            .frame(width: ShelfScale.scaled(72))
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 1)
                    .padding(.vertical, ShelfScale.scaled(12))
            }
        }
    }
}

/// The landing: a card that has just arrived slides in through the shelf's open side at 70%
/// size and springs into its slot with one overshoot (2026-09-05; the direction reworked
/// 2026-09-06 from five candidates — see `ShelfMotion.entryOffset` for what it replaced and
/// why). Cards restored at launch, or seen before, appear in place with no motion.
///
/// Runs off `onAppear` rather than a SwiftUI transition because the first state must be
/// written without animation and animated one run-loop turn later — written in one turn they
/// merge and the card simply appears. It no longer needs a GeometryReader: the offset is a
/// constant along the docked axis, not a point that has to be compared with the card's frame.
private struct LandingEffect: ViewModifier {
    let entryID: UUID
    @ObservedObject var ui: ShelfUIState
    /// Which way the shelf flows, and therefore which side is its opening.
    let axis: Axis
    @State private var offset: CGSize = .zero
    @State private var scale: CGFloat = 1
    @State private var opacity: Double = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .offset(offset)
            .opacity(opacity)
            .onAppear {
                // Claim first, gate second. A claim left unspent would be picked up by whichever
                // cell SwiftUI builds next, and a card that has been aboard for minutes would
                // slide in for someone else's drop. Motion is only ever off under a probe, but
                // the ordering is load-bearing either way.
                let arrival = ui.claimLanding(for: entryID)
                guard ShelfMotion.enabled, arrival != .settled else { return }
                offset = arrival == .throughOpening ? ShelfMotion.entryOffset(axis: axis) : .zero
                scale = ShelfMotion.landStartScale
                opacity = 0
                DispatchQueue.main.async {
                    withAnimation(.spring(response: ShelfMotion.landResponse,
                                          dampingFraction: ShelfMotion.landDamping)) {
                        offset = .zero
                        scale = 1
                        opacity = 1
                    }
                }
            }
    }
}

/// A drop of a file already aboard: the card that holds it springs up and back once
/// (2026-09-25), where before nothing moved at all. Scale only — a ring would read as
/// "selected", and while a drag is over the shelf only the shelf's own highlight may light up.
private struct NudgeEffect: ViewModifier {
    let entryID: UUID
    @ObservedObject var ui: ShelfUIState
    @State private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .onChange(of: ui.nudge) { _, nudge in
                guard let nudge, nudge.id == entryID, ShelfMotion.enabled else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + nudge.delay) {
                    withAnimation(.easeOut(duration: ShelfMotion.nudgeRise)) { scale = ShelfMotion.nudgeScale }
                    DispatchQueue.main.asyncAfter(deadline: .now() + ShelfMotion.nudgeRise) {
                        withAnimation(.spring(response: ShelfMotion.nudgeResponse,
                                              dampingFraction: ShelfMotion.nudgeDamping)) { scale = 1 }
                    }
                }
            }
    }
}

/// How much of the list lies beyond the viewport on either side, in points. Leading is the
/// start of the flow (top of the upright shelf, left of the bar), trailing its end.
struct ScrollOverhang: Equatable {
    var leading: CGFloat
    var trailing: CGFloat
}

/// The list's content frame in the scroll view's space, kept where ONLY the fade mask
/// listens. Owned by `ShelfUIState` so it outlives any one view tree and a probe can read it.
@MainActor
final class ScrollEdgeModel: ObservableObject {
    @Published var contentFrame: CGRect = .zero
    /// The list's length along its axis once the panel has settled on its frame — see
    /// `ShelfContentView.overhang(...)` for why the mask needs it. Written by the panel.
    @Published var restingViewport: CGFloat = 0
    #if DEBUG
    /// On-screen evidence needs a "fade off" control shot of the SAME scroll position; this is
    /// the only way to get one now that the fade follows geometry instead of a flag. Off means
    /// both fades at zero length, not a different mask (see the mask for why).
    @Published var probeDisabled = false
    #endif
}

/// Both ends of the list fade in proportion to what is hidden past them (2026-09-07; the
/// first version faded only the far end, and only while the cards did not fit — which
/// parted ways with the truth as soon as the user scrolled to the end: the end was fully in
/// view and still fading, and the start, now cut off, was not).
///
/// The rule is one sentence: whichever side still has content out of view fades on that
/// side, and stops the moment there is nothing left there. `fadeLength(for:)` makes the
/// stop continuous rather than a snap.
///
/// Masks the LIST only, never the panel: the card has to dissolve into the glass, and
/// masking the whole sheet would punch a hole in it (the first render of this did exactly
/// that and looked like nothing at all).
private struct ScrollEdgeFadeMask: View {
    @ObservedObject var edges: ScrollEdgeModel
    let axis: Axis

    var body: some View {
        GeometryReader { geo in
            let overhang = ShelfContentView.overhang(contentFrame: edges.contentFrame,
                                                     viewport: geo.size, axis: axis,
                                                     restingViewport: edges.restingViewport)
            // The control shot keeps the SAME mask structure with both lengths at zero: a plain
            // opaque mask renders text through a different path (no font smoothing), and the
            // outlines of every file name would differ between the two shots.
            let lead = disabled ? 0 : ShelfContentView.fadeLength(for: overhang.leading)
            let trail = disabled ? 0 : ShelfContentView.fadeLength(for: overhang.trailing)
            if axis == .vertical {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0), .black],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: lead)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: trail)
                }
            } else {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0), .black],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: lead)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(0)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: trail)
                }
            }
        }
    }

    private var disabled: Bool {
        #if DEBUG
        return edges.probeDisabled
        #else
        return false
        #endif
    }
}
