import SwiftUI

@main struct TrekApp: App {
    @State private var model = RunModel()
    var body: some Scene {
        WindowGroup { Entrance().environment(model).preferredColorScheme(.dark) }
    }
}
