#if DEBUG && targetEnvironment(simulator)
import Foundation
import GitTokCore

/// Fixed synthetic historical bytes, admitted only into an empty isolated UI-test suite.
enum ProfileFixtureSeed {
    static func installIfRequested(defaults: UserDefaults, owner: PreferenceOwner) {
        let env = ProcessInfo.processInfo.environment
        guard owner == .guest,
              let simulator = env["SIMULATOR_UDID"], UUID(uuidString: simulator) != nil,
              env["GITTOK_OFFLINE_RUN"] == simulator, env["GITTOK_AUTH_DISABLED"] == "1",
              let id = env["GITTOK_PROFILE_FIXTURE_ID"], UUID(uuidString: id) != nil,
              env["GITTOK_PREFERENCES_SUITE"] == "dev.gittok.profile-ui." + id,
              env["GITTOK_BASE_URL"] == "http://127.0.0.1:18580/gittok/profile-policy",
              defaults.object(forKey: "gittok.folio.preferences.v1") == nil,
              defaults.object(forKey: "gittok.folio.preferences.v2.guest") == nil else { return }
        let bytes: String
        switch env["GITTOK_PROFILE_FIXTURE"] {
        case "deferred": bytes = #"{"saved":[{"description":"Saved evidence","githubId":42,"kind":"library","id":"o\/r","sections":[{"title":"How it works","kind":"source","claims":[{"source":{"lines":"12-18","kind":"file","ref":"src\/main.go"},"id":"c1","additionalSources":[{"lines":"1-3","kind":"file","ref":"go.mod"}],"evidenceStatus":"supported","explanation":"Calls the handler.","label":"Entry","excerpt":"func main()"}]}],"githubUrl":"https:\/\/github.com\/o\/r","slug":"o\/r","owner":"o","name":"r"}],"profile":{"domains":["Mobile","Library","Local-first","Backend","Open source","Custom saved value"],"knownTechnologies":["Go","C++","React","Zig"],"learningTechnologies":["GO","Rust","SwiftUI","C#"],"goal":"firstContribution"},"onboardingVersion":1,"disposition":"completed"}"#
        case "draft": bytes = #"{"draft":{"step":4,"profile":{"knownTechnologies":["Go","C++","React","Zig"],"learningTechnologies":["GO","Rust","SwiftUI","C#"],"domains":["Mobile","Library","Local-first","Backend","Open source","Custom saved value"]}},"saved":[{"description":"Saved evidence","githubId":42,"kind":"library","id":"o\/r","sections":[{"title":"How it works","kind":"source","claims":[{"source":{"lines":"12-18","kind":"file","ref":"src\/main.go"},"id":"c1","additionalSources":[{"lines":"1-3","kind":"file","ref":"go.mod"}],"evidenceStatus":"supported","explanation":"Calls the handler.","label":"Entry","excerpt":"func main()"}]}],"githubUrl":"https:\/\/github.com\/o\/r","slug":"o\/r","owner":"o","name":"r"}],"profile":{"domains":[],"knownTechnologies":["Python"],"learningTechnologies":[],"goal":"findCommunity"},"onboardingVersion":1,"disposition":"completed"}"#
        default: return
        }
        defaults.set(Data(bytes.utf8), forKey: "gittok.folio.preferences.v2.guest")
    }
}
#endif
