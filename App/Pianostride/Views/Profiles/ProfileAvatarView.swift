import Persistence
import SwiftUI

extension ProfileColor {
    /// Colors of the design (light/dark), so that profile pictures fit the learning path and medals.
    var color: Color {
        switch self {
        case .teal: return Theme.rightHand
        case .ochre: return Theme.leftHand
        case .berry: return Theme.strandCreative
        case .moss: return Theme.correct
        // `upcoming` is now Petrol like `teal` - Blue comes from the reading string.
        case .sky: return Theme.strandReading
        // Warm stone gray, matching ivory (instead of the previous cool slate).
        case .slate: return Color(light: 0x6F675C, dark: 0xA39B8E)
        }
    }

    /// Name for VoiceOver.
    var title: String {
        switch self {
        case .teal: return "Teal"
        case .ochre: return "Ocher"
        case .berry: return "Berry"
        case .moss: return "Green"
        case .sky: return "Blue"
        case .slate: return "Stone"
        }
    }
}

extension ProfileAvatar {
    /// Symbols to choose from: first music, then friendly pictures (includes all standard profile symbols, so
    /// a standard picture always appears highlighted in the selection).
    static let pickerSymbols: [String] = {
        let music = ["music.note", "pianokeys", "music.quarternote.3", "metronome.fill", "headphones",
                     "guitars.fill", "music.mic"]
        return music + suggestedSymbols.filter { !music.contains($0) }
    }()

    /// German name of a VoiceOver icon (SF icon names are English identifiers).
    static func symbolTitle(_ symbol: String) -> String {
        switch symbol {
        case "music.note": return "Note"
        case "pianokeys": return "Piano Keys"
        case "music.quarternote.3": return "Sheet Music"
        case "metronome.fill": return "Metronome"
        case "headphones": return "Headphones"
        case "guitars.fill": return "Guitars"
        case "music.mic": return "Microphone"
        case "person.fill": return "Person"
        case "star.fill": return "Star"
        case "heart.fill": return "Heart"
        case "leaf.fill": return "Leaf"
        case "pawprint.fill": return "Paw"
        case "sun.max.fill": return "Sun"
        case "moon.fill": return "Moon"
        case "bolt.fill": return "Lightning"
        default: return "Symbol"
        }
    }
}

/// Round profile picture: symbol on a colored circle or your own picture.
struct ProfileAvatarView: View {
    @Environment(AppModel.self) private var model
    var entry: ProfileEntry
    var size: CGFloat = 40

    var body: some View {
        content
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Theme.hairline))
            .accessibilityHidden(true) // // The name is “wrong” or on the label of the button.
    }

    @ViewBuilder
    private var content: some View {
        switch entry.avatar {
        case .symbol(let symbol, let color):
            SymbolAvatar(symbol: symbol, color: color, size: size)
        case .image:
            if let image = model.profiles.avatarImage(for: entry.id) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                // Image missing (e.g., manually deleted): neutral instead of empty.
                SymbolAvatar(symbol: "person.fill", color: .slate, size: size)
            }
        }
    }
}

/// Symbol on a colored circle (also for selection in the profile editor).
struct SymbolAvatar: View {
    var symbol: String
    var color: ProfileColor
    var size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(color.color.gradient)
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                // White in light, dark petrol on the lighter dark mode colors (contrast).
                .foregroundStyle(Theme.Palette.onBrand)
        }
        .frame(width: size, height: size)
    }
}
