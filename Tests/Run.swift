import Foundation
@main enum Checks {
    @MainActor static func main() async throws {
        setbuf(stdout,nil)
        try desktopChecks()
        print("Desktop checks passed")
        try voiceChecks()
        print("Voice checks passed")
        try await providerChecks()
        print("Provider checks passed")
        try await planChecks()
        print("Account, token, catalog and stream checks passed")
        try await sessionChecks()
        print("Session checks passed")
    }
}
