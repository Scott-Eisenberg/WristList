import SwiftData
import SwiftUI

struct PersonalFestivalsView: View {
    @Query private var festivals: [WLFestival]
    @State private var showingPlans = false
    @State private var addingEdition = false
    @State private var path: [WLFestival] = []

    private var ranked: [WLFestival] { PassportStore.rankings(in: festivals) }

    private var plans: [WLFestival] {
        festivals.filter { !$0.isLegacyEdition && ($0.isSaved || $0.status == .going) && $0.status != .attended }
            .sorted { first, second in
                if first.hasEditionDates != second.hasEditionDates { return first.hasEditionDates }
                if first.startDate != second.startDate { return first.startDate < second.startDate }
                return first.passportTitle < second.passportTitle
            }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Picker("Your festivals", selection: $showingPlans) {
                        Text("Rankings").tag(false)
                        Text("Saved & plans").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if showingPlans {
                    PersonalPlansSection(plans: plans)
                } else {
                    PersonalRankingsSection(ranked: ranked)
                }
            }
            .passportListStyle()
            .navigationTitle("My Festivals")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add edition", systemImage: "plus") { addingEdition = true }
                }
            }
            .navigationDestination(for: WLFestival.self) { EditionPage(festival: $0) }
            .sheet(isPresented: $addingEdition) {
                EditionEditor { path.append($0) }
            }
        }
    }
}

private struct PersonalPlansSection: View {
    let plans: [WLFestival]

    var body: some View {
        if plans.isEmpty {
            ContentUnavailableView("Your plans are empty", systemImage: "bookmark",
                                   description: Text("Save an edition in Discover or mark it Interested or Going."))
                .listRowBackground(Color.clear)
        } else {
            let current = plans.filter { $0.allowsGoing() }
            let past = plans.filter { !$0.allowsGoing() }
            if !current.isEmpty { Section("Saved and upcoming") { rows(current) } }
            if !past.isEmpty { Section("Past saves and plans") { rows(past) } }
        }
    }

    private func rows(_ editions: [WLFestival]) -> some View {
        ForEach(editions) { edition in
            NavigationLink(value: edition) { EditionRow(festival: edition) }
                .listRowBackground(Color.clear)
        }
    }
}

private struct PersonalRankingsSection: View {
    let ranked: [WLFestival]
    @Environment(\.modelContext) private var context
    @State private var failure: String?

    var body: some View {
        if ranked.isEmpty {
            ContentUnavailableView("Your first festival goes here", systemImage: "list.number",
                                   description: Text("Open an edition in Discover and tap Log attendance."))
                .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(Array(ranked.enumerated()), id: \.element.id) { index, festival in
                    NavigationLink(value: festival) { EditionRow(festival: festival, rank: index + 1) }
                        .listRowBackground(Color.clear)
                        .contextMenu {
                            Button("Move up", systemImage: "arrow.up") { move(festival, by: -1) }
                                .disabled(index == 0)
                            Button("Move down", systemImage: "arrow.down") { move(festival, by: 1) }
                                .disabled(index == ranked.count - 1)
                        }
                        .accessibilityAction(named: Text("Move up")) { move(festival, by: -1) }
                        .accessibilityAction(named: Text("Move down")) { move(festival, by: 1) }
                }
            } header: {
                Text("Your order")
            } footer: {
                Text("Open an edition to compare it again. Use the row menu to move it up or down.")
            }
            .alert("Couldn’t change ranking", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    private func move(_ festival: WLFestival, by offset: Int) {
        do { try PassportStore.move(festival, by: offset, in: context) }
        catch { context.rollback(); failure = error.localizedDescription }
    }
}

struct PassportView: View {
    @Query private var profiles: [WLProfile]
    @Query private var festivals: [WLFestival]
    @Query(sort: \WLReview.updatedAt, order: .reverse) private var reviews: [WLReview]
    @AppStorage("appearancePreference") private var appearance = AppearancePreference.system.rawValue

    private var profile: WLProfile? { profiles.first { $0.id == WristlistDataController.currentUserID } }
    private var attended: [WLFestival] { PassportStore.rankings(in: festivals) }
    private var archive: [WLFestival] { festivals.filter(\.isLegacyEdition).sorted { $0.name < $1.name } }

    var body: some View {
        NavigationStack {
            List {
                PassportIdentity(profile: profile, attended: attended)
                PassportHistory(attended: attended, reviews: reviews)
                Section("Preferences") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppearancePreference.allCases) { preference in
                            Text(preference.title).tag(preference.rawValue)
                        }
                    }
                    if !archive.isEmpty {
                        NavigationLink("Earlier records") { PassportArchive(festivals: archive) }
                    }
                }
                .listRowBackground(Color.clear)
            }
            .passportListStyle()
            .navigationTitle("Passport")
            .navigationDestination(for: WLFestival.self) { EditionPage(festival: $0) }
            .toolbar {
                if let profile {
                    ToolbarItem(placement: .primaryAction) {
                        NavigationLink("Edit profile") { JournalEditProfile(profile: profile) }
                    }
                }
            }
        }
    }
}

