import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Persistence

@Suite("Profiles: list, file and folders")
struct ProfileStoreTests {
    @Test("Without profiles.json: exactly one profile, name from the database or “Profile 1”")
    func standardList() throws {
        let fromDatabase = ProfileList.standard(mainName: "  Robin ")
        #expect(fromDatabase.profiles.count == 1)
        #expect(fromDatabase.main.name == "Robin")
        #expect(fromDatabase.selectedID == ProfileList.mainID)
        #expect(fromDatabase.askOnLaunch)
        #expect(ProfileList.standard(mainName: nil).main.name == "Profile 1")
        #expect(ProfileList.standard(mainName: "   ").main.name == "Profile 1")
    }

    @Test("Names are trimmed, must not be empty or duplicate; at most 5 profiles")
    func validation() throws {
        var list = ProfileList.standard(mainName: "Robin")
        let anna = try list.add(name: "  Anna ")
        #expect(anna.name == "Anna")
        #expect(throws: ProfileError.emptyName) { try list.add(name: " \n ") }
        #expect(throws: ProfileError.duplicateName("anna")) { try list.add(name: "anna") }
        // Renaming to your own name (different spelling) is allowed.
        try list.rename(anna.id, to: "ANNA")
        #expect(list.profile(anna.id)?.name == "ANNA")
        #expect(throws: ProfileError.duplicateName("Robin")) { try list.rename(anna.id, to: "Robin") }
        for name in ["B", "C", "D"] { try list.add(name: name) }
        #expect(list.profiles.count == 5)
        #expect(!list.canAddProfile)
        #expect(throws: ProfileError.limitReached) { try list.add(name: "E") }
    }

    @Test("The first profile can't be deleted; if the deleted one was selected, the first applies")
    func removeAndSelect() throws {
        var list = ProfileList.standard(mainName: nil)
        let anna = try list.add(name: "Anna")
        try list.select(anna.id)
        #expect(list.selected.id == anna.id)
        #expect(throws: ProfileError.mainProfileCannotBeDeleted) { try list.remove(ProfileList.mainID) }
        try list.remove(anna.id)
        #expect(list.selectedID == ProfileList.mainID)
        #expect(throws: ProfileError.unknownProfile(anna.id)) { try list.select(anna.id) }
    }

    @Test("Saving and loading; missing file → nil")
    func roundTrip() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = ProfileStore(rootLayout: StorageLayout(rootDirectory: dir))
            #expect(try store.load() == nil)
            var list = ProfileList.standard(mainName: "Robin", createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            let anna = try list.add(name: "Anna", avatar: .symbol("music.note", .berry),
                                    now: Date(timeIntervalSince1970: 1_800_000_100))
            try list.setAvatar(.image, for: ProfileList.mainID)
            try list.select(anna.id)
            list.askOnLaunch = false
            try store.save(list)
            #expect(try store.load() == list)
        }
    }

    @Test("Tolerant reading: invalid IDs are dropped, first profile always in front, unknown selection → first")
    func tolerantDecoding() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = ProfileStore(rootLayout: StorageLayout(rootDirectory: dir))
            let uuid = UUID().uuidString
            let json = """
                {"version": 7, "selectedID": "../../evil",
                 "profiles": [
                   {"id": "\(uuid)", "name": "Anna", "avatar": {"kind": "symbol", "symbol": "star.fill", "color": "neonpink"},
                    "createdAt": "2026-11-28T10:00:00Z"},
                   {"id": "../../evil", "name": "X", "avatar": {"kind": "image"}, "createdAt": "2026-11-28T10:00:00Z"},
                   {"id": "\(uuid)", "name": "Duplicate", "avatar": {"kind": "image"}, "createdAt": "2026-11-28T10:00:00Z"},
                   {"id": "main", "name": "  ", "avatar": {"kind": "unknown"}, "createdAt": "2026-11-28T10:00:00Z"}
                 ]}
                """
            try Data(json.utf8).write(to: store.fileURL)
            let list = try #require(try store.load())
            #expect(list.profiles.map(\.id) == [ProfileList.mainID, uuid])
            #expect(list.main.name == "Profile 1")
            #expect(list.profiles[1].avatar == .symbol("star.fill", .teal))
            #expect(list.selectedID == ProfileList.mainID)
            #expect(list.askOnLaunch)

            try Data("not json".utf8).write(to: store.fileURL)
            #expect(throws: (any Error).self) { try store.load() }
            // At startup: put aside instead of overwriting, continue only with the first profile.
            let launch = store.loadForLaunch(now: try TestSupport.date(2026, 11, 28, 21, 0))
            #expect(launch.list == nil)
            let aside = try #require(launch.setAside)
            #expect(aside.lastPathComponent.hasPrefix("profiles-unreadable-2026-11-2"))
            #expect(aside.pathExtension == "json")
            #expect(try Data(contentsOf: aside) == Data("not json".utf8))
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        }
    }

    @Test("Folders: first profile = data folder, others under Profile/<UUID>, calibration always shared")
    func layouts() throws {
        let root = URL(fileURLWithPath: "/tmp/Pianostride-Layout-Test", isDirectory: true)
        let store = ProfileStore(rootLayout: StorageLayout(rootDirectory: root))
        #expect(store.layout(for: ProfileList.mainID) == store.rootLayout)
        let id = UUID().uuidString
        let other = store.layout(for: id)
        #expect(other.rootDirectory.path == root.appendingPathComponent("Profile/\(id)").path)
        #expect(other.databaseURL.path == root.appendingPathComponent("Profile/\(id)/tastenweg.sqlite").path)
        #expect(other.libraryDirectory.path == root.appendingPathComponent("Profile/\(id)/Library").path)
        #expect(other.calibrationDirectory.path == root.appendingPathComponent("Calibration").path)
        #expect(store.avatarURL(for: ProfileList.mainID)?.lastPathComponent == "avatar-main.png")
        #expect(store.avatarURL(for: id)?.path == root.appendingPathComponent("Profile/\(id)/avatar.png").path)
        // Unallowed license plates will never become a path.
        #expect(store.directory(for: "../x") == nil)
        #expect(store.layout(for: "../x") == store.rootLayout)
    }

    @Test("Profile picture: as PNG with at most 512 pixels edge length in the profile folder")
    func avatarImport() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = ProfileStore(rootLayout: StorageLayout(rootDirectory: dir.appendingPathComponent("Data")))
            let source = dir.appendingPathComponent("photo.png")
            try Self.writePNG(width: 1200, height: 800, to: source)
            let id = UUID().uuidString
            try store.importAvatarImage(from: source, for: id)
            let target = try #require(store.avatarURL(for: id))
            let image = try #require(CGImageSourceCreateWithURL(target as CFURL, nil))
            #expect(CGImageSourceGetType(image) as String? == UTType.png.identifier)
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
            #expect(props[kCGImagePropertyPixelWidth] as? Int == 512)
            #expect((341...342).contains(props[kCGImagePropertyPixelHeight] as? Int ?? 0))
            // Replacement also works if there is already an image; no image → understandable error.
            try store.importAvatarImage(from: source, for: id)
            try Data("not an image".utf8).write(to: dir.appendingPathComponent("broken.png"))
            #expect(throws: ProfileError.unreadableImage) {
                try store.importAvatarImage(from: dir.appendingPathComponent("broken.png"), for: id)
            }
            store.removeAvatarImage(for: id)
            #expect(!FileManager.default.fileExists(atPath: target.path))
        }
    }

    static func writePNG(width: Int, height: Int, to url: URL) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

