import AppKit
import KeyboardShortcuts
import SwiftUI

/// Live bridge between the SwiftUI controls and `SwoopSettings` (a plain static
/// store, so it publishes nothing by itself). Writes are filtered: re-reading on
/// appear must not spam the log with settings-changed lines that changed nothing.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var autoTrigger = SwoopSettings.autoTriggerEnabled {
        didSet {
            guard autoTrigger != SwoopSettings.autoTriggerEnabled else { return }
            SwoopSettings.autoTriggerEnabled = autoTrigger
        }
    }

    @Published var sensitivity = SwoopSettings.sensitivity {
        didSet {
            guard sensitivity != SwoopSettings.sensitivity else { return }
            SwoopSettings.sensitivity = sensitivity
        }
    }

    @Published var claimKeyboard = SwoopSettings.claimKeyboardOnSummon {
        didSet {
            guard claimKeyboard != SwoopSettings.claimKeyboardOnSummon else { return }
            SwoopSettings.claimKeyboardOnSummon = claimKeyboard
        }
    }

    @Published var tapOnCatch = SwoopSettings.tapOnCatch {
        didSet {
            guard tapOnCatch != SwoopSettings.tapOnCatch else { return }
            SwoopSettings.tapOnCatch = tapOnCatch
        }
    }

    /// Unlike the other three, this one has to tell the panel: the card flow
    /// direction is baked into the content view when it is built, and the frame
    /// lives on a different screen edge. Storing the value alone would leave the
    /// shelf upright on the right until the next launch.
    @Published var dockEdge = SwoopSettings.dockEdge {
        didSet {
            guard dockEdge != SwoopSettings.dockEdge else { return }
            SwoopSettings.dockEdge = dockEdge
            onDockEdgeChanged?()
        }
    }

    /// Set by whoever owns the panel (AppDelegate); nil until then.
    var onDockEdgeChanged: (() -> Void)?

    /// Launch-at-login is owned by the SYSTEM, not by us: the menu bar can change
    /// it, System Settings can change it, and macOS can decline to honour it at
    /// all. So it is never stored — only ever read back.
    @Published private(set) var launchState = LoginItem.state
    /// The last change was refused by macOS (not merely held for approval).
    @Published private(set) var launchRefused = false

    /// Re-read everything the outside world can change. Called every time the
    /// window is opened and every time the app comes forward — the window is
    /// built once and reused, so without this the launch-at-login row would keep
    /// showing whatever it showed the first time it was drawn (the 2026-08-02
    /// bug: ticked for something the system had not actually granted).
    func refresh() {
        autoTrigger = SwoopSettings.autoTriggerEnabled
        sensitivity = SwoopSettings.sensitivity
        claimKeyboard = SwoopSettings.claimKeyboardOnSummon
        tapOnCatch = SwoopSettings.tapOnCatch
        dockEdge = SwoopSettings.dockEdge
        launchState = LoginItem.state
        launchRefused = false
    }

    /// Show what the system DID, not what the click asked for.
    func setLaunchAtLogin(_ enabled: Bool) {
        launchState = LoginItem.set(enabled)
        launchRefused = LoginItem.lastRefusal != nil
    }
}

/// One screen, five blocks, grouped into two cards plus a footer. The anchor is
/// macOS System Settings: same control family, same row rhythm, same card
/// radius. No glass here on purpose — System Settings is opaque, and a
/// translucent settings sheet reads as grey plastic.
struct SettingsView: View {
    static let width: CGFloat = 520
    /// What the content WANTS. The window may hand back less when the screen
    /// cannot spare it — see `SettingsWindowController.contentHeight(on:)`.
    ///
    /// Measured, not guessed, and measured off the REAL window rather than off a
    /// picture of it (`-SwoopSettingsMeasure`, which reads the grouped Form's own
    /// document height out of the layout system). Rendering onto an over-tall
    /// canvas and reading the bottom edge off the pixels cannot answer this
    /// question at all: the About footer is pinned to the bottom and the Form
    /// swallows everything in between, so the content fills any canvas it is
    /// given and the answer comes back equal to the canvas every time
    /// (lesson from 2026-08-07).
    ///
    /// Two things move the number, and both are lines of text that wrap:
    ///
    /// · A second display adds the note about which screen brings the shelf out.
    ///   The window is built once, so this is sampled at creation; plugging a
    ///   display in while the window is open needs a close and re-open, same as
    ///   the line of text it accounts for.
    /// · The dock edge rewrites two paragraphs, and the bottom edge's version of
    ///   the multi-display note runs to two lines where the right edge's fits on
    ///   one — 14 points apart.
    ///
    /// Unlike the display count, the dock edge can change WHILE the window is
    /// open: that picker is in this very window. So the height covers the taller
    /// of the two edges rather than the current one, and clicking the segment
    /// never clips the paragraph underneath it. The cost is about 17 points of
    /// slack below the last card in the right-edge state, on multi-display
    /// machines only — cheaper than a settings window that grows as you click it.
    ///
    /// Measured content heights (2026-08-07, macOS 26, system text size), plus
    /// the 4-point grid the rest of the window sits on:
    ///
    ///     single display   right 694.5 · bottom 694.5  → 696
    ///     second display   right 714.5 · bottom 728.5  → 732
    ///
    /// Re-measured 2026-09-05 after the trackpad-tap row joined the first card (a bare
    /// toggle, no caption — every caption line is paid for on the laptop screen, where
    /// the Form is already clamped):
    ///
    ///     single display   right 732 · bottom 732  → 732
    ///     second display   right 780 · bottom 780  → 780
    ///
    /// The launch-at-login row is deliberately NOT covered: its "waiting for your
    /// approval" and "move it to Applications" forms each add about 20 points,
    /// and neither is a state the installed app rests in. Both degrade the way
    /// the window is built to degrade — the Form scrolls, the version line stays.
    static var preferredHeight: CGFloat { SwoopSettings.showsMultiDisplayNote ? 780 : 732 }

