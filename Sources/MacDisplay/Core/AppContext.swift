import Foundation
import Combine

/// Shared state handed to every feature.
final class AppContext: ObservableObject {
    let displays = DisplayManager()
    var features: [DisplayFeature] = []

    /// Look up another feature (e.g. Resolution asking VirtualDisplay for its virtual screens).
    func feature<T: DisplayFeature>(_ type: T.Type) -> T? {
        features.first { $0 is T } as? T
    }
}
