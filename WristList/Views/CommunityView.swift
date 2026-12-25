import SwiftData
import SwiftUI

struct CommunityView: View {
    @Environment(CommunitySession.self) private var community
    @State private var signingIn = false

    var body: some View {
        NavigationStack {
            Group {
                if let account = community.account {
                    CommunityFeed(account: account)
                        .id(account.id)
                } else if community.needsSessionRestore {
                    ContentUnavailableView {
                        Label("Reconnect your account", systemImage: "person.crop.circle.badge.exclamationmark")
                    } description: {
                        Text(community.sessionError ?? "Checking your saved session.")
                    } actions: {
                        Button("Try again") { Task { await community.restoreSession() } }
                        Button("Forget this device’s session", role: .destructive) { community.forgetSession() }
                    }
                } else {
                    ContentUnavailableView {
                        Label("Friends on WristList", systemImage: "person.2")
                    } description: {
                        Text(community.isConfigured
                             ? "Find people you know and see the festival activity they choose to share."
                             : "Account services are unavailable in this build. Your journal is available on this device.")
                    } actions: {
                        if community.isConfigured {
                            Button("Sign in or create an account") { signingIn = true }
                                .accessibilityIdentifier("community-open-authentication")
                                .buttonStyle(.borderedProminent)
                                .tint(WristlistTheme.brand)
                        }
                    }
                }
            }
            .navigationTitle("Friends")
        }
        .id(community.account?.id)
        .sheet(isPresented: $signingIn) { CommunitySignIn() }
    }
}

private struct CommunitySignIn: View {
    @Environment(CommunitySession.self) private var community
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var name = ""
    @State private var handle = ""
    @State private var password = ""
    @State private var failure: String?
    @State private var busy = false
    @FocusState private var focused: Field?

    private enum Field { case name, username, password }

    private var canSubmit: Bool {
        !busy && !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty && (!creating || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Account action", selection: $creating) {
                    Text("Sign in").tag(false)
                    Text("Create account").tag(true)
                }
                .pickerStyle(.segmented)

                Section {
                    if creating {
                        TextField("Display name", text: $name)
                            .focused($focused, equals: .name)
                            .submitLabel(.next)
                            .onSubmit { focused = .username }
                            .accessibilityIdentifier("community-display-name")
                    }
                    TextField("Username", text: $handle)
                        .autocorrectionDisabled()
                        .focused($focused, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focused = .password }
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .textContentType(.username)
                        #endif
                        .accessibilityIdentifier("community-username")
                    SecureField("Password", text: $password)
                        .focused($focused, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { submit() }
                        #if os(iOS)
                        .textContentType(creating ? .newPassword : .password)
                        #endif
                        .accessibilityIdentifier("community-password")
                } footer: {
                    if creating {
                        Text("Use 3–24 letters, numbers, or underscores in your username, and at least 12 characters in your password.")
                    }
                }
                Section {
                    Button(creating ? "Create account" : "Sign in", action: submit)
                        .accessibilityIdentifier("community-submit-authentication")
                        .disabled(!canSubmit)
                    if busy { ProgressView() }
                } footer: {
                    if creating {
                        Text("Your journal stays on this device until you choose to sync it.")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .frame(minWidth: 320, minHeight: 370)
            .navigationTitle("Your account")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) }
                #if os(iOS)
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = nil }
                }
                #endif
            }
        }
        .interactiveDismissDisabled(busy)
        .alert(creating ? "Couldn’t create account" : "Couldn’t sign in",
               isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func submit() {
        guard canSubmit else { return }
        focused = nil
        Task { await authenticate() }
    }

    private func authenticate() async {
        guard canSubmit else { return }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            try await community.authenticate(register: creating, handle: handle, password: password, name: name)
            password = ""
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct CommunityFeed: View {
    let account: CommunityAccount
    @Environment(CommunitySession.self) private var community
    @State private var activity: [CommunityActivity] = []
    @State private var failure: String?
    @State private var loadedRevision: Int?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    CommunityPeopleSearch()
                } label: {
                    Label("Find people", systemImage: "magnifyingglass").frame(minHeight: 44)
                }
                NavigationLink {
                    CommunitySettings(account: account)
                } label: {
                    Label("Account and privacy", systemImage: "person.crop.circle").frame(minHeight: 44)
                }
                .accessibilityIdentifier("community-account-settings")
            }
            .listRowBackground(Color.clear)
            Section("Recent activity") {
                if loadedRevision != community.activityRevision {
                    ProgressView().listRowBackground(Color.clear)
                } else if let failure {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(failure)
                        Button("Retry") { Task { await load() } }
                    }
                    .listRowBackground(Color.clear)
                } else if activity.isEmpty {
                    Text("Follow someone and have them follow you back to see the activity they share.")
                        .passportSecondaryText()
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(activity) { item in
                        NavigationLink {
                            CommunityPersonPage(person: item.person)
                        } label: {
                            Label(item.person.name, systemImage: "person.crop.circle")
                                .font(.headline)
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden, edges: .bottom)
                        NavigationLink {
                            CommunityLinkedEdition(edition: item.edition)
                        } label: {
                            CommunityActivityRow(item: item, showEdition: true, showPerson: false)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden, edges: .top)
                    }
                }
            }
        }
        .passportListStyle()
        .task(id: community.activityRevision) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        let revision = community.activityRevision
        failure = nil
        defer {
            if !Task.isCancelled, community.activityRevision == revision { loadedRevision = revision }
        }
        do {
            let visible = try await community.activity()
            if !Task.isCancelled, community.activityRevision == revision { activity = visible }
        }
        catch is CancellationError { return }
        catch {
            if !Task.isCancelled, community.activityRevision == revision { failure = error.localizedDescription }
        }
    }
}

