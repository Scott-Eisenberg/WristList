import Foundation
import SwiftData
import Testing
@testable import WristList

@MainActor
struct PassportTests {
    @Test func catalogKeepsEditionIDsAndPersonalState() throws {
        let context = try makeContext()
        try FestivalCatalog.install(in: context)
        let before = try context.fetch(FetchDescriptor<WLFestival>())
        let first = try #require(before.first { $0.id == "catalog-coachella-2027-w1" })
        let second = try #require(before.first { $0.id == "catalog-coachella-2027-w2" })
        try PassportStore.setStatus(.saved, for: first, in: context)
        try FestivalCatalog.install(in: context)
        let after = try context.fetch(FetchDescriptor<WLFestival>())
        #expect(before.count == 8)
        #expect(Set(before.map(\.id)) == Set(after.map(\.id)))
        #expect(first.seriesKey == second.seriesKey)
        #expect(first.passportTitle != second.passportTitle)
        #expect(first.status == .saved)
        #expect(second.status == .none)
        #expect(first.passportYear == 2027)
        #expect(DateFormatting.editionCalendar.component(.day, from: first.startDate) == 9)
        #expect(try context.fetchCount(FetchDescriptor<WLReview>()) == 0)
    }

    @Test func manualEditionsValidateAndKeepTheirIdentity() throws {
        let context = try makeContext()
        var draft = EditionDraft()
        draft.name = "Test Festival"
        draft.year = 2024
        let first = try PassportStore.saveEdition(draft, in: context)
        #expect(first.schedule() == .unknown)
        #expect(first.isManualEdition)
        #expect(throws: (any Error).self) { try PassportStore.saveEdition(draft, in: context) }

        draft.year = 2025
        let other = try PassportStore.saveEdition(draft, in: context)
        #expect(first.id != other.id)
        draft.city = "Oakland"
        let updated = try PassportStore.saveEdition(draft, editing: other, in: context)
        #expect(updated.id == other.id)
        #expect(updated.city == "Oakland")
        draft.year = 2390
        #expect(throws: (any Error).self) { try PassportStore.saveEdition(draft, in: context) }
    }

    @Test func comparisonSupportsEveryInsertionPosition() {
        for index in 0...12 {
            let references = (0..<12).map(String.init)
            var placement = ComparisonPlacement(referenceIDs: references)
            while let opponent = placement.opponentID, let pivot = references.firstIndex(of: opponent) {
                placement.chooseCurrent(index <= pivot)
            }
            #expect(placement.position == index)
        }
    }

    @Test func comparePersistsAndRejectsStaleOrder() throws {
        let context = try makeContext()
        let first = try makeEdition("First", context: context)
        let second = try makeEdition("Second", context: context)
        let third = try makeEdition("Third", context: context)
        for festival in [first, second, third] {
            try PassportStore.setStatus(.attended, for: festival, in: context)
        }
        var placement = ComparisonPlacement(referenceIDs: [first.id, second.id])
        placement.chooseCurrent(true)
        placement.chooseCurrent(true)
        try PassportStore.place(third, using: placement, in: context)
        let reloaded = ModelContext(context.container)
        let ranked = PassportStore.rankings(in: try reloaded.fetch(FetchDescriptor<WLFestival>()))
        #expect(ranked.map(\.id) == [third.id, first.id, second.id])
        try PassportStore.move(second, by: -1, in: context)
        #expect(throws: (any Error).self) { try PassportStore.place(third, using: placement, in: context) }
    }

    @Test func reviewUpsertAndDeletionPreserveAttendance() throws {
        let context = try makeContext()
        let festival = try makeEdition("Festival", context: context)
        try PassportStore.setStatus(.attended, for: festival, in: context)
        try PassportStore.saveMemory(for: festival, score: nil, lineup: nil, vibe: nil,
                                     notes: "First note", sets: "A set\nAnother set", in: context)
        let saved = try PassportStore.ownReview(for: festival, in: context)
        let first = try #require(saved)
        #expect(first.omitsOverallScore == true)
        #expect(first.favoritePerformances == ["A set", "Another set"])
        #expect(!first.isVisibleToFriends)
        try PassportStore.saveMemory(for: festival, score: 0, lineup: nil, vibe: nil,
                                     notes: "Edited", sets: "", in: context)
        let edited = try PassportStore.ownReview(for: festival, in: context)
        let second = try #require(edited)
        #expect(second.id == first.id)
        #expect(second.overallScore == 0)
        #expect(second.omitsOverallScore == false)
        #expect(try context.fetchCount(FetchDescriptor<WLReview>()) == 1)
        #expect(throws: (any Error).self) { try PassportStore.setStatus(.none, for: festival, in: context) }
        try PassportStore.deleteMemory(for: festival, in: context)
        #expect(try PassportStore.ownReview(for: festival, in: context) == nil)
        #expect(festival.status == .attended)
        #expect(festival.personalRank == 1)
    }

