import SwiftUI

@main
struct RelightCamApp: App {
    @State private var store = ProjectStore()

    init() {
        Look.dressUIKit()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-dome-virtual") { DomeMIDI.shared.addVirtualTestDome() }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .font(.inter(.body))
                .tint(GreyScreens.shared.tint)
                .statusBarHidden(GreyScreens.shared.open > 0)
                .preferredColorScheme(.light) // white pages, as in the dome's booklet; the tools are grey
        }
    }
}
