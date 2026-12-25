import Foundation
import SwiftData

nonisolated enum EditionSchedule: Equatable, Sendable {
    case upcoming, inProgress, past, unknown
}

extension WLFestival {
    var isManualEdition: Bool { manualEditionYear != nil }
    var isLegacyEdition: Bool { catalogSourceURL == nil && !isManualEdition }
    var isSampleEdition: Bool { isLegacyEdition && !id.hasPrefix("discovered-") }
    var hasEditionDates: Bool { manualDatesKnown ?? !id.hasPrefix("discovered-") }

    var passportYear: Int {
        manualEditionYear ?? DateFormatting.editionCalendar.component(.year, from: startDate)
    }

    var passportTitle: String {
        if isLegacyEdition && !hasEditionDates { return name }
        let title = name.hasSuffix(" \(passportYear)") ? name : "\(name) \(passportYear)"
        guard let editionLabel, !editionLabel.isEmpty else { return title }
        return "\(title) · \(editionLabel)"
    }

    var passportDates: String {
        guard hasEditionDates else { return "Dates unknown" }
        let format = DateFormatting.editionDateStyle
        if startDate == endDate { return startDate.formatted(format) }
        return "\(startDate.formatted(format)) – \(endDate.formatted(format))"
    }

    var seriesKey: String {
        catalogSeriesID ?? FestivalSearchService.normalizedSearchText(festivalSeriesName)
    }

    var passportLocation: String {
        [city, state, country].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    func schedule(on now: Date = .now) -> EditionSchedule {
        guard hasEditionDates else { return .unknown }
        let today = DateFormatting.editionDay(from: now)
        if today < startDate { return .upcoming }
        if today > endDate { return .past }
        return .inProgress
    }

    func allowsGoing(on now: Date = .now) -> Bool {
        if hasEditionDates { return schedule(on: now) != .past }
        return passportYear >= Calendar.current.component(.year, from: now)
    }

    func allowsAttendance(on now: Date = .now) -> Bool {
        if hasEditionDates { return schedule(on: now) != .upcoming }
        return passportYear <= Calendar.current.component(.year, from: now)
    }

    var suggestedAttendanceDate: Date {
        guard hasEditionDates else { return .now }
        return min(DateFormatting.localDay(from: endDate), .now)
    }
}

extension DateFormatting {
    // Store date-only edition fields at UTC midnight, independent of where someone opens the app.
    static var editionCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    static var editionDateStyle: Date.FormatStyle {
        Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: editionCalendar.timeZone)
    }

    static func editionDay(from localDate: Date) -> Date {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: localDate)
        return editionCalendar.date(from: parts) ?? editionCalendar.startOfDay(for: localDate)
    }

    static func localDay(from editionDate: Date) -> Date {
        let parts = editionCalendar.dateComponents([.year, .month, .day], from: editionDate)
        return Calendar.current.date(from: parts) ?? editionDate
    }
}

struct EditionDraft {
    var name = ""
    var label = ""
    var year = Calendar.current.component(.year, from: .now)
    var city = ""
    var state = ""
    var country = ""
    var venue = ""
    var genre = ""
    var datesKnown = false
    var start = Date.now
    var end = Date.now

    init() {}

    init(festival: WLFestival) {
        name = festival.isManualEdition ? festival.name : festival.festivalSeriesName
        label = festival.editionLabel ?? ""
        year = festival.hasEditionDates ? festival.passportYear : year
        if festival.isManualEdition {
            city = festival.city
            state = festival.state
            country = festival.country
            venue = festival.venue
            genre = festival.genres.first ?? ""
        }
        datesKnown = festival.hasEditionDates
        if datesKnown {
            start = DateFormatting.localDay(from: festival.startDate)
            end = DateFormatting.localDay(from: festival.endDate)
        }
    }
}

struct ComparisonPlacement {
    let referenceIDs: [String]
    private(set) var lowerBound: Int
    private(set) var upperBound: Int

    init(referenceIDs: [String]) {
        self.referenceIDs = referenceIDs
        lowerBound = 0
        upperBound = referenceIDs.count
    }

    var opponentID: String? {
        guard lowerBound < upperBound else { return nil }
        return referenceIDs[pivot]
    }

    var position: Int? { lowerBound == upperBound ? lowerBound : nil }

