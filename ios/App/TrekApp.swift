import SwiftUI

@main struct TrekApp: App {
    @State private var model = RunModel()
    var body: some Scene {
        WindowGroup { RootView().environment(model).preferredColorScheme(.dark).task { model.boot() } }
    }
}
