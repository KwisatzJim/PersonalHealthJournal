import SwiftUI

struct AIPrivacyPreviewView: View {
    let request: AIRequestDraft
    let isContinuing: Bool
    let onContinue: () -> Void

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

        Section("Exact Request Payload") {
            Text(request.privacyPreview)
                .font(.caption.monospaced())
                .textSelection(.enabled)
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
