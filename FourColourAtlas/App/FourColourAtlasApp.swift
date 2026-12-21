import SwiftUI

@main
struct FourColourAtlasApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        #if os(macOS)
        .defaultSize(width: 1200, height: 760)
        #endif
    }
}
