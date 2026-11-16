import SwiftUI

/// Contract every feature module implements. Features must not edit each other's files;
/// they communicate through `AppContext` (DisplayManager + `context.feature(_:)`).
protocol DisplayFeature: AnyObject {
    /// Stable identifier, also used as the UserDefaults key prefix ("<id>.").
    var id: String { get }
    var title: String { get }
    /// SF Symbol for the settings tab.
    var symbolName: String { get }

    /// Called once on launch, on the main thread.
    func start(context: AppContext)
    /// Called on quit. Restore anything you changed that must not outlive the app (gamma, overlays...).
    func stop()

    /// Controls shown inside a display's card in the menu bar popover. Return nil to show nothing.
    func menuSection(for display: DisplayInfo) -> AnyView?
    /// Optional section below all display cards.
    func globalMenuSection() -> AnyView?
    /// Human-readable support, hidden reasons, and capability evidence for bug reports.
    func diagnostics(for display: DisplayInfo) -> String
    /// Optional settings tab.
    func settingsView() -> AnyView?
}

extension DisplayFeature {
    func diagnostics(for display: DisplayInfo) -> String { "No capability report" }
    func stop() {}
    func menuSection(for display: DisplayInfo) -> AnyView? { nil }
    func globalMenuSection() -> AnyView? { nil }
    func settingsView() -> AnyView? { nil }
}
