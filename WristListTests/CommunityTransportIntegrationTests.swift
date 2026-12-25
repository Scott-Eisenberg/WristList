import Foundation
import SwiftData
import XCTest
@testable import WristList

final class CommunityTransportIntegrationTests: XCTestCase {
    @MainActor
    func testNativeJournalRoundTripWithLocalService() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:18765"))
        let firstSession = CommunitySession(developmentEndpoint: endpoint)
        guard let catalog = try? await firstSession.catalog() else {
            throw XCTSkip("Start the isolated local backend on port 18765 to run the native round trip.")
        }
        XCTAssertGreaterThan(catalog.count, 8)
        let name = "native_" + UUID().uuidString.prefix(8).lowercased()
        let password = "local-only-integration-password"
        try await firstSession.authenticate(register: true, handle: name, password: password, name: "Native QA")
        XCTAssertEqual(firstSession.account?.discoverable, false)

        let first = try makeContext()
        try CommunityJournalSync.refreshCatalog(catalog, in: first)
        let festivals = try first.fetch(FetchDescriptor<WLFestival>())
        let festival = try XCTUnwrap(festivals.first { $0.id == "catalog-edc-las-vegas-2026" })
        try PassportStore.setStatus(.attended, for: festival, in: first)
        try PassportStore.saveMemory(for: festival, score: nil, lineup: nil, vibe: nil,
                                     notes: "Kept offline first", sets: "Underworld", in: first)

        let upload = try await CommunityJournalSync.synchronize(session: firstSession, in: first)
        XCTAssertEqual(upload, "Journal synced to your account.")
        try await firstSession.signOut()

        let secondSession = CommunitySession(developmentEndpoint: endpoint)
        try await secondSession.authenticate(register: false, handle: name, password: password, name: "")
        let second = try makeContext()
        let restore = try await CommunityJournalSync.synchronize(session: secondSession, in: second)
        XCTAssertEqual(restore, "Account journal restored to this device.")
        let restoredFestivals = try second.fetch(FetchDescriptor<WLFestival>())
        let restored = try XCTUnwrap(restoredFestivals.first { $0.id == festival.id })
        XCTAssertEqual(restored.status, .attended)
        XCTAssertEqual(restored.personalRank, 1)
        let memory = try PassportStore.ownReview(for: restored, in: second)
        XCTAssertEqual(memory?.reviewText, "Kept offline first")
        XCTAssertEqual(memory?.favoritePerformances, ["Underworld"])

        try await firstSession.authenticate(register: false, handle: name, password: password, name: "")
        try PassportStore.saveMemory(for: festival, score: nil, lineup: nil, vibe: nil,
                                     notes: "Edited on the first device", sets: "Underworld", in: first)
        try PassportStore.saveMemory(for: restored, score: nil, lineup: nil, vibe: nil,
                                     notes: "Edited on the second device", sets: "Underworld", in: second)
        _ = try await CommunityJournalSync.synchronize(session: secondSession, in: second)

        do {
            _ = try await CommunityJournalSync.synchronize(session: firstSession, in: first)
            XCTFail("Divergent edits should require reconciliation.")
        } catch let error as CommunityError {
            XCTAssertTrue(error.message.contains("Both copies were kept"))
            first.rollback()
        }