@Suite("Profiles: UserDefaults keys per profile")
struct ProfileDefaultsKeysTests {
    @Test("The first profile keeps the old keys, others get a prefix")
    func mapping() {
        #expect(ProfileDefaultsKeys.key("learning.lessonExtras", profileID: ProfileList.mainID) == "learning.lessonExtras")
        #expect(ProfileDefaultsKeys.key("learning.lessonExtras", profileID: "ABC") == "profile.ABC.learning.lessonExtras")
    }

    @Test("Finding the keys of a profile: fixed ones, per piece, and never those of the device or other profiles")
    func ownedKeys() {
        let all = ["learning.lessonExtras", "library.guided.p1.v1", "settings.appearance", "inputProfile",
                   "profile.A.learning.lessonExtras", "profile.A.library.guided.p1.v1", "profile.B.training.earLevel"]
        let main = ProfileDefaultsKeys.keys(ofProfile: ProfileList.mainID, baseKeys: ["learning.lessonExtras", "training.earLevel"],
                                            basePrefixes: ["library.guided."], in: all)
        #expect(main == ["learning.lessonExtras", "library.guided.p1.v1"])
        let a = ProfileDefaultsKeys.keys(ofProfile: "A", baseKeys: [], basePrefixes: [], in: all)
        #expect(a == ["profile.A.learning.lessonExtras", "profile.A.library.guided.p1.v1"])
    }

    @Test("Restoring: only learning-state keys of known profiles, no device settings")
    func restoredKeysAreFiltered() {
        let ids: Set<String> = [ProfileList.mainID, "A"]
        let check = { (key: String) in
            ProfileDefaultsKeys.isProfileKey(key, of: ids, baseKeys: ["learning.lessonExtras"], basePrefixes: ["library.guided."])
        }
        #expect(check("learning.lessonExtras"))
        #expect(check("library.guided.p1.v1"))
        #expect(check("profile.A.learning.lessonExtras"))
        #expect(check("profile.A.library.guided.p1.v1"))
        #expect(!check("settings.appearance"))
        #expect(!check("profile.A.settings.appearance"))
        #expect(!check("profile.B.learning.lessonExtras"))
        #expect(!ProfileDefaultsKeys.isProfileKey("learning.lessonExtras", of: ["A"], baseKeys: ["learning.lessonExtras"],
                                                  basePrefixes: []))
    }
}
