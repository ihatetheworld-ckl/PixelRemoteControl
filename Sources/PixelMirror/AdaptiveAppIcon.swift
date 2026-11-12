import AppKit

/// Modern macOS resolves Icon Composer appearances in Finder and Dock itself.
/// Older systems use a matching static Dock icon when the application appearance changes.
@MainActor
final class AdaptiveAppIcon {
    private var observation: NSKeyValueObservation?
    init() {
        if #available(macOS 26, *) { return }
        observation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { _, _ in
            Task { @MainActor in
                let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                guard let url = Bundle.main.url(forResource: dark ? "AppIconDark" : "AppIcon", withExtension: "icns"),
                      let image = NSImage(contentsOf: url) else { return }
                NSApp.applicationIconImage = image
            }
        }
    }
}
