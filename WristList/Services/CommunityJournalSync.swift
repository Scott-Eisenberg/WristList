import CryptoKit
import Foundation
import SwiftData

@MainActor
enum CommunityJournalSync {
    private static let marker = "community-journal-link-v1"

    struct Bookmark: Codable {
        let account: String
        let server: String
        let revision: Int
        let fingerprint: String
    }

    static func synchronize(session: CommunitySession, in context: ModelContext) async throws -> String {
        guard let account = session.account?.id else { throw failure("Sign in to sync your journal.") }
        let server = session.serverIdentity
        let existingMarker = try context.fetch(FetchDescriptor<WLAppMetadata>(
            predicate: #Predicate { $0.key == "community-journal-link-v1" }
        )).first
        let bookmark = try existingMarker.map { try JSONDecoder().decode(Bookmark.self, from: Data($0.value.utf8)) }
        guard bookmark == nil || (bookmark?.account == account && bookmark?.server == server) else {
            throw failure("This device’s journal is linked to a different account. Sign in with that account to sync it.")
        }

        let local = try snapshot(in: context)
        let localFingerprint = try fingerprint(local)
        let catalog = try await session.catalog()
        let remote = try await session.journal()
        guard session.account?.id == account else { throw CancellationError() }
        let remoteFingerprint = try fingerprint(remote.entries)
        if try fingerprint(snapshot(in: context)) != localFingerprint {
            throw failure("Your journal changed during sync. Try again.")
        }

        let decision = decision(local: localFingerprint, remote: remoteFingerprint,
                                baseline: bookmark?.fingerprint,
                                localEmpty: local.isEmpty, remoteNeverSynced: remote.revision == 0)
        let revision: Int
        let synchronized: String
        let message: String
        switch decision {
        case .unchanged:
            revision = remote.revision
            synchronized = localFingerprint
            message = "Journal is up to date."
        case .upload:
            let saved = try await session.putJournal(CommunityJournal(revision: remote.revision, entries: local))
            guard session.account?.id == account else { throw CancellationError() }
            revision = saved.revision
            synchronized = try fingerprint(saved.entries)
            message = "Journal synced to your account."
        case .download:
            try applyCatalog(catalog, in: context)
            try restore(remote.entries, in: context)
            revision = remote.revision
            synchronized = try fingerprint(snapshot(in: context))
            message = "Account journal restored to this device."
        case .conflict:
            throw failure("Both journals contain different changes. Both copies were kept. Sync can resume after the journals match.")
        }

        let encoded = try JSONEncoder().encode(Bookmark(account: account, server: server,
                                                        revision: revision, fingerprint: synchronized))
        let value = String(decoding: encoded, as: UTF8.self)
        if let existingMarker { existingMarker.value = value }
        else { context.insert(WLAppMetadata(key: marker, value: value)) }
        try WristlistDataController.saveIfNeeded(context)
        return message
    }

    enum Decision: Equatable { case unchanged, upload, download, conflict }

    static func decision(local: String, remote: String, baseline: String?,
                         localEmpty: Bool, remoteNeverSynced: Bool) -> Decision {
        if local == remote { return .unchanged }
        if let baseline {
            if local == baseline { return .download }
            if remote == baseline { return .upload }
            return .conflict
        }
        if localEmpty { return .download }
        if remoteNeverSynced { return .upload }
        return .conflict
    }

    static func unlinkDeletedAccount(_ account: String, server: String, in context: ModelContext) throws {
        let markers = try context.fetch(FetchDescriptor<WLAppMetadata>(
            predicate: #Predicate { $0.key == "community-journal-link-v1" }
        ))
        for marker in markers {
            let bookmark = try JSONDecoder().decode(Bookmark.self, from: Data(marker.value.utf8))
            if bookmark.account == account && bookmark.server == server { context.delete(marker) }
        }
        try WristlistDataController.saveIfNeeded(context)
    }

    static func refreshCatalog(_ editions: [CommunityEdition], in context: ModelContext) throws {
        try applyCatalog(editions, in: context)
        try WristlistDataController.saveIfNeeded(context)
    }

