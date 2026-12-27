import SwiftUI

/// The Apply and Discard row every painter shares (Govee segments, Luna,
/// Nanoleaf panels), so the same three things are true on every light page:
/// Apply is the only thing that puts a draft on the light, Discard asks and
/// then drops it, and leaving any other way keeps it for next time.
struct LightDraftBar: View {
    let hasDraft: Bool
    var canApply: Bool = true
    let applyTitle: String
    let note: String
    let apply: () -> Void
    let discard: () -> Void

    @State private var confirmingDiscard: Bool = false

    static let keepsDraftNote = "Leaving this page keeps the draft and sends nothing."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(hasDraft ? "Draft \u{00B7} not on the light" : "No unapplied changes",
                  systemImage: hasDraft ? "pencil.circle" : "checkmark.circle")
                .font(.polarUI(13, weight: .semibold))
                .foregroundStyle(hasDraft ? Polar.pending : Polar.meter)
            Text(hasDraft ? "\(note) \(Self.keepsDraftNote)" : note)
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
            PolarToolRow(spacing: PolarSpacing.sm) {
                Button("Discard draft") { confirmingDiscard = true }
                    .buttonStyle(PolarButtonStyle(kind: .quiet))
                    .disabled(!hasDraft)
                    .accessibilityHint("Asks first. The light is not changed.")
                Button(applyTitle, action: apply)
                    .buttonStyle(PolarButtonStyle(kind: .prominent))
                    .disabled(!canApply)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog("Discard this draft?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard draft", role: .destructive, action: discard)
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("The draft goes back to the last applied layout. This can\u{2019}t be undone.")
        }
    }
}
