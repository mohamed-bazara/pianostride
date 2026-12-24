import Foundation
import Testing
@testable import Persistence

@Suite("Profiles: choice at launch")
struct ProfileLaunchTests {
    private let args = ["/Applications/Pianostride.app/Contents/MacOS/Pianostride"]

    @Test("Only with several profiles and “Ask at launch”, never directly after a choice")
    func shouldAsk() throws {
        var list = ProfileList.standard(mainName: "Robin")
        #expect(!ProfileLaunch.shouldAsk(list: nil, arguments: args))
        #expect(!ProfileLaunch.shouldAsk(list: list, arguments: args), "one profile: straight into the app")

        try list.add(name: "Lena")
        #expect(ProfileLaunch.shouldAsk(list: list, arguments: args))
        #expect(!ProfileLaunch.shouldAsk(list: list, arguments: args + ProfileLaunch.relaunchArguments),
                "A relaunch after a choice doesn't ask again (fallback launch argument)")

        list.askOnLaunch = false
        #expect(!ProfileLaunch.shouldAsk(list: list, arguments: args))
    }

    @Test("A fresh marker (< 60 s) means: profile already chosen – even without the launch argument (sandbox)")
    func freshMarker() throws {
        var list = ProfileList.standard(mainName: "Robin")
        try list.add(name: "Lena")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let t = now.timeIntervalSince1970
        #expect(!ProfileLaunch.shouldAsk(list: list, arguments: args, chosenAt: t - 2, now: now))
        #expect(!ProfileLaunch.shouldAsk(list: list, arguments: args, chosenAt: t - 59, now: now))
        #expect(ProfileLaunch.shouldAsk(list: list, arguments: args, chosenAt: t - 60, now: now), "too old")
        #expect(ProfileLaunch.shouldAsk(list: list, arguments: args, chosenAt: t - 3600, now: now))
        #expect(ProfileLaunch.shouldAsk(list: list, arguments: args, chosenAt: t + 600, now: now), "Clock changed")
        #expect(ProfileLaunch.shouldAsk(list: list, arguments: args, chosenAt: nil, now: now))
        list.askOnLaunch = false
        #expect(!ProfileLaunch.shouldAsk(list: list, arguments: args, chosenAt: nil, now: now))
    }

    @Test("The marker is valid exactly once: reading deletes it")
    func consumeOnce() throws {
        let suite = "ProfileLaunchTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        #expect(ProfileLaunch.consumeMarker(in: defaults) == nil)
        ProfileLaunch.setMarker(in: defaults, now: now)
        let first = ProfileLaunch.consumeMarker(in: defaults)
        #expect(first == now.timeIntervalSince1970)
        #expect(ProfileLaunch.isFresh(chosenAt: first, now: now.addingTimeInterval(3)))
        #expect(ProfileLaunch.consumeMarker(in: defaults) == nil, "the second launch asks again")
        ProfileLaunch.setMarker(in: defaults, now: now)
        ProfileLaunch.clearMarker(in: defaults)
        #expect(ProfileLaunch.consumeMarker(in: defaults) == nil)
    }
}
