import SwiftData
import SwiftUI

struct ContentView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("appearancePreference") private var appearancePreference = AppearancePreference.system.rawValue
    @State private var community = CommunitySession()
    @State private var started = false
    @State private var failure: String?

    var body: some View {
        Group {
            if started {
                TabView {
                    Tab("Discover", systemImage: "magnifyingglass") {
                        EditionDiscoveryView()
                    }
                    Tab("My Festivals", systemImage: "list.number") {
                        PersonalFestivalsView()
                    }
                    Tab("Friends", systemImage: "person.2") {
                        CommunityView()
                    }
                    Tab("Passport", systemImage: "book.closed") {
                        PassportView()
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t open WristList", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Retry", action: prepare).buttonStyle(.borderedProminent).tint(WristlistTheme.brand)
                }
            } else {
                ProgressView("Opening WristList")
            }
        }
        .tint(colorScheme == .dark ? Color(red: 1, green: 0.58, blue: 0.45) : WristlistTheme.brand)
        .preferredColorScheme(AppearancePreference(rawValue: appearancePreference)?.colorScheme)
        .environment(community)
        .task { if !started { prepare() } }
        .task(id: started) {
            if started { await community.restoreSession() }
        }
    }

    private func prepare() {
        do {
            try FestivalCatalog.install(in: context)
            _ = try PassportStore.profile(in: context)
            failure = nil
            started = true
        } catch {
            context.rollback()
            failure = "Your local data couldn’t be loaded. Try reopening the app."
        }
    }
}

// Retained for the standalone journal previews and compatibility with JournalHome.
enum JournalTab: String, CaseIterable, Identifiable {
    case discover = "Discover"
    case rankings = "Rankings"
    case add = "Add"
    case friends = "Friends"
    case profile = "Profile"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .discover: "sparkle.magnifyingglass"
        case .rankings: "list.number"
        case .add: "plus"
        case .friends: "person.2"
        case .profile: "person.crop.circle"
        }
    }
}