        XCTAssertEqual(try PassportStore.ownReview(for: festival, in: first)?.reviewText, "Edited on the first device")
        let cloud = try await firstSession.journal()
        XCTAssertEqual(cloud.entries.first?.review?.notes, "Edited on the second device")
        try PassportStore.saveMemory(for: festival, score: nil, lineup: nil, vibe: nil,
                                     notes: "Edited on the second device", sets: "Underworld", in: first)
        let reconciled = try await CommunityJournalSync.synchronize(session: firstSession, in: first)
        XCTAssertEqual(reconciled, "Journal is up to date.")
        try await secondSession.deleteAccount(password: password)
    }

    @MainActor
    func testNativeMutualActivityPrivacyAndBlock() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:18765"))
        let viewer = CommunitySession(developmentEndpoint: endpoint)
        guard (try? await viewer.catalog()) != nil else {
            throw XCTSkip("Start the isolated local backend on port 18765 to run the social round trip.")
        }
        let author = CommunitySession(developmentEndpoint: endpoint)
        let suffix = UUID().uuidString.prefix(7).lowercased()
        let password = "local-only-integration-password"
        try await viewer.authenticate(register: true, handle: "viewer_" + suffix, password: password, name: "Native viewer")
        try await author.authenticate(register: true, handle: "author_" + suffix, password: password, name: "Native author")
        var viewerAccount = try XCTUnwrap(viewer.account)
        var authorAccount = try XCTUnwrap(author.account)
        let hidden = try await viewer.people(matching: authorAccount.handle)
        XCTAssertTrue(hidden.isEmpty)
        viewerAccount.discoverable = true
        authorAccount.discoverable = true
        authorAccount.reviews = true
        try await viewer.update(viewerAccount)
        try await author.update(authorAccount)

        let found = try await viewer.people(matching: authorAccount.handle)
        XCTAssertEqual(found.first?.id, authorAccount.id)
        let beforeFollowRevision = viewer.activityRevision
        try await viewer.setFollowing(true, person: authorAccount.id)
        XCTAssertGreaterThan(viewer.activityRevision, beforeFollowRevision)
        let entry = CommunityJournalEntry(edition: "catalog-edc-las-vegas-2026", manual: nil,
                                          status: "attended", rank: 1,
                                          review: CommunityReview(notes: "A shared note", sets: [], score: 8,
                                                                  lineup: 9, vibe: 7),
                                          attended: "2026-05-17")
        _ = try await author.putJournal(CommunityJournal(revision: 0, entries: [entry]))
        let before = try await viewer.activity()
        XCTAssertTrue(before.isEmpty)
        try await author.setFollowing(true, person: viewerAccount.id)
        let profile = try await viewer.person(authorAccount.id)
        XCTAssertTrue(profile.mutual)
        XCTAssertEqual(profile.activity.first?.review?.notes, "A shared note")
        XCTAssertEqual(profile.activity.first?.review?.score, 8)
        XCTAssertNil(profile.activity.first?.review?.lineup)
        XCTAssertNil(profile.activity.first?.review?.vibe)
        XCTAssertNil(profile.activity.first?.rank)
        let privateJournal = try await author.journal()
        XCTAssertEqual(privateJournal.entries.first?.review?.lineup, 9)
        XCTAssertEqual(privateJournal.entries.first?.review?.vibe, 7)
        let editionActivity = try await viewer.activity(edition: entry.edition)
        XCTAssertEqual(editionActivity.first?.person.id, authorAccount.id)

        try await viewer.report(person: authorAccount.id, edition: entry.edition, reason: "Integration fixture")
        let beforeBlockRevision = viewer.activityRevision
        try await viewer.setBlocked(true, person: authorAccount.id)
        XCTAssertGreaterThan(viewer.activityRevision, beforeBlockRevision)
        let blocked = try await viewer.blockedAccounts()
        XCTAssertEqual(blocked.first?.id, authorAccount.id)
        let after = try await viewer.activity()
        XCTAssertTrue(after.isEmpty)
        let beforeUnblockRevision = viewer.activityRevision
        try await viewer.setBlocked(false, person: authorAccount.id)
        XCTAssertGreaterThan(viewer.activityRevision, beforeUnblockRevision)
        let unblocked = try await viewer.person(authorAccount.id)
        XCTAssertFalse(unblocked.following)
        try await viewer.deleteAccount(password: password)
        try await author.deleteAccount(password: password)
    }

    @MainActor
    private func makeContext() throws -> ModelContext {
        let schema = Schema(WristlistDataController.schemaModels)
        let configuration = ModelConfiguration("CommunityIntegration-\(UUID().uuidString)", schema: schema,
                                               isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }
}
