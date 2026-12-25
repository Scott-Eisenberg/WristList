import SwiftData
import SwiftUI

struct EditionDiscoveryView: View {
    @Environment(CommunitySession.self) private var community
    @Environment(\.modelContext) private var context
    @State private var suggesting = false
    @State private var catalogUnavailable = false
    @Query(sort: \WLFestival.startDate) private var festivals: [WLFestival]
    @State private var query = ""
    @State private var timing = DiscoveryPeriod.all
    @State private var genre = ""
    @State private var sortByName = false
    @State private var addingEdition = false
    @State private var path: [WLFestival] = []

    private var editions: [WLFestival] { festivals.filter { !$0.isLegacyEdition } }

    private var matchingEditions: [WLFestival] {
        let tokens = FestivalSearchService.normalizedSearchText(query).split(separator: " ")
        let result = editions.filter { edition in
            let searchable = FestivalSearchService.normalizedSearchText(
                ([edition.passportTitle, edition.passportLocation, edition.venue] + edition.genres + edition.lineup)
                    .joined(separator: " ")
            )
            return tokens.allSatisfy { searchable.contains($0) }
                && (genre.isEmpty || edition.genres.contains(genre))
                && timing.includes(edition.schedule())
        }
        if sortByName {
            return result.sorted { $0.passportTitle.localizedStandardCompare($1.passportTitle) == .orderedAscending }
        }
        return result
    }

    private var recommendedGenre: String? {
        PassportStore.rankings(in: editions).first?.genres.first
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        DiscoveryHeader(recommendedGenre: recommendedGenre) { selectedGenre in
                            timing = .upcoming
                            genre = selectedGenre
                            query = ""
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }

                Section {
                    EditionSearchField(query: $query)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    DiscoveryFilters(timing: $timing, genre: $genre, sortByName: $sortByName,
                                     genres: FestivalSearchService.availableGenres(from: editions))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                DiscoveryResults(editions: matchingEditions, sortByName: sortByName)

                Section {
                    Button("Add a personal edition", systemImage: "plus") { addingEdition = true }
                        .frame(minHeight: 44, alignment: .leading)
                    if community.account != nil {
                        Button("Suggest a catalog edition", systemImage: "text.badge.plus") { suggesting = true }
                            .frame(minHeight: 44, alignment: .leading)
                    }
                } footer: {
                    Text(catalogUnavailable
                         ? "Showing saved catalog information. Pull to refresh when connected."
                         : "Organizer-sourced dates can change. Personal editions are private.")
                }
            }
            .passportListStyle()
            .navigationTitle("Discover")
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add edition", systemImage: "plus") { addingEdition = true }
                }
            }
            .navigationDestination(for: WLFestival.self) { EditionPage(festival: $0) }
            .sheet(isPresented: $addingEdition) {
                EditionEditor { festival in path.append(festival) }
            }
            .sheet(isPresented: $suggesting) { CommunityEditionSuggestion() }
            .task { await refreshCatalog() }
            .refreshable { await refreshCatalog() }
        }
    }

    private func refreshCatalog() async {
        guard community.isConfigured else { return }
        do {
            let editions = try await community.catalog()
            try Task.checkCancellation()
            try CommunityJournalSync.refreshCatalog(editions, in: context)
            catalogUnavailable = false
        } catch is CancellationError { }
        catch {
            context.rollback()
            catalogUnavailable = true
        }
    }
}

private struct EditionSearchField: View {
    @Binding var query: String
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").passportSecondaryText().accessibilityHidden(true)
            TextField("Festival, city, or artist", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit { searchFocused = false }
                .accessibilityIdentifier("edition-search")
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(WristlistTheme.secondaryText(for: colorScheme))
                .allowsHitTesting(false)
        }
    }
}

private struct DiscoveryHeader: View {
    let recommendedGenre: String?
    let selectGenre: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Find your next festival.")
                .font(.system(.largeTitle, design: .serif, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("Save a weekend for later or look up an edition you’ve already been to.")
                .passportSecondaryText()
            if let recommendedGenre {
                Button {
                    selectGenre(recommendedGenre)
                } label: {
                    Label("Upcoming \(recommendedGenre) festivals", systemImage: "arrow.up.right")
                        .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.borderless)
                Text("Based on the first genre of your top-ranked edition.")
                    .font(.footnote)
                    .passportSecondaryText()
            }
        }
        .padding(.vertical, 8)
    }
}

