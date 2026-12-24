import SwiftUI

/// Popular songs with a recommended stage.
///
/// Placeholder data model: fact sheet (key, tempo, chord progression, accompaniment pattern) will follow.
/// Protected songs are not included – the melody is practiced with your own, legally obtained sheet music
/// imported.
struct PopularSongsSection: View {
    @Environment(AppModel.self) private var model

    private struct Group: Identifiable {
        var id: String
        var title: String
        var subtitle: String
        var songs: [PopularSong]
    }

    private var groups: [Group] {
        let all = PopularSong.all
        return [
            Group(id: "pd", title: "Public Domain", subtitle: "Own arrangements – in the app or in progress",
                  songs: all.filter { $0.rights == .publicDomain }),
            Group(id: "4", title: "From Stage 4", subtitle: "Pop chord progressions, minor chords",
                  songs: all.filter { $0.rights == .protected && $0.stage == 4 }),
            Group(id: "5", title: "Stage 5–6", subtitle: "Arpeggio accompaniment, calm piano pieces",
                  songs: all.filter { $0.rights == .protected && $0.stage == 5 }),
            Group(id: "7", title: "From Stage 7", subtitle: "Odd time signatures, medleys",
                  songs: all.filter { $0.rights == .protected && $0.stage == 7 }),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    LibrarySectionHeader(title: group.title, subtitle: group.subtitle) {
                        TwBadge(text: "\(group.songs.count) songs")
                    }
                    VStack(spacing: 0) {
                        let rows = stride(from: 0, to: group.songs.count, by: 2).map {
                            Array(group.songs[$0..<min($0 + 2, group.songs.count)])
                        }
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            if index > 0 { TwDivider() }
                            HStack(spacing: Theme.Space.xl) {
                                ForEach(row) { song in PopularSongRow(song: song).frame(maxWidth: .infinity) }
                                if row.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                            }
                            .padding(.vertical, Theme.Space.s)
                        }
                    }
                    .card(padding: Theme.Space.m)
                }
            }
        }
    }
}

private struct PopularSongRow: View {
    var song: PopularSong
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.library
        let match = matchingEntry(in: library)
        HStack(spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(Theme.Typo.body.weight(.medium)).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                Text(detail(match: match)).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).lineLimit(1)
            }
            Spacer(minLength: Theme.Space.s)
            if let match {
                Button("Open") { library.open(match) }
                    .buttonStyle(LibraryButtonStyle())
            } else {
                Button {
                    library.beginImport(prefillTitle: song.title)
                } label: {
                    // Only the icon: Otherwise, the text would appear in every line (word-for-word in the
                    // tooltip).
                    Label("Import Sheet Music", systemImage: "square.and.arrow.down").labelStyle(.iconOnly)
                }
                .buttonStyle(LibraryButtonStyle(kind: .quiet))
                .help("Import your own, legally acquired sheet music for “\(song.title)”")
                .accessibilityLabel("Import sheet music for “\(song.title)”")
            }
        }
    }

    private func detail(match: LibraryEntry?) -> String {
        var parts = [song.stageLabel]
        if let match {
            parts.append(match.kind == .piece ? "in the library" : "imported")
        } else {
            parts.append(song.rights == .publicDomain ? "Arrangement to follow" : "Fact sheet to follow")
        }
        return parts.joined(separator: " · ")
    }

    private func matchingEntry(in library: LibraryCoordinator) -> LibraryEntry? {
        if song.rights == .publicDomain,
           let hit = library.entries.first(where: { $0.kind == .piece && $0.title == song.title }) {
            return hit
        }
        return library.entries.first { $0.kind == .imported && $0.title.localizedCaseInsensitiveContains(song.title) }
    }
}
