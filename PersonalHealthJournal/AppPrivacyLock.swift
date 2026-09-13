import LocalAuthentication
import SwiftUI

struct BiometricAvailability: Equatable {
    let isAvailable: Bool
    let name: String
    let message: String
}

enum BiometricAuthenticationOutcome: Equatable {
    case success
    case failure(String)
}

protocol BiometricAuthenticating {
    func availability() -> BiometricAvailability
    func authenticate(reason: String) async -> BiometricAuthenticationOutcome
}

struct SystemBiometricAuthenticator: BiometricAuthenticating {
    func availability() -> BiometricAvailability {
        let context = LAContext()
        var error: NSError?
        let canAuthenticate = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        let name = switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        case .none: "Biometric authentication"
        @unknown default: "Biometric authentication"
        }
        let message = canAuthenticate
            ? "\(name) is available on this device."
            : Self.message(for: error)
        return BiometricAvailability(isAvailable: canAuthenticate, name: name, message: message)
    }

    func authenticate(reason: String) async -> BiometricAuthenticationOutcome {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .failure(Self.message(for: error))
        }

        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, error in
                if success {
                    continuation.resume(returning: .success)
                } else {
                    continuation.resume(returning: .failure(Self.message(for: error as NSError?)))
                }
            }
        }
    }

    private static func message(for error: NSError?) -> String {
        switch error?.code {
        case LAError.biometryNotAvailable.rawValue:
            "Biometric authentication is not available on this device."
        case LAError.biometryNotEnrolled.rawValue:
            "Set up Face ID or Touch ID in Settings before enabling the app lock."
        case LAError.biometryLockout.rawValue:
            "Biometric authentication is temporarily locked. Unlock the iPhone with its passcode, then try again."
        case LAError.userCancel.rawValue, LAError.systemCancel.rawValue, LAError.appCancel.rawValue:
            "Authentication was cancelled."
        case LAError.authenticationFailed.rawValue:
            "Face ID or Touch ID did not recognize you."
        default:
            "Biometric authentication could not be completed."
        }
    }
}

@MainActor
final class AppLockController: ObservableObject {
    @Published private(set) var isUnlocked: Bool
    @Published private(set) var isAuthenticating = false
    @Published private(set) var message: String?

    private let authenticator: BiometricAuthenticating

    init(
        initiallyLocked: Bool,
        authenticator: BiometricAuthenticating = SystemBiometricAuthenticator()
    ) {
        isUnlocked = !initiallyLocked
        self.authenticator = authenticator
    }

    func availability() -> BiometricAvailability {
        authenticator.availability()
    }

    func lock() {
        isUnlocked = false
        message = nil
    }

    @discardableResult
    func authenticate() async -> Bool {
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        let outcome = await authenticator.authenticate(
            reason: "Unlock your Personal Health Journal."
        )
        isAuthenticating = false

        switch outcome {
        case .success:
            isUnlocked = true
            message = nil
            return true
        case let .failure(reason):
            isUnlocked = false
            message = reason
            return false
        }
    }
}

struct AppPrivacyGate<Content: View>: View {
    @AppStorage("requireFaceIDToOpenApp") private var requiresBiometrics = false
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var controller: AppLockController
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if requiresBiometrics && !controller.isUnlocked {
                lockScreen
            } else {
                content()
            }
        }
        .onAppear {
            if requiresBiometrics && !controller.isUnlocked { authenticate() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && requiresBiometrics {
                controller.lock()
            } else if phase == .active && requiresBiometrics && !controller.isUnlocked {
                authenticate()
            }
        }
    }

    private var lockScreen: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 54))
                .foregroundStyle(.tint)
            Text("Personal Health Journal Locked")
                .font(.title2.bold())
            if let message = controller.message {
                Text(message)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            Button(controller.isAuthenticating ? "Authenticating…" : "Unlock") {
                authenticate()
            }
            .buttonStyle(.borderedProminent)
            .disabled(controller.isAuthenticating)
        }
        .padding(32)
    }

    private func authenticate() {
        Task { await controller.authenticate() }
    }
}
