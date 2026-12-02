import Foundation

/// Break overlay customization. Later break screen options go here as new fields.
public struct BreakScreenPreferences: Codable, Sendable, Equatable {
    /// `"#RRGGBB"`; nil means the theme's colours.
    public var backgroundHex: String?
    /// `"#RRGGBB"`; nil means the theme's colours.
    public var textHex: String?
    public var showsStatistics: Bool
    /// Shown verbatim under the timer when non-empty.
    public var message: String
    /// One of the user's images behind the timer, when one is ready.
    public var showsImage: Bool
    /// A different image each break instead of `imageName`.
    public var changesImageEachBreak: Bool
    /// The fixed image, a `BreakImageLibrary` name. Compared with the list, never used as a path.
    public var imageName: String?

    public init(
        backgroundHex: String? = nil,
        textHex: String? = nil,
        showsStatistics: Bool = true,
        message: String = "",
        showsImage: Bool = false,
        changesImageEachBreak: Bool = false,
        imageName: String? = nil
    ) {
        self.backgroundHex = backgroundHex
        self.textHex = textHex
        self.showsStatistics = showsStatistics
        self.message = message
        self.showsImage = showsImage
        self.changesImageEachBreak = changesImageEachBreak
        self.imageName = imageName
    }

    private enum CodingKeys: String, CodingKey {
        case backgroundHex, textHex
        case showsStatistics
        case message
        case showsImage, changesImageEachBreak, imageName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backgroundHex = try c.decodeIfPresent(String.self, forKey: .backgroundHex)
        textHex = try c.decodeIfPresent(String.self, forKey: .textHex)
        showsStatistics = try c.decodeIfPresent(Bool.self, forKey: .showsStatistics) ?? true
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        showsImage = try c.decodeIfPresent(Bool.self, forKey: .showsImage) ?? false
        changesImageEachBreak = try c.decodeIfPresent(Bool.self, forKey: .changesImageEachBreak) ?? false
        imageName = try c.decodeIfPresent(String.self, forKey: .imageName)
    }

    /// The message as the break screen shows it; empty means no message line.
    public var displayMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nil unless both hexes parse. Soft and faint ink sit 20% and 50% toward the paper,
    /// and the paper edge 10% toward black, matching the built-in palettes.
    public var customColors: CustomBreakColors? {
        guard let backgroundHex, let textHex,
              let paper = HexColor(hex: backgroundHex),
              let ink = HexColor(hex: textHex) else { return nil }
        return CustomBreakColors(
            paper: paper,
            paperEdge: paper.mixed(with: .black, amount: 0.1),
            ink: ink,
            inkSoft: ink.mixed(with: paper, amount: 0.2),
            inkFaint: ink.mixed(with: paper, amount: 0.5)
        )
    }
}
