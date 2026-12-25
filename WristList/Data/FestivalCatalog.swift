import Foundation
import SwiftData

@MainActor
enum FestivalCatalog {
    static let checkedDate = DateFormatting.date(year: 2026, month: 12, day: 22)

    // IDs identify a specific edition or weekend. Corrections are applied to the same ID.
    static func install(in context: ModelContext) throws {
        let existing = try context.fetch(FetchDescriptor<WLFestival>())
        let byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        let receivedServerCatalog = try context.fetchCount(FetchDescriptor<WLAppMetadata>(
            predicate: #Predicate { $0.key == "community-catalog-v1" }
        )) > 0

        for entry in editions {
            if let festival = byID[entry.id] {
                if !receivedServerCatalog { entry.apply(to: festival) }
            } else {
                let festival = WLFestival(
                    id: entry.id, name: entry.name, city: entry.city, state: entry.state,
                    venue: entry.venue, startDate: entry.start, endDate: entry.end,
                    genres: entry.genres, lineup: entry.artists, summary: "", detailDescription: "",
                    palette: .ember, communityRating: 0, communityReviewCount: 0, lineupScore: 0,
                    productionScore: 0, venueScore: 0, organizationScore: 0, valueScore: 0,
                    friendNames: [], isTrending: false, isRecommended: false, isNearUser: false
                )
                entry.apply(to: festival)
                context.insert(festival)
            }
        }
        try WristlistDataController.saveIfNeeded(context)
    }

    private struct Entry {
        let id: String
        let series: String
        let name: String
        let label: String?
        let city: String
        let state: String
        let venue: String
        let start: Date
        let end: Date
        let genres: [String]
        let artists: [String]
        let source: String

        init(_ id: String, _ series: String, _ name: String, _ label: String?, _ city: String,
             _ state: String, _ venue: String, _ year: Int, _ month: Int, _ first: Int, _ last: Int,
             _ genres: [String], _ artists: [String], _ source: String) {
            self.id = "catalog-\(id)"
            self.series = series
            self.name = name
            self.label = label
            self.city = city
            self.state = state
            self.venue = venue
            start = DateFormatting.date(year: year, month: month, day: first)
            end = DateFormatting.date(year: year, month: month, day: last)
            self.genres = genres
            self.artists = artists
            self.source = source
        }

        func apply(to festival: WLFestival) {
            if festival.name != name { festival.name = name }
            if festival.city != city { festival.city = city }
            if festival.state != state { festival.state = state }
            if festival.venue != venue { festival.venue = venue }
            if festival.startDate != start { festival.startDate = start }
            if festival.endDate != end { festival.endDate = end }
            if festival.genres != genres { festival.genres = genres }
            if festival.lineup != artists { festival.lineup = artists }
            if festival.catalogSourceURL != source { festival.catalogSourceURL = source }
            if festival.catalogSeriesID != series { festival.catalogSeriesID = series }
            if festival.editionLabel != label { festival.editionLabel = label }
        }
    }

    private static let editions: [Entry] = [
        Entry("edc-las-vegas-2026", "edc-las-vegas", "EDC Las Vegas", nil, "Las Vegas", "NV",
              "Las Vegas Motor Speedway", 2026, 5, 15, 17, ["Electronic"],
              ["Kaskade", "John Summit", "Martin Garrix", "Underworld", "Seven Lions"],
              "https://press.insomniac.com/blog/edc-las-vegas-2026-drops-200-artist-lineup-for-30th-anniversary-this-may"),
        Entry("edc-las-vegas-2027-dusk", "edc-las-vegas", "EDC Las Vegas", "Dusk", "Las Vegas", "NV",
              "Las Vegas Motor Speedway", 2027, 5, 14, 16, ["Electronic"], [],
              "https://press.insomniac.com/blog/insomniac-announces-12-days-of-edc-2027-dusk-till-dawn-in-las-vegas-may-13-24"),
        Entry("edc-las-vegas-2027-dawn", "edc-las-vegas", "EDC Las Vegas", "Dawn", "Las Vegas", "NV",
              "Las Vegas Motor Speedway", 2027, 5, 21, 23, ["Electronic"], [],
              "https://press.insomniac.com/blog/insomniac-announces-12-days-of-edc-2027-dusk-till-dawn-in-las-vegas-may-13-24"),
        Entry("beyond-socal-2026", "beyond-socal", "Beyond Wonderland SoCal", nil, "San Bernardino", "CA",
              "NOS Events Center", 2026, 3, 27, 28, ["Electronic"], ["GRiZ"],
              "https://press.insomniac.com/blog/beyond-wonderland-socal-announces-full-lineup-for-2026-edition-at-nos-event-center"),
        Entry("coachella-2027-w1", "coachella", "Coachella", "Weekend 1", "Indio", "CA",
              "Empire Polo Club", 2027, 4, 9, 11, ["Pop", "Indie", "Electronic"],
              ["Dua Lipa", "SZA", "Barry Can't Swim"],
              "https://www.coachella.com/lineup"),
        Entry("coachella-2027-w2", "coachella", "Coachella", "Weekend 2", "Indio", "CA",
              "Empire Polo Club", 2027, 4, 16, 18, ["Pop", "Indie", "Electronic"],
              ["Dua Lipa", "SZA", "Barry Can't Swim"],
              "https://www.coachella.com/lineup"),
        Entry("ultra-miami-2027", "ultra-miami", "Ultra Music Festival", nil, "Miami", "FL",
              "Bayfront Park", 2027, 3, 26, 28, ["Electronic"], ["Pretty Lights", "Kaskade", "ROMY"],
              "https://ultramusicfestival.com/lineup"),
        Entry("ultra-miami-2026", "ultra-miami", "Ultra Music Festival", nil, "Miami", "FL",
              "Bayfront Park", 2026, 3, 27, 29, ["Electronic"], ["Dennis Cruz B2B Seth Troxler", "Juliet Fox"],
              "https://ultramusicfestival.com/news/ultra-music-festival-reveals-phase-3-lineup-for-2026-edition")
    ]
}