private struct CommunityPeopleSearch: View {
    @Environment(CommunitySession.self) private var community
    @State private var query = ""
    @State private var committed = ""
    @State private var result: [CommunityPerson] = []
    @State private var failure: String?
    @State private var loading = false

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Name or username", text: $query)
                        .submitLabel(.search)
                        .onSubmit { committed = query.trimmingCharacters(in: .whitespacesAndNewlines) }
                    Button("Search") { committed = query.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .buttonStyle(.borderless).frame(minHeight: 44)
                        .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                }
            }
            .listRowBackground(Color.clear)
            if loading {
                ProgressView()
            } else if let failure {
                Text(failure)
                Button("Retry") { Task { await search() } }
            } else if result.isEmpty {
                Text(committed.count < 2 ? "Search by name or username." : "No matching profiles.")
                    .passportSecondaryText()
            } else {
                ForEach(result) { person in
                    NavigationLink {
                        CommunityPersonPage(person: person)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(person.name).font(.headline)
                            Text("@\(person.handle)").passportSecondaryText()
                        }
                        .frame(minHeight: 44, alignment: .leading)
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .passportListStyle()
        .navigationTitle("Find people")
        .task(id: committed) { await search() }
    }

    private func search() async {
        guard committed.count >= 2 else { result = []; return }
        failure = nil
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let found = try await community.people(matching: committed)
            if !Task.isCancelled { result = found }
        } catch is CancellationError { }
        catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct CommunityLinkedEdition: View {
    let edition: CommunityEdition
    @Environment(\.modelContext) private var context
    @Query private var local: [WLFestival]
    @State private var failure: String?

    init(edition: CommunityEdition) {
        self.edition = edition
        let id = edition.id
        _local = Query(filter: #Predicate<WLFestival> { $0.id == id })
    }

    var body: some View {
        if let festival = local.first {
            EditionPage(festival: festival)
        } else if let failure {
            ContentUnavailableView("Edition unavailable", systemImage: "calendar.badge.exclamationmark",
                                   description: Text(failure))
        } else {
            ProgressView("Opening edition")
                .task {
                    do { try CommunityJournalSync.refreshCatalog([edition], in: context) }
                    catch {
                        context.rollback()
                        failure = error.localizedDescription
                    }
                }
        }
    }
}

struct CommunityActivityRow: View {
    let item: CommunityActivity
    let showEdition: Bool
    var showPerson = true

    private var status: AttendanceStatus? {
        item.status.flatMap(AttendanceStatus.init(rawValue:))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if showPerson { Text(item.person.name).font(.headline) }
            if showEdition { Text(item.edition.title).font(.subheadline.weight(.semibold)) }
            if let status {
                if let rank = item.rank {
                    Text("Attended · No. \(rank) in their personal rankings").passportSecondaryText()
                } else {
                    Text(status.title).passportSecondaryText()
                }
            }
            if let review = item.review {
                if let score = review.score { Text("Overall \(score, format: .number.precision(.fractionLength(1))) / 10") }
                if !review.notes.isEmpty { Text(review.notes) }
                if !review.sets.isEmpty {
                    Text("Favorite sets · \(review.sets.formatted(.list(type: .and)))").passportSecondaryText()
                }
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct CommunityPersonPage: View {
    let person: CommunityPerson
    @Environment(CommunitySession.self) private var community
    @Environment(\.dismiss) private var dismiss
    @State private var info: CommunityProfile?
    @State private var loadedRevision: Int?
    @State private var failure: String?
    @State private var busy = false
    @State private var askingToBlock = false
    @State private var report: CommunityReportTarget?

    var body: some View {
        List {
            if community.account == nil {
                Text("Sign in to see this profile.").passportSecondaryText()
            } else if let info, loadedRevision == community.activityRevision {
                Section {
                    Text(info.person.name)
                        .font(.system(.largeTitle, design: .serif, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("@\(info.person.handle)").passportSecondaryText()
                    if !info.person.bio.isEmpty { Text(info.person.bio) }
                    Button(info.following ? "Unfollow" : "Follow") {
                        Task { await changeFollowing(!info.following) }
                    }
                    .disabled(busy)
                    .frame(minHeight: 44)
                    if info.mutual {
                        Text("You follow each other.").passportSecondaryText()
                    } else if info.following {
                        Text("You’ll see shared activity if they follow you back.").passportSecondaryText()
                    }
                }
                .listRowBackground(Color.clear)
                Section("Shared activity") {
                    if info.activity.isEmpty {
                        Text("There’s no shared festival activity here.").passportSecondaryText()
                    }
                    ForEach(info.activity) { entry in
                        NavigationLink {
                            CommunityLinkedEdition(edition: entry.edition)
                        } label: {
                            CommunityActivityRow(item: entry, showEdition: true, showPerson: false)
                        }
                        .contextMenu {
                                Button("Report activity", systemImage: "flag") {
                                    report = CommunityReportTarget(edition: entry.edition.id)
                                }
                            }
                    }
                }
                .listRowBackground(Color.clear)
            } else if loadedRevision != community.activityRevision || failure == nil {
                ProgressView()
            }
            if let failure, loadedRevision == community.activityRevision {
                Text(failure)
                Button("Retry") { Task { await load() } }
            }
        }
        .passportListStyle()
        .navigationTitle("Profile")
        .toolbar {
            if info != nil, loadedRevision == community.activityRevision, community.account != nil {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Report profile", systemImage: "flag") {
                            report = CommunityReportTarget(edition: nil)
                        }
                        Button("Block account", systemImage: "hand.raised", role: .destructive) { askingToBlock = true }
                    } label: {
                        Label("Profile options", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .alert("Block @\(person.handle)?", isPresented: $askingToBlock) {
            Button("Block account", role: .destructive) { Task { await block() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Both accounts will stop seeing each other and their follows will be removed.")
        }
        .sheet(item: $report) { target in CommunityReportView(person: person, edition: target.edition) }
        .task(id: community.activityRevision) {
            info = nil
            failure = nil
            loadedRevision = nil
            report = nil
            askingToBlock = false
            if community.account != nil { await load() }
        }
    }

    private func load() async {
        guard community.account != nil else { return }
        let revision = community.activityRevision
        failure = nil
        defer {
            if !Task.isCancelled, community.activityRevision == revision { loadedRevision = revision }
        }
        do {
            let result = try await community.person(person.id)
            guard community.activityRevision == revision, !Task.isCancelled else { return }
            info = result
        }
        catch is CancellationError { }
        catch {
            guard community.activityRevision == revision, !Task.isCancelled else { return }
            info = nil
            failure = error.localizedDescription
        }
    }

    private func changeFollowing(_ value: Bool) async {
        busy = true
        defer { busy = false }
        do {
            try await community.setFollowing(value, person: person.id)
        } catch { failure = error.localizedDescription }
    }

    private func block() async {
        do {
            try await community.setBlocked(true, person: person.id)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

private struct CommunityReportTarget: Identifiable {
    let edition: String?
    var id: String { edition ?? "profile" }
}

private struct CommunityReportView: View {
    let person: CommunityPerson
    let edition: String?
    @Environment(CommunitySession.self) private var community
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var status: String?
    @State private var busy = false
    @State private var sent = false

    var body: some View {
        NavigationStack {
            Form {
                Text("Report @\(person.handle) for moderator review.")
                TextField("Reason", text: $reason, axis: .vertical).lineLimit(3...6)
                if let status { Text(status) }
                Button("Submit report") { Task { await submit() } }
                    .disabled(busy || sent || reason.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
            }
            .navigationTitle("Report")
            .frame(minWidth: 320, minHeight: 270)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func submit() async {
        busy = true
        defer { busy = false }
        do {
            try await community.report(person: person.id, edition: edition, reason: reason)
            sent = true
            status = "Report received."
        } catch { status = error.localizedDescription }
    }
}

struct EditionCommunitySection: View {
    let edition: String
    @Environment(CommunitySession.self) private var community
    @State private var activity: [CommunityActivity] = []
    @State private var failure: String?
    @State private var loadedRevision: Int?

    var body: some View {
        if community.account != nil, edition.hasPrefix("catalog-") {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                Text("Friends’ activity").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if loadedRevision != community.activityRevision {
                    ProgressView()
                } else if let failure {
                    Text(failure).passportSecondaryText()
                    Button("Retry") { Task { await load() } }
                } else if activity.isEmpty {
                    Text("No shared reviews or plans for this edition yet.").passportSecondaryText()
                } else {
                    ForEach(activity) { item in
                        NavigationLink { CommunityPersonPage(person: item.person) } label: {
                            CommunityActivityRow(item: item, showEdition: false)
                        }
                        .buttonStyle(.plain)
                    }
                    if activity.contains(where: { $0.status == AttendanceStatus.going.rawValue }) {
                        Text("Going is a plan. It does not confirm a ticket.")
                            .font(.footnote).passportSecondaryText()
                    }
                }
            }
            .task(id: community.activityRevision) { await load() }
        }
    }

    private func load() async {
        let revision = community.activityRevision
        failure = nil
        defer {
            if !Task.isCancelled, community.activityRevision == revision { loadedRevision = revision }
        }
        do {
            let visible = try await community.activity(edition: edition)
            if !Task.isCancelled, community.activityRevision == revision { activity = visible }
        } catch is CancellationError { }
        catch {
            if !Task.isCancelled, community.activityRevision == revision { failure = error.localizedDescription }
        }
    }
}