    @Test func deletingPrivateReviewLeavesOtherOwnerIntact() throws {
        let context = try makeContext()
        let festival = try makeEdition("Festival", context: context)
        try PassportStore.setStatus(.attended, for: festival, in: context)
        let other = WLReview(id: "other-review", festivalID: festival.id, userID: "other-user",
                             userName: "Other user", userHandle: "", userInitials: "OU", userPalette: .ember,
                             attendedDate: .now, overallScore: 7, lineupScore: 0, productionScore: 0,
                             venueScore: 0, organizationScore: 0, valueScore: 0, reviewText: "Other note",
                             favoritePerformances: [], isVisibleToFriends: false, likeCount: 0, commentCount: 0)
        context.insert(other)
        try context.save()
        try PassportStore.saveMemory(for: festival, score: nil, lineup: nil, vibe: nil,
                                     notes: "My note", sets: "", in: context)
        try PassportStore.deleteMemory(for: festival, in: context)
        #expect(try context.fetch(FetchDescriptor<WLReview>()).map(\.id) == ["other-review"])
    }

    @Test func cannotAttendFutureEditionOrMarkPastEditionGoing() throws {
        let context = try makeContext()
        var draft = EditionDraft()
        draft.name = "Future festival"
        draft.year = Calendar.current.component(.year, from: .now) + 1
        let future = try PassportStore.saveEdition(draft, in: context)
        #expect(throws: (any Error).self) { try PassportStore.setStatus(.attended, for: future, in: context) }
        #expect(future.status == .none)

        draft.name = "Past festival"
        draft.year = 2024
        draft.datesKnown = true
        draft.start = DateFormatting.localDay(from: DateFormatting.date(year: 2024, month: 3, day: 5))
        draft.end = draft.start
        let past = try PassportStore.saveEdition(draft, in: context)
        #expect(throws: (any Error).self) { try PassportStore.setStatus(.going, for: past, in: context) }
        #expect(past.status == .none)
    }

    @Test func changingPlansKeepsTheOtherWeekendOutOfTheList() throws {
        let context = try makeContext()
        var draft = EditionDraft()
        draft.name = "Festival with weekends"
        draft.year = Calendar.current.component(.year, from: .now) + 1
        draft.label = "Weekend 1"
        let first = try PassportStore.saveEdition(draft, in: context)
        draft.label = "Weekend 2"
        let second = try PassportStore.saveEdition(draft, in: context)

        try PassportStore.setStatus(.saved, for: first, in: context)
        try PassportStore.setStatus(.wantToGo, for: first, in: context)
        try PassportStore.setStatus(.going, for: first, in: context)
        let reloaded = ModelContext(context.container)
        let festivals = try reloaded.fetch(FetchDescriptor<WLFestival>())
        #expect(festivals.first { $0.id == first.id }?.status == .going)
        #expect(festivals.first { $0.id == second.id }?.status == AttendanceStatus.none)

        try PassportStore.setStatus(.none, for: first, in: context)
        #expect(!first.isSaved)
        try PassportStore.deleteUnusedEdition(first, in: context)
        #expect(try context.fetch(FetchDescriptor<WLFestival>()).map(\.id) == [second.id])
    }

    @Test func syncDirectionProtectsDivergentJournals() {
        #expect(CommunityJournalSync.decision(local: "same", remote: "same", baseline: nil,
                                              localEmpty: false, remoteNeverSynced: false) == .unchanged)
        #expect(CommunityJournalSync.decision(local: "local", remote: "empty", baseline: nil,
                                              localEmpty: false, remoteNeverSynced: true) == .upload)
        #expect(CommunityJournalSync.decision(local: "empty", remote: "remote", baseline: nil,
                                              localEmpty: true, remoteNeverSynced: false) == .download)
        #expect(CommunityJournalSync.decision(local: "local", remote: "remote", baseline: "local",
                                              localEmpty: false, remoteNeverSynced: false) == .download)
        #expect(CommunityJournalSync.decision(local: "local", remote: "remote", baseline: "remote",
                                              localEmpty: false, remoteNeverSynced: false) == .upload)
        #expect(CommunityJournalSync.decision(local: "local", remote: "remote", baseline: "old",
                                              localEmpty: false, remoteNeverSynced: false) == .conflict)
    }

    private func makeEdition(_ name: String, context: ModelContext) throws -> WLFestival {
        var draft = EditionDraft()
        draft.name = name
        draft.year = 2024
        return try PassportStore.saveEdition(draft, in: context)
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema(WristlistDataController.schemaModels)
        let configuration = ModelConfiguration("PassportTests-\(UUID().uuidString)", schema: schema,
                                               isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return ModelContext(container)
    }
}
