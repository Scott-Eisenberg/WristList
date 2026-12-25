import SwiftData
import SwiftUI

struct EditionPage: View {
    let festival: WLFestival
    @Environment(CommunitySession.self) private var community
    @State private var suggesting = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Query private var festivals: [WLFestival]
    @Query(sort: \WLReview.updatedAt, order: .reverse) private var reviews: [WLReview]
    @State private var presentedSheet: EditionSheet?
    @State private var notice: EditionNotice?

    private var mine: WLReview? {
        reviews.first { $0.festivalID == festival.id && $0.userID == WristlistDataController.currentUserID }
    }

    private var rankings: [WLFestival] { PassportStore.rankings(in: festivals, archive: festival.isLegacyEdition) }

    private var otherEditions: [WLFestival] {
        guard !festival.isLegacyEdition else { return [] }
        return festivals.filter { !$0.isLegacyEdition && $0.id != festival.id && $0.seriesKey == festival.seriesKey }
            .sorted { $0.startDate > $1.startDate }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                EditionHeading(festival: festival)
                EditionAttendanceActions(festival: festival, rank: rankings.firstIndex { $0.id == festival.id }.map { $0 + 1 },
                                         canCompare: rankings.count > 1, setStatus: setStatus,
                                         compare: { presentedSheet = .comparison })
                if festival.status == .attended {
                    EditionReviewSection(review: mine, canShare: !festival.isLegacyEdition,
                                         title: festival.passportTitle, edit: { presentedSheet = .review },
                                         delete: { notice = .delete(.review) })
                }
                EditionCommunitySection(edition: festival.id)
                    .id(community.account?.id)
                EditionSources(festival: festival)
                if community.account != nil && festival.catalogSourceURL != nil {
                    Button("Suggest a correction", systemImage: "flag") { suggesting = true }
                        .frame(minHeight: 44, alignment: .leading)
                }
                if !otherEditions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Other editions").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        ForEach(otherEditions) { edition in
                            Divider()
                            NavigationLink(value: edition) { EditionRow(festival: edition) }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(WristlistTheme.appBackground(for: colorScheme))
        .navigationTitle("Edition")
        .toolbar {
            if festival.isManualEdition || (festival.isLegacyEdition && !festival.isSampleEdition) {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Edit edition", systemImage: "pencil") { presentedSheet = .edit }
                        if festival.isManualEdition && festival.status == .none && mine == nil {
                            Button("Delete edition", systemImage: "trash", role: .destructive) {
                                notice = .delete(.edition)
                            }
                        }
                    } label: {
                        Label("Edition options", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $suggesting) { CommunityEditionSuggestion(festival: festival) }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .edit:
                EditionEditor(existing: festival) { _ in }
            case .review:
                EditionReviewEditor(festival: festival, review: mine)
            case .comparison:
                EditionComparisonView(festival: festival, references: rankings.filter { $0.id != festival.id })
            }
        }
        .alert(
            notice?.title ?? "",
            isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }),
            presenting: notice
        ) { choice in
            switch choice {
            case .delete(let deletion):
                Button(deletion.buttonTitle, role: .destructive) { confirmDeletion(deletion) }
                Button("Cancel", role: .cancel) {}
            case .failure:
                Button("OK", role: .cancel) {}
            }
        } message: { choice in
            switch choice {
            case .delete(.review):
                Text("Your attendance and ranking will stay in your passport.")
            case .delete(.edition):
                Text("This will remove the personal edition from Discover.")
            case .failure(let message):
                Text(message)
            }
        }
    }

    private func confirmDeletion(_ choice: EditionDeletion) {
        do {
            switch choice {
            case .review:
                try PassportStore.deleteMemory(for: festival, in: context)
            case .edition:
                try PassportStore.deleteUnusedEdition(festival, in: context)
                dismiss()
            }
        } catch {
            context.rollback()
            notice = .failure(error.localizedDescription)
        }
    }

    private func setStatus(_ status: AttendanceStatus) {
        do {
            let newlyAttended = status == .attended && festival.status != .attended
            try PassportStore.setStatus(status, for: festival, in: context)
            if newlyAttended, rankings.count > 1 { presentedSheet = .comparison }
        } catch {
            context.rollback()
            notice = .failure(error.localizedDescription)
        }
    }
}

private enum EditionNotice {
    case delete(EditionDeletion)
    case failure(String)

    var title: LocalizedStringKey {
        switch self {
        case .delete(let deletion): deletion.title
        case .failure: "Couldn’t save changes"
        }
    }
}

private enum EditionDeletion {
    case review, edition

    var title: LocalizedStringKey {
        switch self {
        case .review: "Delete your review?"
        case .edition: "Delete this personal edition?"
        }
    }

    var buttonTitle: LocalizedStringKey {
        switch self {
        case .review: "Delete review permanently"
        case .edition: "Delete edition permanently"
        }
    }
}

private enum EditionSheet: String, Identifiable {
    case edit, review, comparison
    var id: Self { self }
}

