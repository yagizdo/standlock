import SwiftUI

/// The user's image filling the break screen, under a fixed dark layer that keeps the light
/// text and controls of the dark look readable on any picture. Decorative: no clicks, and
/// VoiceOver skips it.
struct BreakBackgroundImage: View {
    let image: CGImage
    let size: CGSize

    /// Not a preference: no stored or imported value can change how readable a break is.
    /// Chosen from screenshots over white, black, busy and accent-coloured pictures: with
    /// `inkSoft` standing in for `inkFaint`, every text keeps at least 5.2:1 on a white picture.
    static let scrimOpacity: Double = 0.75

    var body: some View {
        ZStack {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.height)
                .clipped()
            Color.black.opacity(Self.scrimOpacity)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
