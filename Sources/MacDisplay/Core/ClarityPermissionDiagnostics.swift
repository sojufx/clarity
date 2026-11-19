import AppKit

enum ClarityPermissionDiagnostics {
    static let duplicateGuidance = "Other copies of Clarity can appear with the same name. In System Settings, add this exact app using +, then ⌘⇧G and the path below."

    /// Launch Services inventory only: public APIs do not expose another app's TCC grant.
    static var otherBundlePaths: [String] {
        let current = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let copies = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "app.clarity.display")
        return Set(copies.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
            .filter { $0 != current && FileManager.default.fileExists(atPath: $0) }.sorted()
    }

    static var summary: String {
        let others = otherBundlePaths
        return "Running app: \(Bundle.main.bundlePath); other registered copies: \(others.isEmpty ? "none" : others.joined(separator: "; "))"
    }
}