private struct EditionHeading: View {
    let festival: WLFestival

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle()
                .fill(.tint)
                .frame(width: 34, height: 4)
                .accessibilityHidden(true)
            Text(festival.passportTitle)
                .font(.system(.largeTitle, design: .serif, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("edition-title")
                .fixedSize(horizontal: false, vertical: true)
            Label(festival.passportDates, systemImage: "calendar")
            let location = [festival.venue, festival.passportLocation].filter { !$0.isEmpty }.joined(separator: " · ")
            if !location.isEmpty && (!festival.isLegacyEdition || festival.hasEditionDates) {
                Label(location, systemImage: "mappin")
            }
            if !festival.genres.isEmpty {
                Text(festival.genres.formatted(.list(type: .and)))
                    .font(.subheadline)
                    .passportSecondaryText()
            }
            if festival.isLegacyEdition {
                Label(festival.isSampleEdition ? "Sample edition" : "Archived lookup", systemImage: "archivebox")
                    .font(.subheadline.weight(.semibold))
                Text(festival.isSampleEdition
                     ? "This edition came from the old demo. Its event details and sample activity are illustrative."
                     : "This older lookup did not contain an edition date or location. Edit it to record the correct details.")
                    .font(.subheadline)
                    .passportSecondaryText()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct EditionAttendanceActions: View {
    let festival: WLFestival
    let rank: Int?
    let canCompare: Bool
    let setStatus: (AttendanceStatus) -> Void
    let compare: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits {
                HStack(spacing: 12) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
            if let rank { Text("No. \(rank) in your personal rankings").font(.subheadline).passportSecondaryText() }
            if festival.status == .going {
                Text("Going is a plan. It does not confirm a ticket.")
                    .font(.subheadline).passportSecondaryText()
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        if festival.status == .attended {
            if canCompare {
                Button("Compare editions", systemImage: "arrow.left.arrow.right", action: compare)
                    .buttonStyle(.borderedProminent).tint(WristlistTheme.brand)
                    .controlSize(.large)
            }
        } else if festival.allowsAttendance() {
            Button("Log attendance", systemImage: "checkmark", action: { setStatus(.attended) })
                .buttonStyle(.borderedProminent).tint(WristlistTheme.brand)
                .controlSize(.large)
        } else if festival.status == .none {
            Button("Save edition", systemImage: "bookmark", action: { setStatus(.saved) })
                .buttonStyle(.borderedProminent).tint(WristlistTheme.brand)
                .controlSize(.large)
        }
        Menu {
            Button(AttendanceStatus.saved.title, systemImage: AttendanceStatus.saved.systemImage) { setStatus(.saved) }
            Button(AttendanceStatus.wantToGo.title, systemImage: AttendanceStatus.wantToGo.systemImage) { setStatus(.wantToGo) }
            if festival.allowsGoing() {
                Button(AttendanceStatus.going.title, systemImage: AttendanceStatus.going.systemImage) { setStatus(.going) }
            }
            if festival.status != .none {
                Button("Remove from My Festivals", systemImage: "xmark", role: .destructive) { setStatus(.none) }
            }
        } label: {
            Label(festival.status == .none ? "List options" : festival.status.title,
                  systemImage: festival.status.systemImage)
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("edition-status")
    }
}

private struct EditionSources: View {
    let festival: WLFestival

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Lineup").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if !festival.lineup.isEmpty && !festival.isLegacyEdition {
                Text(festival.lineup.formatted(.list(type: .and)))
                Text("Selected artists from the organizer’s announcement.")
                    .font(.footnote).passportSecondaryText()
            } else {
                Text("No verified lineup in WristList for this edition.").passportSecondaryText()
            }
            if let source = festival.catalogSourceURL, let url = URL(string: source), url.scheme == "https" {
                Link(destination: url) {
                    Label("Organizer information", systemImage: "arrow.up.right.square")
                        .frame(minHeight: 44, alignment: .leading)
                }
                Text("Check the organizer for changes to dates or the lineup.")
                    .font(.footnote).passportSecondaryText()
            } else if festival.isManualEdition {
                Label("Personal entry", systemImage: "lock")
                    .font(.footnote).passportSecondaryText()
            }
        }
    }
}

private struct EditionReviewSection: View {
    let review: WLReview?
    let canShare: Bool
    let title: String
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Label("Your review", systemImage: "lock").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let review {
                PersonalReviewExcerpt(review: review)
                Text("Account sync and friend visibility are controlled in Account and privacy. Share review sends the text and favorite sets to a destination you choose.")
                    .font(.footnote).passportSecondaryText()
                ViewThatFits {
                    HStack(spacing: 16) { reviewButtons(review) }
                    VStack(alignment: .leading, spacing: 0) { reviewButtons(review) }
                }
            } else {
                Text("Remember a set, a highlight, or how the weekend felt.").passportSecondaryText()
                Button("Write a review", systemImage: "square.and.pencil", action: edit).frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder private func reviewButtons(_ review: WLReview) -> some View {
        Button("Edit review", action: edit).frame(minHeight: 44)
        if canShare && (!review.reviewText.isEmpty || !review.favoritePerformances.isEmpty) {
            ShareLink(item: ([title, review.reviewText] + review.favoritePerformances).filter { !$0.isEmpty }
                .joined(separator: "\n\n")) {
                Label("Share review", systemImage: "square.and.arrow.up").frame(minHeight: 44)
            }
        }
        Button("Delete review", role: .destructive, action: delete).frame(minHeight: 44)
    }
}

struct PersonalReviewExcerpt: View {
    let review: WLReview

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if review.omitsOverallScore != true {
                Text("Overall \(review.overallScore, format: .number.precision(.fractionLength(1))) / 10")
                    .font(.headline).monospacedDigit()
            }
            if let lineup = review.journalLineupScore {
                Text("Lineup \(lineup, format: .number.precision(.fractionLength(1))) / 10")
                    .font(.subheadline)
            }
            if let vibe = review.journalVibeScore {
                Text("Atmosphere \(vibe, format: .number.precision(.fractionLength(1))) / 10")
                    .font(.subheadline)
            }
            if !review.reviewText.isEmpty { Text(review.reviewText) }
            if !review.favoritePerformances.isEmpty {
                Text("Favorite sets · \(review.favoritePerformances.formatted(.list(type: .and)))")
                    .font(.subheadline).passportSecondaryText()
            }
        }
    }
}