    private var pivot: Int { lowerBound + (upperBound - lowerBound) / 2 }

    mutating func chooseCurrent(_ prefersCurrent: Bool) {
        guard lowerBound < upperBound else { return }
        if prefersCurrent {
            upperBound = pivot
        } else {
            lowerBound = pivot + 1
        }
    }
}

@MainActor
enum PassportStore {
    static func profile(in context: ModelContext) throws -> WLProfile {
        let id = WristlistDataController.currentUserID
        let matching = FetchDescriptor<WLProfile>(predicate: #Predicate { $0.id == id })
        if let profile = try context.fetch(matching).first { return profile }
        let profile = WLProfile(id: id, displayName: "", username: "", bio: "", homeCity: "",
                                avatarInitials: "", palette: .ember, followers: 0, following: 0,
                                currentStreak: 0, privacy: .privateProfile, notificationsEnabled: false,
                                reviewLikesEnabled: false)
        context.insert(profile)
        try WristlistDataController.saveIfNeeded(context)
        return profile
    }

    static func saveEdition(_ draft: EditionDraft, editing existing: WLFestival? = nil,
                            in context: ModelContext) throws -> WLFestival {
        guard existing?.catalogSourceURL == nil, existing?.isSampleEdition != true else {
            throw PassportError.readOnlyEdition
        }

        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let city = draft.city.trimmingCharacters(in: .whitespacesAndNewlines)
        let region = draft.state.trimmingCharacters(in: .whitespacesAndNewlines)
        let country = draft.country.trimmingCharacters(in: .whitespacesAndNewlines)
        let venue = draft.venue.trimmingCharacters(in: .whitespacesAndNewlines)
        let genre = draft.genre.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalize = FestivalSearchService.normalizedSearchText
        guard !normalize(name).isEmpty else { throw PassportError.missingName }
        guard [name, city, region, country, venue, genre, label].allSatisfy({ $0.count <= 120 }) else {
            throw PassportError.fieldsTooLong
        }

        guard (1900...2200).contains(draft.year) else { throw PassportError.invalidYear }
        let start = draft.datesKnown ? DateFormatting.editionDay(from: draft.start) :
            DateFormatting.date(year: draft.year, month: 1, day: 1)
        let end = draft.datesKnown ? DateFormatting.editionDay(from: draft.end) : start
        if draft.datesKnown {
            guard start <= end, DateFormatting.editionCalendar.component(.year, from: start) == draft.year else {
                throw PassportError.invalidDates
            }
        }

        let festivals = try context.fetch(FetchDescriptor<WLFestival>())
        if let duplicate = festivals.first(where: { candidate in
            guard candidate.id != existing?.id, !candidate.isLegacyEdition,
                  normalize(candidate.festivalSeriesName) == normalize(name),
                  candidate.passportYear == draft.year,
                  city.isEmpty || candidate.city.isEmpty || normalize(candidate.city) == normalize(city),
                  region.isEmpty || candidate.state.isEmpty || normalize(candidate.state) == normalize(region),
                  country.isEmpty || candidate.country.isEmpty || normalize(candidate.country) == normalize(country),
                  label.isEmpty || candidate.editionLabel == nil || normalize(candidate.editionLabel ?? "") == normalize(label)
            else { return false }
            if !draft.datesKnown || !candidate.hasEditionDates { return true }
            return start <= candidate.endDate && candidate.startDate <= end
        }) {
            throw PassportError.duplicateEdition(duplicate.passportTitle)
        }

        if existing?.status == .attended,
           (draft.year > Calendar.current.component(.year, from: .now) ||
            draft.datesKnown && start > DateFormatting.editionDay(from: .now)) {
            throw PassportError.futureAttendance
        }

        let festival = existing ?? WLFestival(
            id: UUID().uuidString, name: name, city: city, state: region, country: country, venue: venue,
            startDate: start, endDate: end, genres: [], lineup: [], summary: "", detailDescription: "",
            palette: .ember, communityRating: 0, communityReviewCount: 0, lineupScore: 0, productionScore: 0,
            venueScore: 0, organizationScore: 0, valueScore: 0, friendNames: [], isTrending: false,
            isRecommended: false, isNearUser: false
        )
        // Converting a legacy lookup keeps its ID and personal records, and removes guessed metadata.
        if festival.isLegacyEdition, existing != nil, festival.status == .attended {
            let activeOrder = rankings(in: festivals)
            let archiveOrder = rankings(in: festivals, archive: true).filter { $0.id != festival.id }
            assignRanks(activeOrder + [festival])
            assignRanks(archiveOrder)
        }
        festival.name = name
        festival.editionLabel = label.isEmpty ? nil : label
        festival.city = city
        festival.state = region
        festival.country = country
        festival.venue = venue
        festival.genres = genre.isEmpty ? [] : [genre]
        festival.startDate = start
        festival.endDate = end
        festival.manualEditionYear = draft.year
        festival.manualDatesKnown = draft.datesKnown
        festival.summary = ""
        festival.detailDescription = ""
        festival.updatedAt = .now
        if existing == nil { context.insert(festival) }
        try WristlistDataController.saveIfNeeded(context)
        return festival
    }

    static func deleteUnusedEdition(_ festival: WLFestival, in context: ModelContext) throws {
        guard festival.isManualEdition else { throw PassportError.readOnlyEdition }
        guard festival.status == .none, try ownReview(for: festival, in: context) == nil else {
            throw PassportError.editionInUse
        }
        context.delete(festival)
        try WristlistDataController.saveIfNeeded(context)
    }

    static func rankings(in festivals: [WLFestival], archive: Bool = false) -> [WLFestival] {
        festivals.filter { $0.isLegacyEdition == archive && $0.status == .attended }
            .sorted { first, second in
                let firstRank = first.personalRank > 0 ? first.personalRank : Int.max
                let secondRank = second.personalRank > 0 ? second.personalRank : Int.max
                if firstRank != secondRank { return firstRank < secondRank }
                return first.id < second.id
            }
    }

    static func setStatus(_ status: AttendanceStatus, for festival: WLFestival,
                          attendedOn: Date? = nil, in context: ModelContext) throws {
        let festivals = try context.fetch(FetchDescriptor<WLFestival>())
        var order = rankings(in: festivals, archive: festival.isLegacyEdition)
        if status == .attended {
            let date = attendedOn ?? festival.attendedDate ?? festival.suggestedAttendanceDate
            guard date <= .now, festival.allowsAttendance() else {
                throw PassportError.futureAttendance
            }
            festival.attendedDate = date
            if !order.contains(where: { $0.id == festival.id }) { order.append(festival) }
        } else {
            guard status != .going || festival.allowsGoing() else { throw PassportError.pastPlan }
            if festival.status == .attended, try ownReview(for: festival, in: context) != nil {
                throw PassportError.attendanceHasReview
            }
            festival.attendedDate = nil
            festival.personalRank = 0
            order.removeAll { $0.id == festival.id }
        }
        festival.status = status
        festival.isSaved = status == .saved || status == .wantToGo || status == .going
        festival.updatedAt = .now
        assignRanks(order)
        try WristlistDataController.saveIfNeeded(context)
    }

    static func place(_ festival: WLFestival, using placement: ComparisonPlacement,
                      in context: ModelContext) throws {
        var order = rankings(in: try context.fetch(FetchDescriptor<WLFestival>()), archive: festival.isLegacyEdition)
        guard festival.status == .attended, let index = placement.position else { throw PassportError.rankingChanged }
        order.removeAll { $0.id == festival.id }
        guard order.map(\.id) == placement.referenceIDs else { throw PassportError.rankingChanged }
        order.insert(festival, at: index)
        assignRanks(order)
        try WristlistDataController.saveIfNeeded(context)
    }

    static func move(_ festival: WLFestival, by offset: Int, in context: ModelContext) throws {
        var order = rankings(in: try context.fetch(FetchDescriptor<WLFestival>()), archive: festival.isLegacyEdition)
        guard let index = order.firstIndex(where: { $0.id == festival.id }),
              order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        assignRanks(order)
        try WristlistDataController.saveIfNeeded(context)
    }

    private static func assignRanks(_ festivals: [WLFestival]) {
        for (index, festival) in festivals.enumerated() where festival.personalRank != index + 1 {
            festival.personalRank = index + 1
        }
    }

    static func ownReview(for festival: WLFestival, in context: ModelContext) throws -> WLReview? {
        try ownReviews(for: festival, in: context).first
    }

    private static func ownReviews(for festival: WLFestival, in context: ModelContext) throws -> [WLReview] {
        let editionID = festival.id
        let userID = WristlistDataController.currentUserID
        return try context.fetch(FetchDescriptor<WLReview>(
            predicate: #Predicate { $0.festivalID == editionID && $0.userID == userID },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.id)]
        ))
    }

    static func saveMemory(for festival: WLFestival, score: Double?, lineup: Double?, vibe: Double?,
                           notes: String, sets: String, in context: ModelContext) throws {
        guard festival.status == .attended else { throw PassportError.attendanceRequired }
        let text = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let artists = sets.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 4_000, artists.count <= 600 else { throw PassportError.memoryTooLong }
        guard !text.isEmpty || !artists.isEmpty || score != nil || lineup != nil || vibe != nil else {
            throw PassportError.emptyMemory
        }
        guard [score, lineup, vibe].compactMap({ $0 }).allSatisfy({ (0...10).contains($0) }) else {
            throw PassportError.invalidRating
        }

        let profile = try profile(in: context)
        let existing = try ownReviews(for: festival, in: context)
        let attendedDate = festival.attendedDate ?? festival.suggestedAttendanceDate
        let review = existing.first ?? WLReview(
            id: UUID().uuidString, festivalID: festival.id, userID: profile.id,
            userName: profile.displayName, userHandle: profile.username, userInitials: profile.avatarInitials,
            userPalette: profile.palette, attendedDate: attendedDate, overallScore: 0,
            lineupScore: 0, productionScore: 0, venueScore: 0, organizationScore: 0, valueScore: 0,
            reviewText: "", favoritePerformances: [], isVisibleToFriends: false, likeCount: 0, commentCount: 0,
            isCurrentUser: true
        )
        review.attendedDate = attendedDate
        review.omitsOverallScore = score == nil
        review.overallScore = score ?? 0
        review.journalLineupScore = lineup
        review.journalVibeScore = vibe
        review.reviewText = text
        review.favoritePerformances = artists.split(whereSeparator: { $0.isNewline || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        review.isVisibleToFriends = false
        review.updatedAt = .now
        if existing.isEmpty { context.insert(review) }
        try WristlistDataController.saveIfNeeded(context)
    }

    static func deleteMemory(for festival: WLFestival, in context: ModelContext) throws {
        let reviews = try ownReviews(for: festival, in: context)
        for review in reviews {
            let id = review.id
            let comments = try context.fetch(FetchDescriptor<WLComment>(predicate: #Predicate { $0.reviewID == id }))
            for comment in comments { context.delete(comment) }
            context.delete(review)
        }
        try WristlistDataController.saveIfNeeded(context)
    }
}

private enum PassportError: LocalizedError {
    case missingName, fieldsTooLong, invalidYear, invalidDates, duplicateEdition(String), readOnlyEdition
    case futureAttendance, pastPlan, attendanceHasReview, attendanceRequired, rankingChanged
    case memoryTooLong, emptyMemory, invalidRating, editionInUse

    var errorDescription: String? {
        switch self {
        case .missingName: "Enter a festival name."
        case .fieldsTooLong: "Keep each edition field to 120 characters or fewer."
        case .invalidYear: "Enter a year between 1900 and 2200."
        case .invalidDates: "Use a start date in the edition year and an end date on or after it."
        case .duplicateEdition(let title): "\(title) is already in WristList. Open that edition from Discover."
        case .readOnlyEdition: "Only personal editions and older lookups can be edited here."
        case .futureAttendance: "You can log attendance once the edition starts."
        case .pastPlan: "You can mark future or in-progress editions as Going."
        case .attendanceHasReview: "Delete your review before removing attendance for this edition."
        case .attendanceRequired: "Log attendance before adding a review."
        case .rankingChanged: "Your order changed. Start a new comparison to use your latest rankings."
        case .memoryTooLong: "Keep reviews under 4,000 characters and favorite sets under 600."
        case .emptyMemory: "Add a note, a favorite set, or a rating to save your review."
        case .invalidRating: "Ratings must be between 0 and 10."
        case .editionInUse: "Remove the edition from My Festivals and delete its review before deleting the entry."
        }
    }
}
