import SwiftUI

struct AIPrivacyPreviewView: View {
    let request: AIRequestDraft
    let isContinuing: Bool
    let onContinue: () -> Void
    @State private var showsExactPayload = false

    var body: some View {
        Section {
            Text("Review everything this AI request will include before continuing.")

            ForEach(request.privacyDisclosure.included, id: \.self) { category in
                Label(category, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.primary, .green)
            }
        } header: {
            Text("This Request Includes")
        }

        Section("Sensitive Categories") {
            LabeledContent("Journal text", value: request.privacyDisclosure.journalTextIncluded ? "Included" : "Not included")
            LabeledContent("Raw Apple Health measurements", value: request.privacyDisclosure.rawAppleHealthIncluded ? "Included" : "Not included")
        }

        Section {
            ForEach(request.privacyDisclosure.excluded, id: \.self) { category in
                Label(category, systemImage: "xmark.circle")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Not Included")
        }

        Section {
            DisclosureGroup(isExpanded: $showsExactPayload) {
                Text(request.privacyPreview)
                    .font(.footnote.monospaced())
                    .lineSpacing(4)
                    .padding(.vertical, 8)
                    .textSelection(.enabled)
            } label: {
                Label("Exact Request Payload", systemImage: "doc.plaintext")
            }
        } footer: {
            Text("Optional: expand this section to inspect the complete request.")
        }

        Section {
            Button(isContinuing ? "Continuing…" : "Continue") {
                onContinue()
            }
            .disabled(isContinuing)
            .frame(maxWidth: .infinity)
        } footer: {
            Text("Continue is required for every AI request. There is no option to skip this preview.")
        }
    }
}