    private static func applyCatalog(_ editions: [CommunityEdition], in context: ModelContext) throws {
        let festivals = try context.fetch(FetchDescriptor<WLFestival>())
        let byID = Dictionary(uniqueKeysWithValues: festivals.map { ($0.id, $0) })
        for edition in editions {
            guard edition.id.hasPrefix("catalog-"), let source = URL(string: edition.source),
                  source.scheme == "https", source.host != nil, source.user == nil,
                  let start = date(edition.start), let end = date(edition.end), start <= end else {
                throw failure("The server returned an invalid catalog edition.")
            }
            let festival = byID[edition.id] ?? makeFestival(id: edition.id, name: edition.name, start: start, end: end)
            if festival.name != edition.name { festival.name = edition.name }
            if festival.city != edition.city { festival.city = edition.city }
            if festival.state != edition.region { festival.state = edition.region }
            if festival.country != "United States" { festival.country = "United States" }
            if festival.venue != edition.venue { festival.venue = edition.venue }
            if festival.genres != edition.genres { festival.genres = edition.genres }
            if festival.lineup != edition.artists { festival.lineup = edition.artists }
            if festival.startDate != start { festival.startDate = start }
            if festival.endDate != end { festival.endDate = end }
            if festival.catalogSeriesID != edition.series { festival.catalogSeriesID = edition.series }
            if festival.catalogSourceURL != edition.source { festival.catalogSourceURL = edition.source }
            if festival.editionLabel != edition.label { festival.editionLabel = edition.label }
            if byID[edition.id] == nil { context.insert(festival) }
        }
        if !editions.isEmpty, try context.fetchCount(FetchDescriptor<WLAppMetadata>(
            predicate: #Predicate { $0.key == "community-catalog-v1" }
        )) == 0 {
            context.insert(WLAppMetadata(key: "community-catalog-v1", value: "true"))
        }
    }