private struct PassportIdentity: View {
    let profile: WLProfile?
    let attended: [WLFestival]

    private var cities: Int {
        Set(attended.filter { !$0.city.isEmpty }.map { FestivalSearchService.normalizedSearchText($0.passportLocation) }).count
    }

    private var years: [Int] { Set(attended.map(\.passportYear)).sorted(by: >) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text(profile?.displayName.isEmpty == false ? profile?.displayName ?? "" : "Your festival passport")
                    .font(.system(.largeTitle, design: .serif, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                if let profile {
                    if !profile.homeCity.isEmpty { Label(profile.homeCity, systemImage: "mappin") }
                    if !profile.bio.isEmpty { Text(profile.bio) }
                }
                Label("Journal and sharing settings are in Friends", systemImage: "lock")
                    .font(.footnote).passportSecondaryText()
                if !attended.isEmpty {
                    Text("^[\(attended.count) edition](inflect: true) · ^[\(cities) city](inflect: true) · ^[\(years.count) active year](inflect: true)")
                        .font(.subheadline.weight(.medium))
                }
            }
            .padding(.vertical, 12)
            if attended.isEmpty {
                Text("Log an edition in Discover to start your festival history.")
                    .passportSecondaryText()
            } else {
                NavigationLink("Annual recaps") { PassportRecap(attended: attended, years: years) }
            }
        }
        .listRowBackground(Color.clear)
    }
}

private struct PassportHistory: View {
    let attended: [WLFestival]
    let reviews: [WLReview]

    private var personalReviews: [String: WLReview] {
        Dictionary(reviews.filter { $0.userID == WristlistDataController.currentUserID }
            .map { ($0.festivalID, $0) }, uniquingKeysWith: { newest, _ in newest })
    }

    var body: some View {
        if !attended.isEmpty {
            Section("Editions attended") {
                ForEach(Array(attended.enumerated()), id: \.element.id) { index, festival in
                    NavigationLink(value: festival) { EditionRow(festival: festival, rank: index + 1) }
                        .listRowBackground(Color.clear)
                }
            }
            let reviewed = attended.filter { personalReviews[$0.id] != nil }
            if !reviewed.isEmpty {
                Section("Reviews and memories") {
                    ForEach(reviewed) { festival in
                        NavigationLink(value: festival) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(festival.passportTitle).font(.headline)
                                if let review = personalReviews[festival.id] {
                                    PersonalReviewExcerpt(review: review).lineLimit(3)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
        }
    }
}

private struct PassportArchive: View {
    let festivals: [WLFestival]

    var body: some View {
        List {
            Section {
                Text("Earlier versions stored sample editions and general festival lookups. Their personal entries are preserved here.")
                    .passportSecondaryText()
                    .listRowBackground(Color.clear)
            }
            Section("Archived editions") {
                ForEach(festivals) { festival in
                    NavigationLink(value: festival) { EditionRow(festival: festival) }
                        .listRowBackground(Color.clear)
                }
            }
        }
        .passportListStyle()
        .navigationTitle("Earlier records")
    }
}

private struct PassportRecap: View {
    let attended: [WLFestival]
    let years: [Int]
    @State private var selectedYear: Int

    init(attended: [WLFestival], years: [Int]) {
        self.attended = attended
        self.years = years
        _selectedYear = State(initialValue: years.first ?? Calendar.current.component(.year, from: .now))
    }

    private var editions: [WLFestival] { attended.filter { $0.passportYear == selectedYear } }

    var body: some View {
        List {
            Section {
                Picker("Year", selection: $selectedYear) {
                    ForEach(years, id: \.self) { year in Text(year.formatted(.number.grouping(.never))).tag(year) }
                }
                Text("\(editions.count) editions attended")
                if let top = editions.first { Text("Your top edition: \(top.passportTitle)") }
                ShareLink(item: ([String(selectedYear) + " on WristList"] + editions.map(\.passportTitle))
                    .joined(separator: "\n")) {
                    Label("Share edition names", systemImage: "square.and.arrow.up").frame(minHeight: 44)
                }
            } footer: {
                Text("The recap shares the edition names in your personal order for the year.")
            }
            .listRowBackground(Color.clear)
            Section("Your order") {
                ForEach(Array(editions.enumerated()), id: \.element.id) { index, festival in
                    NavigationLink(value: festival) { EditionRow(festival: festival, rank: index + 1) }
                        .listRowBackground(Color.clear)
                }
            }
        }
        .passportListStyle()
        .navigationTitle("Annual recap")
    }
}
