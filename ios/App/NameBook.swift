import Contacts
import Foundation

/// Names speech should get right: the owner's own list, and contacts if the owner allows it. They stay in memory on this iPhone. The AI
/// gets only the few that sound like something that was said.
@MainActor final class NameBook: ObservableObject {
    static let typed = "encore.names", people = "encore.contactNames"
    @Published private(set) var refused = false
    private var contacts = [String]()

    var own: [String] { Names.list(UserDefaults.standard.string(forKey: Self.typed) ?? "") }
    var all: [String] { own + contacts }
    /// Apple's reader takes about a hundred, one or two words each.
    var forReader: [String] {
        var seen = Set<String>()
        return Array((own + contacts.compactMap { $0.split(separator: " ").first.map(String.init) }).filter { seen.insert($0).inserted }.prefix(100))
    }

    func load() async {
        guard UserDefaults.standard.bool(forKey: Self.people), CNContactStore.authorizationStatus(for: .contacts) != .notDetermined else { contacts = []; return }
        contacts = await Task.detached(priority: .utility) {
            let request = CNContactFetchRequest(keysToFetch: [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey] as [CNKeyDescriptor])
            var found = [String]()
            try? CNContactStore().enumerateContacts(with: request) { one, _ in
                for name in ["\(one.givenName) \(one.familyName)".trimmingCharacters(in: .whitespaces), one.nickname] where !name.isEmpty { found.append(name) }
            }
            return found
        }.value
    }
    /// iOS asks the owner the first time.
    func usePeople(_ on: Bool) async {
        refused = false
        if on, (try? await CNContactStore().requestAccess(for: .contacts)) != true { refused = true; UserDefaults.standard.set(false, forKey: Self.people); return }
        await load()
    }
}
