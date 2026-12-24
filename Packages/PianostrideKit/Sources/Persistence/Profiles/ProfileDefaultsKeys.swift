import Foundation

/// UserDefaults key for values that belong to each profile (learning-state-like values outside the database,
/// such as "locked" flags or training levels).
///
/// Why does the first profile keep the old keys? This way, nothing needs to be moved: The existing values are
/// the same as those of the first profile without any migration, and an older app version would still find
/// them. Additional profiles will receive a prefix with their identifier—this way, all their values can be
/// found when deleting them.
public enum ProfileDefaultsKeys {
    /// First profile → `base`, otherwise `profile.<id>.<base>`.
    public static func key(_ base: String, profileID: String) -> String {
        profileID == ProfileList.mainID ? base : "\(prefix(of: profileID))\(base)"
    }

    /// Prefix of all keys of another profile.
    public static func prefix(of profileID: String) -> String { "profile.\(profileID)." }

    /// Which of the existing keys (`allKeys`, e.g. `dictionaryRepresentation().keys`) belong to the profile?
    /// First profile: the fixed `baseKeys` and everything that starts with one of the `basePrefixes` (keys
    /// per piece); other profiles: everything with their prefix.
    public static func keys(ofProfile profileID: String, baseKeys: Set<String>, basePrefixes: [String],
                            in allKeys: some Sequence<String>) -> [String] {
        let matches: (String) -> Bool
        if profileID == ProfileList.mainID {
            matches = { key in baseKeys.contains(key) || basePrefixes.contains { key.hasPrefix($0) } }
        } else {
            let own = prefix(of: profileID)
            matches = { $0.hasPrefix(own) }
        }
        return allKeys.filter(matches).sorted()
    }

    /// Does `key` belong to one of the profiles `profileIDs` (first profile: without prefix)? When restoring,
    /// check the values in `preferences.json`: A manipulated backup should not be able to set device settings
    /// (audio, calibration, etc.), but only learning‑state values for known profiles.
    public static func isProfileKey(_ key: String, of profileIDs: Set<String>, baseKeys: Set<String>,
                                    basePrefixes: [String]) -> Bool {
        let isBase = { (base: Substring) in
            baseKeys.contains(String(base)) || basePrefixes.contains { base.hasPrefix($0) }
        }
        if isBase(Substring(key)) { return profileIDs.contains(ProfileList.mainID) }
        return profileIDs.contains { id in
            id != ProfileList.mainID && key.hasPrefix(prefix(of: id)) && isBase(key.dropFirst(prefix(of: id).count))
        }
    }
}
