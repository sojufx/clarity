import os

/// `Log.make("ddc").info("...")` — view with `log stream --predicate 'subsystem == "local.macdisplay"'`.
enum Log {
    static func make(_ category: String) -> Logger { Logger(subsystem: "local.macdisplay", category: category) }
}
