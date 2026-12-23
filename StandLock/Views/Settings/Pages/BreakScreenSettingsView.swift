import SwiftUI
import StandLockCore

struct BreakScreenSettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var breakImages: BreakImageStore
    /// `themeStore.current` is not published: this re-evaluates the preview when the Mac's
    /// appearance changes.
    @Environment(\.colorScheme) private var colorScheme
    /// Preview state only; never saved.
    @State private var previewsPomodoroChip = false
    @State private var isConfirmingRemoveAll = false

    private var breakScreen: BreakScreenPreferences {
        coordinator.preferences.breakScreen
    }

    /// The picture the next break shows, already decoded.
    private var previewImage: CGImage? {
        breakScreen.showsImage ? breakImages.ready : nil
    }

    var body: some View {
        SettingsPageLayout("Break Screen") {
            SettingsSection("Preview") {
                BreakScreenPreviewCard(
                    look: BreakScreenLook.resolve(
                        theme: themeStore.current, level: .gentle, breakScreen: breakScreen, hasImage: previewImage != nil
                    ),
                    backgroundImage: previewImage,
                    message: breakScreen.displayMessage,
                    statistics: breakScreen.showsStatistics ? coordinator.todayStats : nil,
                    showsPomodoroChip: previewsPomodoroChip
                )
                .padding(SettingsTokens.previewInsets)

                Divider()

                SettingsToggleRow(
                    "Show Pomodoro chip",
                    symbol: "timer",
                    description: "Shows the Pomodoro label in the preview above.",
                    detail: "Shows the Pomodoro label in the preview above. On a real break it appears only during a Pomodoro session.",
                    isOn: $previewsPomodoroChip
                )
            }

            SettingsSection("Look") {
                SettingsToggleRow(
                    "Custom Break Colors",
                    symbol: "paintpalette",
                    description: "Use your own background and text colors",
                    isOn: customColorsEnabled
                )

                if let customColors = breakScreen.customColors {
                    SettingsRowDivider()
                    colorRow("Background", \.backgroundHex, fallback: .white)
                    SettingsRowDivider()
                    colorRow("Text", \.textHex, fallback: .black)

                    if customColors.isHardToRead {
                        Divider()
                        Label("Text may be hard to read on this background", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(SettingsTokens.rowInsets)
                    }
                }

                SettingsRowDivider()

                SettingsToggleRow(
                    "Background Image",
                    symbol: "photo",
                    description: "Shows one of your pictures behind the timer.",
                    detail: "Puts one of your pictures behind the timer and darkens it so the text stays easy to read. StandLock keeps its own copy, so you can move or delete the original.",
                    isOn: $coordinator.preferences.breakScreen.showsImage
                )

                if breakScreen.showsImage {
                    Divider()
                    BreakImagePicker(
                        store: breakImages,
                        selection: $coordinator.preferences.breakScreen.imageName,
                        marksSelection: !breakScreen.changesImageEachBreak
                    )
                    Divider()
                    SettingsToggleRow(
                        "Different Image Each Break",
                        symbol: "arrow.turn.down.right",
                        description: "Shows each of your pictures once before any of them repeats.",
                        isOn: $coordinator.preferences.breakScreen.changesImageEachBreak
                    )
                    // One picture shows every break either way.
                    .disabled(breakImages.images.count < 2)
                    if !breakImages.images.isEmpty {
                        SettingsRowDivider()
                        SettingsRow("Remove All Images", symbol: "trash") {
                            Button("Remove All…") { isConfirmingRemoveAll = true }
                                .disabled(breakImages.isImporting)
                        }
                    }
                }
            }
            .alert(Text("Remove all images?"), isPresented: $isConfirmingRemoveAll) {
                Button("Remove All", role: .destructive) {
                    coordinator.preferences.breakScreen.imageName = nil
                    breakImages.removeAll()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("StandLock deletes its copies. Your original files stay where they are.")
            }

            SettingsSection("Content") {
                SettingsRow("Break Message", symbol: "text.quote", description: "Shown under the timer during every break") {
                    TextField("Break Message", text: $coordinator.preferences.breakScreen.message, prompt: Text("e.g. Drink some water"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: SettingsTokens.textFieldWidth)
                }

                SettingsRowDivider()

                SettingsToggleRow(
                    "Show Statistics",
                    symbol: "chart.bar",
                    description: "Show today's break counts at the bottom",
                    isOn: $coordinator.preferences.breakScreen.showsStatistics
                )
            }

            SettingsSection("During a break") {
                SettingsToggleRow(
                    "Pause Media",
                    symbol: "pause.circle",
                    description: "Pauses music and videos when a break starts.",
                    isOn: $coordinator.preferences.pauseMediaDuringBreak
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Sound before a break",
                    symbol: "bell.badge",
                    description: "Plays one minute before a break",
                    isOn: $coordinator.preferences.soundBeforeBreak
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Sound when a break starts",
                    symbol: "bell.and.waves.left.and.right",
                    isOn: $coordinator.preferences.soundAtBreakStart
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Sound when a break ends",
                    symbol: "bell",
                    isOn: $coordinator.preferences.soundAfterBreak
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Play sounds on Mac speakers",
                    symbol: "speaker.wave.2",
                    description: "Plays break sounds out loud, even with headphones on.",
                    detail: "Break sounds use the Mac's built-in speakers whatever output you pick, at the speakers' own volume. To change that volume, pick the speakers in Sound settings, adjust it, then switch back. If the speakers are muted, you won't hear anything. On older Macs, wired headphones may still get the sound.",
                    isOn: $coordinator.preferences.breakSoundsOnBuiltInSpeakers
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Lock your Mac if you walk away during a break",
                    symbol: "lock",
                    description: "Locks your Mac if you're away when a break ends.",
                    detail: "If nobody touches the keyboard or mouse in the last 30 seconds of a break, your Mac locks when the break ends. Skipping or postponing a break does not lock it.",
                    isOn: $coordinator.preferences.lockScreenAfterUnattendedBreak
                )
            }
        }
    }

    /// On seeds the pair from the current theme's Gentle palette; off clears both.
    private var customColorsEnabled: Binding<Bool> {
        Binding(
            get: { breakScreen.customColors != nil },
            set: { isOn in
                if isOn {
                    let palette = themeStore.current.palette(for: .gentle)
                    coordinator.preferences.breakScreen.backgroundHex = (HexColor(palette.paper) ?? .white).hex
                    coordinator.preferences.breakScreen.textHex = (HexColor(palette.ink) ?? .black).hex
                } else {
                    coordinator.preferences.breakScreen.backgroundHex = nil
                    coordinator.preferences.breakScreen.textHex = nil
                }
            }
        )
    }

    /// A hex code field for typing or pasting a known colour, next to the system picker.
    private func colorRow(
        _ title: LocalizedStringKey,
        _ keyPath: WritableKeyPath<BreakScreenPreferences, String?>,
        fallback: HexColor
    ) -> some View {
        SettingsRow(title, symbol: "arrow.turn.down.right") {
            HStack(spacing: SettingsTokens.rowSpacing) {
                HexColorField(color: hexBinding(keyPath, fallback: fallback))
                ColorPicker(title, selection: colorBinding(keyPath, fallback: fallback), supportsOpacity: false)
                    .labelsHidden()
            }
        }
    }

    private func hexBinding(
        _ keyPath: WritableKeyPath<BreakScreenPreferences, String?>, fallback: HexColor
    ) -> Binding<HexColor> {
        Binding(
            get: { HexColor(hex: coordinator.preferences.breakScreen[keyPath: keyPath] ?? "") ?? fallback },
            set: { newColor in
                // A field committing as Custom Break Colors turns off must not bring one colour back.
                guard coordinator.preferences.breakScreen.customColors != nil else { return }
                coordinator.preferences.breakScreen[keyPath: keyPath] = newColor.hex
            }
        )
    }

    private func colorBinding(
        _ keyPath: WritableKeyPath<BreakScreenPreferences, String?>, fallback: HexColor
    ) -> Binding<Color> {
        let hex = hexBinding(keyPath, fallback: fallback)
        return Binding(
            get: { Color(hex.wrappedValue) },
            set: {
                // A colour with no sRGB conversion keeps the stored hex unchanged.
                guard let rgb = HexColor($0) else { return }
                hex.wrappedValue = rgb
            }
        )
    }
}
