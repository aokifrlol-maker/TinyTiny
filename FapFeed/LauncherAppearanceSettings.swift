import SwiftUI
import UIKit

@MainActor
struct LauncherAppearanceSettings: View {
    private static let persistedIconKey = "tinytiny.selectedAppIcon"

    private enum AppIcon: String, CaseIterable {
        case fapFeed = "FapFeed"
        case calc = "Calc"
        case notes = "Notes"

        var assetName: String? {
            switch self {
            case .fapFeed: nil
            case .calc: "CalcIcon"
            case .notes: "NotesIcon"
            }
        }

        var fallbackSymbol: String {
            switch self {
            case .fapFeed: "flame.fill"
            case .calc: "plus.forwardslash.minus"
            case .notes: "note.text"
            }
        }

        var badgeColors: [Color] {
            switch self {
            case .fapFeed: [Theme.accent, Theme.accentBright]
            case .calc: [Color(red: 0.22, green: 0.22, blue: 0.25), Color(red: 0.95, green: 0.56, blue: 0.14)]
            case .notes: [Color(red: 0.96, green: 0.78, blue: 0.22), Color(red: 0.85, green: 0.62, blue: 0.12)]
            }
        }

        var previewImage: UIImage? {
            if let assetName, let img = UIImage(named: assetName) {
                return img
            }
            if self == .fapFeed, let img = UIImage(named: "AppIcon") {
                return img
            }
            return nil
        }
    }

    private static func persistedIconName() -> String? {
        guard let saved = UserDefaults.standard.string(forKey: persistedIconKey),
              !saved.isEmpty,
              saved != "FapFeed" else {
            return nil
        }
        return saved
    }

    private static func initialSelectedIcon() -> String? {
        UIApplication.shared.alternateIconName ?? persistedIconName()
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedIcon: String? = LauncherAppearanceSettings.initialSelectedIcon()
    @State private var isChanging = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("App icon")
                .font(.headline)

            if UIApplication.shared.supportsAlternateIcons {
                ForEach(AppIcon.allCases, id: \.self) { icon in
                    let isSelected = selectedIcon == icon.assetName
                    Button {
                        changeIcon(to: icon)
                    } label: {
                        HStack(spacing: 12) {
                            iconPreview(for: icon)
                            Text(icon.rawValue)
                                .font(.system(size: 15, weight: isSelected ? .bold : .medium))
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(Theme.accentBright)
                                    .accessibilityLabel("Selected")
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isChanging)
                }
            } else {
                Text("This installation does not support alternate app icons.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(.red)
            }

            DisclosureGroup("Custom Home Screen name") {
                Text("iOS uses Calc as the installed app name. In Shortcuts, create an Open App shortcut and select Calc. Choose Add to Home Screen, enter your preferred name, and choose an icon. You can then remove the original Calc icon from the Home Screen using Remove from Home Screen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                let live = UIApplication.shared.alternateIconName
                let persisted = Self.persistedIconName()
                if let live {
                    selectedIcon = live
                    UserDefaults.standard.set(live, forKey: Self.persistedIconKey)
                } else if persisted == nil {
                    selectedIcon = nil
                }
            }
        }
    }

    @ViewBuilder
    private func iconPreview(for icon: AppIcon) -> some View {
        if let uiImage = icon.previewImage {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: icon.badgeColors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: icon.fallbackSymbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 28, height: 28)
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
            )
        }
    }

    private func changeIcon(to icon: AppIcon) {
        guard !isChanging, selectedIcon != icon.assetName else { return }
        isChanging = true
        errorMessage = nil
        UIApplication.shared.setAlternateIconName(icon.assetName) { error in
            let failed = error != nil
            let targetAssetName = icon.assetName
            Task { @MainActor in
                if !failed {
                    selectedIcon = targetAssetName
                    UserDefaults.standard.set(targetAssetName ?? "FapFeed", forKey: Self.persistedIconKey)
                } else {
                    selectedIcon = UIApplication.shared.alternateIconName ?? Self.persistedIconName()
                    errorMessage = "Could not change the app icon. Try again."
                }
                isChanging = false
            }
        }
    }
}
