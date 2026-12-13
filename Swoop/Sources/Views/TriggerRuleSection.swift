import AppKit
import SwiftUI

/// The one block of the settings screen that carries behavior parameters:
/// the master switch, the sensitivity tiers, and the picture explaining them.
///
/// Kept free of SPM dependencies (unlike the shortcut recorder and the
/// launch-at-login toggle) so the offline render script can compile the REAL
/// view for the screenshot check instead of a look-alike copy.
struct TriggerRuleSection: View {
    @Binding var autoTrigger: Bool
    @Binding var sensitivity: SwoopSettings.Sensitivity
    @Binding var dockEdge: SwoopSettings.DockEdge

    var body: some View {
        // "Where and when", not just "when": since 2026-08-07 the first row in
        // this card answers where the shelf lives, and a heading that promises
        // timing with a position control directly under it contradicts itself on
        // the first line the user reads (2026-08-08).
        Section("Where and when the shelf appears") {
            // Placed above the master switch: it answers "where does it live",
            // which the rest of this section then explains the timing of.
            Picker(selection: $dockEdge) {
                Text("Right edge").tag(SwoopSettings.DockEdge.right)
                Text("Bottom edge").tag(SwoopSettings.DockEdge.bottom)
            } label: {
                Text("Shelf position")
            }
            .pickerStyle(.segmented)

            Toggle("Slide in automatically while I drag files", isOn: $autoTrigger)

            // The label is spelled out and dimmed by hand. With the string form
            // (`Picker("Sensitivity", …)`) the grouped Form hoists the title
            // into the leading column and `.disabled` never reaches it: with the
            // master switch off, the word "Sensitivity" stayed full black while
            // the segments beside it greyed out — half a row disabled, half not
            // (measured on the pixels, 2026-07-31: label 38 in both states, the
            // segment text 31 → 158).
            Picker(selection: $sensitivity) {
                Text("Sensitive").tag(SwoopSettings.Sensitivity.sensitive)
                Text("Standard").tag(SwoopSettings.Sensitivity.standard)
                Text("Strict").tag(SwoopSettings.Sensitivity.strict)
            } label: {
                Text("Sensitivity")
                    .foregroundStyle(autoTrigger ? Color.primary : Color.secondary)
            }
            .pickerStyle(.segmented)
            .disabled(!autoTrigger)

            // Picture and words are ONE explanation, so they share a row. Left
            // as siblings of the Section, the grouped Form draws a divider
            // between them and the caption reads as a separate setting
            // (2026-07-31 — same fault as the first card's caption).
            VStack(alignment: .leading, spacing: 6) {
                TriggerDiagram(level: sensitivity, enabled: autoTrigger, edge: dockEdge)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)

                // No units, no jargon: nothing here names a distance, a
                // threshold or a detection zone (rule since 2026-07-31). Four things
                // this wording has to get right:
                //  · "the shelf" throughout — nothing else in the window calls
                //    it "Swoop", and one object must not have two names.
                //  · it names the shaded band. The picture's biggest, bluest
                //    object went unexplained, while the text called a strip
                //    covering nearly a third of the screen "the right edge".
                //  · "moved far enough from where you picked the file up", not
                //    "covered some ground": the rule measures the straight line
                //    back to the pick-up point, so circling in place never
                //    qualifies.
                //  · "With this on": with the switch off, the sentence would be
                //    asserting behaviour that is not happening.
                Text("With this on, the shelf slides in once your drag reaches the shaded "
                     + (dockEdge == .right ? "band down the right side" : "band along the bottom")
                     + " — and only after you have moved far enough "
                     + "from where you picked the file up. Sensitive asks for the shortest "
                     + "move, Strict the longest. "
                     + (dockEdge == .right ? "Top and bottom" : "Both bottom corners")
                     + " stay clear, so Hot Corners keep working.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Shown only when it is actually true. On a dual-screen Mac, without
                // this line the window would be describing behaviour that never
                // happens on half the setup.
                //
                // The rule since 2026-08-13 (checked again 2026-08-16) is the same on
                // both edges: the shelf lives on the main display and nowhere else.
                // The reason is not symmetry — it is that the user is sometimes not
                // looking at the second screen, and a shelf that opened over there
                // leaves them hunting for somewhere to let go on the screen they ARE
                // watching.
                // Both edges of the main display are therefore walls for this app,
                // even when another screen sits immediately beyond one of them.
                if SwoopSettings.showsMultiDisplayNote {
                    // The two edges genuinely differ and the copy has to say so. The
                    // right edge is an unconditional wall (DragMonitor forces
                    // hasNeighborBeyondEdge = false for it), because the display to the
                    // right is where the shelf is being kept out of. The bottom edge
                    // still defers to a real neighbour below: there, crossing down IS
                    // just moving to the next screen, so arming would fire on a pass-
                    // through. A first draft of this string said "stays a wall" for both
                    // and was wrong on the bottom half (caught 2026-08-17).
                    Text("You have more than one display: the shelf only comes out on the "
                         + "main display — the one with the menu bar. "
                         + (dockEdge == .right
                            ? "Its right edge stays a wall even when another screen sits beyond it."
                            : "Its bottom edge works unless another display sits directly below it."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
