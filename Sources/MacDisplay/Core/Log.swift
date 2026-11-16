import os

/// `Log.make("ddc").info("...")` — view with `log stream --predicate 'subsystem == "app.clarity.display"'`.
enum Log {
    static func make(_ category: String) -> Logger { Logger(subsystem: "app.clarity.display", category: category) }
}
