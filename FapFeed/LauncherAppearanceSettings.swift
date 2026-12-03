import SwiftUI
import UIKit

@MainActor
struct LauncherAppearanceSettings: View {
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
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedIcon = UIApplication.shared.alternateIconName
    @State private var isChanging = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("App icon")
                .font(.headline)

            if UIApplication.shared.supportsAlternateIcons {
                ForEach(AppIcon.allCases, id: \.self) { icon in
                    Button {
                        changeIcon(to: icon)
                    } label: {
                        HStack {
                            Text(icon.rawValue)
                            Spacer()
                            if selectedIcon == icon.assetName {
                                Image(systemName: "checkmark")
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
                selectedIcon = UIApplication.shared.alternateIconName
            }
        }
    }

    private func changeIcon(to icon: AppIcon) {
        guard !isChanging, selectedIcon != icon.assetName else { return }
        isChanging = true
        errorMessage = nil
        UIApplication.shared.setAlternateIconName(icon.assetName) { error in
            let failed = error != nil
            Task { @MainActor in
                selectedIcon = UIApplication.shared.alternateIconName
                isChanging = false
                if failed {
                    errorMessage = "Could not change the app icon. Try again."
                }
            }
        }
    }
}
