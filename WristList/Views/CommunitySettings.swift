import SwiftData
import SwiftUI

struct CommunitySettings: View {
    @Environment(CommunitySession.self) private var community
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CommunityAccount
    @State private var workingOn: SettingsAction?
    @State private var notice: SettingsNotice?
    @State private var confirmSync = false
    @State private var canSignOutLocally = false

    init(account: CommunityAccount) {
        _draft = State(initialValue: account)
    }

    var body: some View {
        Form {
            Section("Profile") {
                Text("@\(draft.handle)").passportSecondaryText()
                TextField("Display name", text: $draft.name)
                TextField("Bio", text: $draft.bio, axis: .vertical).lineLimit(2...5)
                Toggle("Let signed-in members find my profile", isOn: $draft.discoverable)
            }
            Section {
                Toggle("Attendance and rankings", isOn: $draft.attendance)
                Toggle("Reviews and favorite sets", isOn: $draft.reviews)
                Toggle("Saved editions and upcoming plans", isOn: $draft.plans)
                Button("Save profile and privacy") { Task { await saveSettings() } }
                    .disabled(workingOn != nil || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                SettingsFeedback(action: .profile, workingOn: workingOn, notice: notice)
            } header: {
                Text("Share with mutual follows")
            } footer: {
                Text("Sharing applies to synced catalog editions and mutual follows. Shared reviews include your note, favorite sets, and overall score. Lineup and atmosphere scores stay private. Turning off discovery hides your profile and activity.")
            }
            Section {
                Button("Sync journal") { confirmSync = true }
                    .accessibilityIdentifier("community-sync-journal")
                    .disabled(workingOn != nil)
                SettingsFeedback(action: .sync, workingOn: workingOn, notice: notice)
            } footer: {
                Text("Sync sends your current journal, including private notes, to your account. Personal editions stay private. Earlier records are kept on this device.")
            }
            Section("Account") {
                NavigationLink("Blocked accounts") { CommunityBlockedView() }
                NavigationLink("Delete account") { CommunityDeleteAccount() }
                Button("Sign out", role: .destructive) { Task { await signOut() } }
                    .disabled(workingOn != nil)
                SettingsFeedback(action: .signOut, workingOn: workingOn, notice: notice)
                if canSignOutLocally {
                    Text("The server couldn’t be reached. Sign out on this device to close your session here. The server session will expire on its own.")
                        .font(.footnote).passportSecondaryText()
                    Button("Sign out on this device", role: .destructive) {
                        community.forgetSession()
                        dismiss()
                    }
                        .disabled(workingOn != nil)
                }
            }
        }
        .navigationTitle("Account and privacy")
        .alert("Sync this device’s journal?", isPresented: $confirmSync) {
            Button("Start sync") { Task { await sync() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can restore it on another device signed in to this account. Your saved privacy settings control what mutual follows can see.")
        }
    }

    private func saveSettings() async {
        guard workingOn == nil else { return }
        workingOn = .profile
        notice = nil
        defer { workingOn = nil }
        do {
            try await community.update(draft)
            if let account = community.account { draft = account }
            notice = SettingsNotice(action: .profile, message: "Profile and privacy saved.")
        } catch { notice = SettingsNotice(action: .profile, message: error.localizedDescription) }
    }

    private func sync() async {
        guard workingOn == nil else { return }
        workingOn = .sync
        notice = nil
        defer { workingOn = nil }
        do {
            let message = try await CommunityJournalSync.synchronize(session: community, in: context)
            notice = SettingsNotice(action: .sync, message: message)
        } catch {
            context.rollback()
            notice = SettingsNotice(action: .sync, message: error.localizedDescription)
        }
    }

    private func signOut() async {
        guard workingOn == nil else { return }
        workingOn = .signOut
        notice = nil
        canSignOutLocally = false
        defer { workingOn = nil }
        do {
            try await community.signOut()
            dismiss()
        }
        catch {
            canSignOutLocally = (error as? CommunityError)?.code == "connection"
            if !canSignOutLocally { notice = SettingsNotice(action: .signOut, message: error.localizedDescription) }
        }
    }
}

private enum SettingsAction {
    case profile, sync, signOut
}

private struct SettingsNotice {
    let action: SettingsAction
    let message: String
}

private struct SettingsFeedback: View {
    let action: SettingsAction
    let workingOn: SettingsAction?
    let notice: SettingsNotice?

    var body: some View {
        if workingOn == action {
            ProgressView()
        } else if let notice, notice.action == action {
            Text(notice.message).accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private struct CommunityDeleteAccount: View {
    @Environment(CommunitySession.self) private var community
    @Environment(\.modelContext) private var context
    @State private var password = ""
    @State private var failure: String?
    @State private var busy = false
    @State private var confirm = false

    var body: some View {
        Form {
            Text("This permanently removes your account, server journal, and follows. The journal on this device stays here.")
            SecureField("Account password", text: $password)
            Button("Delete account", role: .destructive) { confirm = true }
                .disabled(password.isEmpty || busy)
            if busy { ProgressView() }
            if let failure { Text(failure) }
        }
        .navigationTitle("Delete account")
        .alert("Permanently delete your account?", isPresented: $confirm) {
            Button("Delete account permanently", role: .destructive) { Task { await deleteAccount() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func deleteAccount() async {
        guard let id = community.account?.id else { return }
        let server = community.serverIdentity
        busy = true
        defer { busy = false }
        do {
            try await community.deleteAccount(password: password)
            password = ""
            try CommunityJournalSync.unlinkDeletedAccount(id, server: server, in: context)
        } catch {
            context.rollback()
            failure = error.localizedDescription
        }
    }
}

private struct CommunityBlockedView: View {
    @Environment(CommunitySession.self) private var community
    @State private var accounts: [CommunityBlockedAccount] = []
    @State private var failure: String?
    @State private var loading = true

    var body: some View {
        List {
            if loading {
                ProgressView()
            } else if let failure {
                Text(failure)
                Button("Retry") { Task { await load() } }
            } else if accounts.isEmpty {
                Text("You haven’t blocked anyone.").passportSecondaryText()
            } else {
                ForEach(accounts) { account in
                    HStack {
                        Text("@\(account.handle)")
                        Spacer()
                        Button("Unblock") { Task { await unblock(account) } }
                            .buttonStyle(.borderless).frame(minHeight: 44)
                    }
                }
            }
        }
        .passportListStyle()
        .navigationTitle("Blocked accounts")
        .task { await load() }
    }

    private func load() async {
        failure = nil
        loading = true
        defer { loading = false }
        do { accounts = try await community.blockedAccounts() }
        catch is CancellationError { }
        catch { failure = error.localizedDescription }
    }

    private func unblock(_ account: CommunityBlockedAccount) async {
        do {
            try await community.setBlocked(false, person: account.id)
            await load()
        } catch { failure = error.localizedDescription }
    }
}

struct CommunityEditionSuggestion: View {
    var festival: WLFestival? = nil
    @Environment(CommunitySession.self) private var community
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var source = ""
    @State private var notes = ""
    @State private var status: String?
    @State private var sending = false
    @State private var submitted = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let festival { Text(festival.passportTitle) }
                    else { TextField("Festival and edition", text: $name) }
                    TextField("Organizer link (optional)", text: $source)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    TextField("What should we know?", text: $notes, axis: .vertical).lineLimit(3...6)
                } footer: {
                    Text("Submissions are reviewed before they appear in the catalog. A personal edition stays in your own journal.")
                }
                Section {
                    if let status { Text(status) }
                    Button("Submit for review") { Task { await submit() } }
                        .disabled(sending || submitted || (festival == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
            .frame(minWidth: 320, minHeight: 340)
            .navigationTitle(festival == nil ? "Suggest an edition" : "Suggest a correction")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func submit() async {
        sending = true
        defer { sending = false }
        do {
            try await community.suggest(name: festival?.passportTitle ?? name, edition: festival?.id,
                                        source: source, notes: notes)
            submitted = true
            status = "Suggestion received."
        } catch { status = error.localizedDescription }
    }
}
