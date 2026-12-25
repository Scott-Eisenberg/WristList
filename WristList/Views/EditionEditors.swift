import SwiftData
import SwiftUI

@MainActor
struct EditionEditor: View {
    let existing: WLFestival?
    let onSave: (WLFestival) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var draft: EditionDraft
    @State private var year: String
    @State private var failure: String?

    init(existing: WLFestival? = nil, onSave: @escaping (WLFestival) -> Void) {
        self.existing = existing
        self.onSave = onSave
        let draft = existing.map(EditionDraft.init) ?? EditionDraft()
        _draft = State(initialValue: draft)
        _year = State(initialValue: String(draft.year))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Edition") {
                    TextField("Festival name", text: $draft.name)
                    TextField("Edition year", text: $year)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    TextField("Weekend or edition name (optional)", text: $draft.label)
                    TextField("Genre (optional)", text: $draft.genre)
                }
                Section("Location") {
                    TextField("City", text: $draft.city)
                    TextField("State or region", text: $draft.state)
                    TextField("Country", text: $draft.country)
                    TextField("Venue", text: $draft.venue)
                }
                Section {
                    Toggle("I know the dates", isOn: $draft.datesKnown)
                    if draft.datesKnown {
                        DatePicker("First day", selection: $draft.start, displayedComponents: .date)
                            .onChange(of: draft.start) { _, start in
                                if draft.end < start { draft.end = start }
                                year = String(Calendar.current.component(.year, from: start))
                            }
                        DatePicker("Last day", selection: $draft.end, in: draft.start..., displayedComponents: .date)
                    }
                } footer: {
                    Text("Personal editions and corrections stay on this device.")
                }
            }
            .frame(minWidth: 300, minHeight: 400)
            .navigationTitle(existing == nil ? "Add edition" : "Edit edition")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save edition", action: save)
                        .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Couldn’t save edition", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    private func save() {
        guard let parsedYear = Int(year.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            failure = "Enter the four-digit edition year."
            return
        }
        draft.year = parsedYear
        do {
            let festival = try PassportStore.saveEdition(draft, editing: existing, in: context)
            dismiss()
            onSave(festival)
        } catch {
            context.rollback()
            failure = error.localizedDescription
        }
    }
}

struct EditionReviewEditor: View {
    let festival: WLFestival
    let review: WLReview?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var overall: Double?
    @State private var lineup: Double?
    @State private var vibe: Double?
    @State private var notes: String
    @State private var sets: String
    @State private var failure: String?

    init(festival: WLFestival, review: WLReview?) {
        self.festival = festival
        self.review = review
        _overall = State(initialValue: review?.omitsOverallScore == true ? nil : review?.overallScore)
        _lineup = State(initialValue: review?.journalLineupScore)
        _vibe = State(initialValue: review?.journalVibeScore)
        _notes = State(initialValue: review?.reviewText ?? "")
        _sets = State(initialValue: review?.favoritePerformances.joined(separator: "\n") ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What do you want to remember?", text: $notes, axis: .vertical)
                        .lineLimit(4...10)
                        .accessibilityIdentifier("review-notes")
                } header: {
                    Text(festival.passportTitle)
                }
                Section {
                    TextField("Artist, set, or stage", text: $sets, axis: .vertical)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("review-favorite-sets")
                } header: {
                    Text("Favorite sets")
                } footer: {
                    Text("Enter one per line. These are your memories.")
                }
                Section {
                    OptionalEditionRating(label: "Overall", score: $overall)
                    OptionalEditionRating(label: "Lineup", score: $lineup)
                    OptionalEditionRating(label: "Atmosphere", score: $vibe)
                } header: {
                    Text("Optional ratings")
                } footer: {
                    Text("Review sharing can include your overall score. Lineup and atmosphere scores stay private.")
                }
            }
            .frame(minWidth: 300, minHeight: 400)
            .navigationTitle(review == nil ? "Write a review" : "Edit review")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save review", action: save)
                        .disabled(notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  && sets.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  && overall == nil && lineup == nil && vibe == nil)
                }
            }
            .alert("Couldn’t save review", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    private func save() {
        do {
            try PassportStore.saveMemory(for: festival, score: overall, lineup: lineup, vibe: vibe,
                                         notes: notes, sets: sets, in: context)
            dismiss()
        } catch {
            context.rollback()
            failure = error.localizedDescription
        }
    }
}

private struct OptionalEditionRating: View {
    let label: LocalizedStringKey
    @Binding var score: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { score != nil }, set: { score = $0 ? 5 : nil })) {
                Text(label)
            }
            if let score {
                Text("\(score, format: .number.precision(.fractionLength(1))) out of 10").monospacedDigit()
                Slider(value: Binding(get: { score }, set: { self.score = $0 }), in: 0...10, step: 0.5)
                    .accessibilityLabel(Text(label))
                    .accessibilityValue(Text("\(score, format: .number.precision(.fractionLength(1))) out of 10"))
            }
        }
    }
}

struct EditionComparisonView: View {
    let festival: WLFestival
    let references: [WLFestival]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var placement: ComparisonPlacement
    @State private var failure: String?

    init(festival: WLFestival, references: [WLFestival]) {
        self.festival = festival
        self.references = references
        _placement = State(initialValue: ComparisonPlacement(referenceIDs: references.map(\.id)))
    }

    private var opponent: WLFestival? { references.first { $0.id == placement.opponentID } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let opponent {
                        Text("Which did you enjoy more?")
                            .font(.system(.largeTitle, design: .serif, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Choose the edition you’d put higher on your personal list.")
                            .passportSecondaryText()
                        choice(festival, prefersCurrent: true)
                        choice(opponent, prefersCurrent: false)
                    } else if let position = placement.position {
                        Text("No. \(position + 1) on your list")
                            .font(.system(.largeTitle, design: .serif, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(festival.passportTitle).font(.headline)
                        Button("Save placement", action: save).buttonStyle(.borderedProminent).tint(WristlistTheme.brand).controlSize(.large)
                    }
                }
                .padding(24)
                .frame(maxWidth: 540, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .frame(minWidth: 300, minHeight: 340)
            .background(WristlistTheme.appBackground(for: colorScheme))
            .navigationTitle("Compare editions")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Skip") { dismiss() } }
            }
            .alert("Couldn’t save placement", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("Close", role: .cancel) { dismiss() }
            } message: { Text(failure ?? "") }
        }
    }

    private func choice(_ option: WLFestival, prefersCurrent: Bool) -> some View {
        Button {
            placement.chooseCurrent(prefersCurrent)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(option.passportTitle).font(.headline)
                Text(option.passportDates).font(.subheadline)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, 5)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier(prefersCurrent ? "comparison-current" : "comparison-opponent")
    }

    private func save() {
        do {
            try PassportStore.place(festival, using: placement, in: context)
            dismiss()
        } catch {
            context.rollback()
            failure = error.localizedDescription
        }
    }
}
