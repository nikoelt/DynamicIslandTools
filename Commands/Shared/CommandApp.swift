import SwiftUI

/// A command app has no window, Dock icon or menu: macOS starts it to run its action from
/// Spotlight or Shortcuts, and stops it again when it's idle.
@main
struct CommandApp: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}
