import SwiftData
import SwiftUI

struct JournalEditProfile: View {
    let profile: WLProfile
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var name: String
    @State private var city: String
    @State private var bio: String
    @State private var failure: String?

    init(profile: WLProfile) {
        self.profile = profile
        _name = State(initialValue: profile.displayName)
        _city = State(initialValue: profile.homeCity)
        _bio = State(initialValue: profile.bio)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                TextField("Home city", text: $city)
                TextField("About your festival taste", text: $bio, axis: .vertical).lineLimit(3...6)
            } footer: {
                Text("Your profile is stored on this device.")
            }
            Section {
                Button("Save profile", action: save).frame(minHeight: 44)
            }
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .background(WristlistTheme.appBackground(for: colorScheme))
        .navigationTitle("Edit profile")
        .alert("Couldn’t save profile", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func save() {
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let homeCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        let biography = bio.trimmingCharacters(in: .whitespacesAndNewlines)
        guard displayName.count <= 80, homeCity.count <= 80, biography.count <= 500 else {
            failure = "Keep your name and city to 80 characters each, and your bio to 500."
            return
        }
        profile.displayName = displayName
        profile.homeCity = homeCity
        profile.bio = biography
        profile.avatarInitials = displayName.split(whereSeparator: \.isWhitespace)
            .prefix(2).compactMap(\.first).map(String.init).joined()
        profile.updatedAt = .now
        do {
            try WristlistDataController.saveIfNeeded(context)
            dismiss()
        } catch {
            context.rollback()
            failure = error.localizedDescription
        }
    }
}
