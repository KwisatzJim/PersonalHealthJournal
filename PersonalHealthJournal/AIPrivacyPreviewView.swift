import SwiftUI

struct AIPrivacyPreviewView: View {
    let request: AIRequestDraft
    let isContinuing: Bool
    let onContinue: (AIRoutingDecision) -> Void
    @State private var showsExactPayload = false
    @State private var plannedRoute: AIRoutingDecision?

    init(
        request: AIRequestDraft,
        isContinuing: Bool,
        analysisLevel: AIAnalysisLevel = .automatic,
        onContinue: @escaping (AIRoutingDecision) -> Void
    ) {
        self.request = request
        self.isContinuing = isContinuing
        self.onContinue = onContinue
        _plannedRoute = State(initialValue: AIRequestRoutingPreview.decision(
            for: request,
            analysisLevel: analysisLevel
        ))
    }

    var body: some View {
        if let plannedRoute {
            Section("Planned Processing") {
                Label(
                    plannedRoute.tier.label,
                    systemImage: plannedRoute.tier == .onDeviceApple ? "apple.intelligence" : "iphone"
                )
                Text(plannedRoute.reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if plannedRoute.tier == .chatGPT {
                    Label("Information would leave Apple's environment.", systemImage: "network")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        }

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
                guard let plannedRoute else { return }
                onContinue(plannedRoute)
            }
            .disabled(isContinuing || plannedRoute == nil)
            .frame(maxWidth: .infinity)
        } footer: {
            Text("Continue is required for every AI request. There is no option to skip this preview.")
        }
    }
}