private enum DiscoveryPeriod: String, CaseIterable, Identifiable {
    case all = "All dates"
    case upcoming = "Upcoming"
    case past = "Past"
    case unknown = "Dates unknown"

    var id: Self { self }

    func includes(_ schedule: EditionSchedule) -> Bool {
        switch self {
        case .all: true
        case .upcoming: schedule == .upcoming || schedule == .inProgress
        case .past: schedule == .past
        case .unknown: schedule == .unknown
        }
    }
}

private struct DiscoveryFilters: View {
    @Binding var timing: DiscoveryPeriod
    @Binding var genre: String
    @Binding var sortByName: Bool
    let genres: [String]

    var body: some View {
        ViewThatFits {
            HStack(spacing: 16) { filters }
            VStack(alignment: .leading, spacing: 0) { filters }
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var filters: some View {
        Picker("Dates", selection: $timing) {
            ForEach(DiscoveryPeriod.allCases) { period in Text(period.rawValue).tag(period) }
        }
        .accessibilityIdentifier("discovery-period")
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(minHeight: 44)

        Picker("Genre", selection: $genre) {
            Text("All genres").tag("")
            ForEach(genres, id: \.self) { Text($0).tag($0) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(minHeight: 44)

        Picker("Sort", selection: $sortByName) {
            Text("By date").tag(false)
            Text("By name").tag(true)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(minHeight: 44)
    }
}

private struct DiscoveryResults: View {
    let editions: [WLFestival]
    let sortByName: Bool

    var body: some View {
        if editions.isEmpty {
            ContentUnavailableView("No matching editions", systemImage: "magnifyingglass",
                                   description: Text("Try another search or add a personal edition below."))
                .listRowBackground(Color.clear)
        } else if sortByName {
            Section("Editions") { rows(editions) }
        } else {
            let upcoming = editions.filter { $0.schedule() == .upcoming || $0.schedule() == .inProgress }
            let past = editions.filter { $0.schedule() == .past }
            let unknown = editions.filter { $0.schedule() == .unknown }
            if !upcoming.isEmpty { Section("Upcoming") { rows(upcoming) } }
            if !past.isEmpty { Section("Past editions") { rows(Array(past.reversed())) } }
            if !unknown.isEmpty { Section("Dates unknown") { rows(unknown) } }
        }
    }

    private func rows(_ festivals: [WLFestival]) -> some View {
        ForEach(festivals) { festival in
            NavigationLink(value: festival) { EditionRow(festival: festival) }
                .listRowBackground(Color.clear)
        }
    }
}

struct EditionRow: View {
    let festival: WLFestival
    var rank: Int? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var rowDetails: String {
        let location = festival.isLegacyEdition && !festival.hasEditionDates ? "" : festival.cityState
        return [location, festival.passportDates].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            if let rank {
                Text(rank, format: .number)
                    .font(.system(.title2, design: .monospaced, weight: .semibold))
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Rank \(rank)")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(festival.passportTitle).font(.headline)
                Text(rowDetails).font(.subheadline).passportSecondaryText()
                if festival.status != .none && rank == nil {
                    Label(festival.status.title, systemImage: festival.status.systemImage)
                        .font(.caption.weight(.medium))
                        .passportSecondaryText()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(WristlistTheme.primaryText(for: colorScheme))
        .padding(.vertical, 5)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

private struct PassportListStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: 840)
            .frame(maxWidth: .infinity)
            .background(WristlistTheme.appBackground(for: colorScheme))
    }
}

extension View {
    func passportListStyle() -> some View {
        modifier(PassportListStyle())
    }
}

private struct PassportSecondaryText: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.foregroundStyle(WristlistTheme.secondaryText(for: colorScheme))
    }
}

extension View {
    func passportSecondaryText() -> some View {
        modifier(PassportSecondaryText())
    }
}