    private static func snapshot(in context: ModelContext) throws -> [CommunityJournalEntry] {
        let own = WristlistDataController.currentUserID
        let reviews = try context.fetch(FetchDescriptor<WLReview>(
            predicate: #Predicate { $0.userID == own }, sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        ))
        let byEdition = Dictionary(reviews.map { ($0.festivalID, $0) }, uniquingKeysWith: { newest, _ in newest })
        let festivals = try context.fetch(FetchDescriptor<WLFestival>()).filter { !$0.isLegacyEdition }
        let order = PassportStore.rankings(in: festivals)
        let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element.id, $0.offset + 1) })
        return festivals.compactMap { festival in
            guard festival.status != .none || festival.isManualEdition else { return nil }
            let manual = festival.isManualEdition ? CommunityManualEdition(
                name: festival.name, label: festival.editionLabel ?? "", city: festival.city,
                region: festival.state, country: festival.country, venue: festival.venue,
                genre: festival.genres.first ?? "", year: festival.passportYear,
                start: festival.hasEditionDates ? day(festival.startDate) : nil,
                end: festival.hasEditionDates ? day(festival.endDate) : nil
            ) : nil
            // Earlier lookups converted in place retain their legacy local IDs.
            let edition = remoteEditionID(for: festival)
            let review = festival.status == .attended ? byEdition[festival.id].map {
                CommunityReview(notes: $0.reviewText, sets: $0.favoritePerformances,
                                score: $0.omitsOverallScore == true ? nil : $0.overallScore,
                                lineup: $0.journalLineupScore, vibe: $0.journalVibeScore)
            } : nil
            return CommunityJournalEntry(edition: edition, manual: manual, status: festival.status.rawValue,
                                         rank: ranks[festival.id] ?? 0, review: review,
                                         attended: festival.attendedDate.map { day(DateFormatting.editionDay(from: $0)) })
        }
    }

    private static func restore(_ entries: [CommunityJournalEntry], in context: ModelContext) throws {
        let own = WristlistDataController.currentUserID
        let profile = try context.fetch(FetchDescriptor<WLProfile>(predicate: #Predicate { $0.id == own })).first
        let festivals = try context.fetch(FetchDescriptor<WLFestival>()).filter { !$0.isLegacyEdition }
        let byID = Dictionary(festivals.map { (remoteEditionID(for: $0), $0) }, uniquingKeysWith: { old, _ in old })
        let reviews = try context.fetch(FetchDescriptor<WLReview>(
            predicate: #Predicate { $0.userID == own }, sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        ))
        let byEdition = Dictionary(grouping: reviews, by: \.festivalID)
        let incoming = Set(entries.map(\.edition))
        guard incoming.count == entries.count else { throw failure("The server returned duplicate editions.") }

        for entry in entries {
            guard let status = AttendanceStatus(rawValue: entry.status) else { throw failure("The server returned an invalid status.") }
            let existing = byID[entry.edition]
            let festival: WLFestival
            if let manual = entry.manual {
                let start = manual.start.flatMap(date) ?? DateFormatting.date(year: manual.year, month: 1, day: 1)
                let end = manual.end.flatMap(date) ?? start
                festival = existing ?? makeFestival(id: entry.edition, name: manual.name, start: start, end: end)
                guard festival.catalogSourceURL == nil else { throw failure("A personal edition conflicts with the catalog.") }
                festival.name = manual.name
                festival.editionLabel = manual.label.isEmpty ? nil : manual.label
                festival.city = manual.city
                festival.state = manual.region
                festival.country = manual.country
                festival.venue = manual.venue
                festival.genres = manual.genre.isEmpty ? [] : [manual.genre]
                festival.startDate = start
                festival.endDate = end
                festival.manualEditionYear = manual.year
                festival.manualDatesKnown = manual.start != nil
                if existing == nil { context.insert(festival) }
            } else if let existing, existing.catalogSourceURL != nil {
                festival = existing
            } else {
                throw failure("A synced edition is missing from this device’s catalog.")
            }

            festival.status = status
            festival.isSaved = [.saved, .wantToGo, .going].contains(status)
            festival.personalRank = entry.rank
            festival.attendedDate = entry.attended.flatMap(date).map(DateFormatting.localDay)
            festival.updatedAt = .now
            let oldReviews = byEdition[festival.id] ?? []
            if let value = entry.review {
                let review = oldReviews.first ?? WLReview(
                    id: UUID().uuidString, festivalID: festival.id, userID: own,
                    userName: profile?.displayName ?? "", userHandle: profile?.username ?? "",
                    userInitials: profile?.avatarInitials ?? "", userPalette: profile?.palette ?? .ember,
                    attendedDate: festival.attendedDate ?? festival.suggestedAttendanceDate, overallScore: 0,
                    lineupScore: 0, productionScore: 0, venueScore: 0, organizationScore: 0, valueScore: 0,
                    reviewText: "", favoritePerformances: [], isVisibleToFriends: false, likeCount: 0, commentCount: 0,
                    isCurrentUser: true
                )
                review.attendedDate = festival.attendedDate ?? festival.suggestedAttendanceDate
                review.reviewText = value.notes
                review.favoritePerformances = value.sets
                review.omitsOverallScore = value.score == nil
                review.overallScore = value.score ?? 0
                review.journalLineupScore = value.lineup
                review.journalVibeScore = value.vibe
                review.updatedAt = .now
                if oldReviews.isEmpty { context.insert(review) }
                for duplicate in oldReviews.dropFirst() { context.delete(duplicate) }
            } else {
                for review in oldReviews { context.delete(review) }
            }
        }

        for festival in festivals where !incoming.contains(remoteEditionID(for: festival)) {
            for review in byEdition[festival.id] ?? [] { context.delete(review) }
            if festival.isManualEdition {
                context.delete(festival)
            } else if festival.status != .none {
                festival.status = .none
                festival.isSaved = false
                festival.personalRank = 0
                festival.attendedDate = nil
            }
        }
    }

    private static func remoteEditionID(for festival: WLFestival) -> String {
        if !festival.isManualEdition { return festival.id }
        if let id = UUID(uuidString: festival.id) { return id.uuidString.lowercased() }
        let digest = Array(SHA256.hash(data: Data(festival.id.utf8)))
        let uuid = UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5],
                               digest[6], digest[7], digest[8], digest[9], digest[10], digest[11],
                               digest[12], digest[13], digest[14], digest[15]))
        return uuid.uuidString.lowercased()
    }

    private static func fingerprint(_ entries: [CommunityJournalEntry]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(entries.sorted { $0.edition < $1.edition })
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    private static func makeFestival(id: String, name: String, start: Date, end: Date) -> WLFestival {
        WLFestival(id: id, name: name, city: "", state: "", country: "", venue: "", startDate: start, endDate: end,
                   genres: [], lineup: [], summary: "", detailDescription: "", palette: .ember, communityRating: 0,
                   communityReviewCount: 0, lineupScore: 0, productionScore: 0, venueScore: 0, organizationScore: 0,
                   valueScore: 0, friendNames: [], isTrending: false, isRecommended: false, isNearUser: false)
    }

    private static func date(_ value: String) -> Date? {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let date = DateFormatting.date(year: parts[0], month: parts[1], day: parts[2])
        return day(date) == value ? date : nil
    }

    private static func day(_ value: Date) -> String {
        let parts = DateFormatting.editionCalendar.dateComponents([.year, .month, .day], from: value)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func failure(_ message: String) -> CommunityError {
        CommunityError(code: "journal_sync", message: message)
    }
}
