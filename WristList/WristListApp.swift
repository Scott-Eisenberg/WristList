import SwiftData
import SwiftUI

@main
struct WristListApp: App {
    private let sharedModelContainer: ModelContainer? = {
        let schema = Schema(WristlistDataController.schemaModels)
        #if DEBUG
        if let argument = ProcessInfo.processInfo.environment["WRISTLIST_UI_TEST_STORE"],
           let id = UUID(uuidString: argument) {
            let store = FileManager.default.temporaryDirectory.appending(path: "\(id.uuidString).store")
            let configuration = ModelConfiguration(schema: schema, url: store, cloudKitDatabase: .none)
            return try? ModelContainer(for: schema, configurations: configuration)
        }
        #endif
        let configuration = ModelConfiguration(schema: schema, cloudKitDatabase: .none)
        return try? ModelContainer(for: schema, configurations: configuration)
    }()

    var body: some Scene {
        WindowGroup {
            if let sharedModelContainer {
                ContentView().modelContainer(sharedModelContainer)
            } else {
                ContentUnavailableView("Couldn’t open local storage", systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text("Close and reopen WristList to try again."))
            }
        }
    }
}