    /// The height actually granted. Squeezed, the grouped Form scrolls while the
    /// About footer stays pinned to the bottom, so the version line is never the
    /// thing that gets cut.
    var height: CGFloat = SettingsView.preferredHeight

    /// Owned by the window controller, not by the view: the window is created
    /// once and reused, and the controller is the only thing that knows when it
    /// is being shown again and therefore needs re-reading from the system.
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    // The recorder's control is 25.5pt tall against a switch's
                    // 16.5, and the grouped Form hands the whole difference to
                    // the space BELOW it: the capsule sat 5pt from the top of
                    // the card and 9.75pt from the divider, almost touching the
                    // top corner.
                    //
                    // Top only — symmetric padding cannot fix an off-centre gap
                    // (pushing both sides out by 3 left the 4.75pt difference
                    // exactly where it was; measured). The
                    // row stays taller than the switch rows below it, which is
                    // correct: a 25.5pt control belongs in a taller row.
                    KeyboardShortcuts.Recorder("Summon shortcut", name: .toggleShelf)
                        .padding(.top, 5)

                    launchAtLoginRow
                    // The caption belongs to THIS toggle, so it has to share the
                    // row with it. Left as a sibling of the Section, the grouped
                    // Form draws a divider above it and promotes it to a fourth
                    // row — reading as a note on the whole card, where "space
                    // previews the first card" makes no sense next to "launch at
                    // login" (2026-07-31).
                    // spacing 6, matching the trigger card: at 4 the caption sat
                    // so close it read as the label wrapping rather than as a
                    // note.
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Take the keyboard when I summon the shelf", isOn: $model.claimKeyboard)
                        caption("Space previews the first card right away and ⌘A selects all — "
                                + "but your typing cursor leaves whatever you were writing in. "
                                + "An empty shelf never takes the keyboard.")
                    }
                    // No caption on purpose: the label already says when and what, a trackpad
                    // without Force Touch simply stays silent, and every caption line here is
                    // paid for on the laptop screen, where the Form is already at its limit.
                    Toggle("Tap the trackpad when a drag reaches the shelf", isOn: $model.tapOnCatch)
                }
                TriggerRuleSection(autoTrigger: $model.autoTrigger,
                                   sensitivity: $model.sensitivity,
                                   dockEdge: $model.dockEdge)
            }
            .formStyle(.grouped)

            about
        }
        .frame(width: Self.width, height: height)
        // The About footer sits OUTSIDE the Form, and a bare SwiftUI stack paints
        // nothing — so that strip had no background of its own and depended
        // entirely on the window's backing. In dark mode it came out white with
        // white-on-white text (caught 2026-07-31 by snapshotting the real
        // window; the offline render had painted this background itself and hid
        // the problem). Paint it explicitly: same colour the grouped Form uses,
        // so nothing changes visually, but the view no longer relies on whatever
        // is behind it.
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.refresh() }
    }

    /// The switch reflects the SYSTEM, never the click. macOS can accept the
    /// request and still hold it for the user's approval, and in that state a
    /// plain tick would be a lie — so the row says so and offers the one place
    /// the approval can actually be given.
    @ViewBuilder private var launchAtLoginRow: some View {
        let awaiting = model.launchState == .awaitingApproval
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Launch at login", isOn: Binding(
                get: { model.launchState.isOn },
                set: { model.setLaunchAtLogin($0) }
            ))
            .disabled(model.launchState == .unavailable)

            if awaiting || model.launchRefused {
                // Same one-line shape for both, so the window's measured height still holds.
                HStack(spacing: 8) {
                    Text(awaiting ? "macOS is holding this until you allow it." : "macOS did not accept this.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button("Open Login Items") { LoginItem.openSystemSettings() }
                        .font(.system(size: 11))
                        .buttonStyle(.link)
                }
            } else if model.launchState == .unavailable {
                caption("Move Swoop to your Applications folder and this becomes available.")
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var about: some View {
        VStack(spacing: 3) {
            // Swoop's icon is a pale glass shelf, and on the light window
            // background its outer shell measures 1.14:1 — the shell dissolves
            // and the user is left looking at two floating blue bars (measured
            // 2026-07-31). Same remedy the shelf itself uses for dark-on-dark
            // (the hairline rule): a faint rounded outline, which stays
            // invisible-but-present in dark mode where the icon already reads at
            // 16.7:1. The screenshot check had covered the diagram for this and missed the
            // icon, which was the one place that actually failed.
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 28, height: 28)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                )
            Text("Swoop")
                .font(.system(size: 15, weight: .semibold))
            Text(versionLine)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        // Asymmetric on purpose: the grouped Form leaves its own generous margin
        // below the last card, so an even 16/16 here left the block slumped
        // against the bottom of the window. 4/28 evens out what THIS view
        // controls. (The gap above the footer still measures larger than the one
        // below — the Form's own bottom margin is bigger than first assumed, and
        // it is not ours to set. Left as is rather than fought.)
        .padding(.top, 4)
        .padding(.bottom, 28)
    }

    /// Read from the bundle, never hard-coded — a stale version string in the
    /// About block is the kind of thing that survives three releases unnoticed.
    /// No "Check for Updates" button: Sparkle was pulled out of the project until
    /// a later release, and a button that cannot work is worse than no button.
    private var versionLine: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "Version \(short) (\(build))"
    }
}
