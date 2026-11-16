import Foundation

/// The single place where features are wired in. Each feature appends exactly one line.
enum FeatureRegistry {
    static func registerAll(into context: AppContext) {
        context.features = [
            VirtualDisplayFeature(),
            ResolutionFeature(),
            DDCFeature(),
            XDRFeature(),
        ]
    }
}
