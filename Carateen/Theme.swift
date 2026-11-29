import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case netflix, tivimate, disney, prime, crunchyroll, canal
    var id: String { rawValue }
    var label: String {
        switch self {
        case .netflix: return "Netflix"
        case .tivimate: return "TiviMate"
        case .disney: return "Disney+"
        case .prime: return "Prime Video"
        case .crunchyroll: return "Crunchyroll"
        case .canal: return "Canal+"
        }
    }
    var bg: Color {
        switch self {
        case .netflix: return Color(hex: 0x141414)
        case .tivimate: return Color(hex: 0x0A0E17)
        case .disney: return Color(hex: 0x040714)
        case .prime: return Color(hex: 0x0F171E)
        case .crunchyroll: return Color(hex: 0x141519)
        case .canal: return Color(hex: 0x000000)
        }
    }
    var accent: Color {
        switch self {
        case .netflix: return Color(hex: 0xE50914)
        case .tivimate: return Color(hex: 0x3B82F6)
        case .disney: return Color(hex: 0x0063E5)
        case .prime: return Color(hex: 0x00A8E1)
        case .crunchyroll: return Color(hex: 0xF47521)
        case .canal: return Color(hex: 0xFFFFFF)
        }
    }
}

struct Themed: ViewModifier {
    @AppStorage("theme") private var raw = AppTheme.netflix.rawValue
    func body(content: Content) -> some View {
        let t = AppTheme(rawValue: raw) ?? .netflix
        content
            .scrollContentBackground(.hidden)
            .background(t.bg.ignoresSafeArea())
            .toolbarBackground(t.bg, for: .navigationBar)
            .tint(t.controlTint)   // Canal+ : un « tint » blanc rendrait boutons, interrupteurs, menus et actions illisibles
            .fontDesign(t.design)
    }
}

extension View {
    func themed() -> some View { modifier(Themed()) }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}

final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var listTarget: SavedEntry?
}

// MARK: - Thèmes : vraies dispositions, pas seulement des couleurs

enum HomeLayout {
    case grid    // grille d'affiches
    case rows    // rangées horizontales par catégorie, puis tout le catalogue
    case hero    // grande affiche en tête, rangées, puis tout le catalogue
    case list    // liste compacte façon guide TV
}

extension AppTheme {
    var layout: HomeLayout {
        switch self {
        case .netflix, .canal: return .hero
        case .prime: return .rows
        case .tivimate: return .list
        case .disney, .crunchyroll: return .grid
        }
    }
    /// Affiche en tête sur toute la largeur, texte à gauche (Canal+), sinon carte arrondie centrée
    var fullBleedHero: Bool { self == .canal }
    var radius: CGFloat {
        switch self {
        case .disney: return 22
        case .canal: return 14
        case .crunchyroll: return 6
        case .tivimate: return 8
        default: return 12
        }
    }
    var gridMin: CGFloat {
        switch self {
        case .crunchyroll: return 92
        case .disney: return 120
        default: return 105
        }
    }
    var design: Font.Design { (self == .disney || self == .crunchyroll) ? .rounded : .default }
    /// Couleur des interrupteurs (Canal+ : le blanc rendrait le bouton invisible)
    var controlTint: Color { self == .canal ? Color(hex: 0x34C759) : accent }
    /// Couleur du texte posé sur la couleur d'accent
    var onAccent: Color { self == .canal ? .black : .white }
    var icon: String {
        switch self {
        case .netflix: return "rectangle.stack"
        case .tivimate: return "list.bullet"
        case .disney: return "square.grid.2x2"
        case .prime: return "rectangle.split.3x1"
        case .crunchyroll: return "square.grid.3x3"
        case .canal: return "tv"
        }
    }
    var layoutLabel: String {
        switch self {
        case .netflix: return "grande affiche + rangées"
        case .tivimate: return "liste compacte"
        case .disney: return "grille arrondie"
        case .prime: return "rangées horizontales"
        case .crunchyroll: return "grille dense"
        case .canal: return "affiche plein écran + rangées"
        }
    }
}
