import Contacts
import Foundation

/// Who sent a Messages banner. Messages' history records a sender's number or address, while the
/// banner's title shows the name Contacts gives them (or, for someone not in Contacts, the number or
/// address itself). A message counts as the banner's only when its sender is the one the title
/// names, so an identical message from someone else is never taken for it. Contacts is asked for
/// only when Messages replies are switched on.
enum IslandMessagesSender {
    static var contactsAuthorized: Bool {
        CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }

    /// Asks for Contacts the first time Messages replies are switched on.
    static func requestContactsIfNeeded() {
        guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined else { return }
        CNContactStore().requestAccess(for: .contacts) { _, _ in }
    }

    /// The title can be checked against a sender: it is a number or address, or Contacts can be read.
    static func canVerify(title: String) -> Bool {
        isHandle(title) || contactsAuthorized
    }

    /// The banner titled `title` was sent by `handle` (a number or address from Messages' history).
    static func matches(title: String, handle: String, contactNames: (String) -> Set<String> = names(forHandle:)) -> Bool {
        let shown = normalized(title)
        guard !shown.isEmpty, !handle.isEmpty else { return false }
        if handle.contains("@") {
            if shown.lowercased() == handle.lowercased() { return true }
        } else if isPhoneNumber(shown) {
            return sameNumber(shown, handle)
        }
        return contactNames(handle).contains { normalized($0).compare(shown, options: [.caseInsensitive]) == .orderedSame }
    }

    /// A title that is itself a number or address: the sender isn't in Contacts.
    static func isHandle(_ title: String) -> Bool {
        let shown = normalized(title)
        return isPhoneNumber(shown) || (shown.contains("@") && !shown.contains(" "))
    }

    private static func isPhoneNumber(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber)
        return digits.count >= 6 && text.allSatisfy { $0.isNumber || " +-().".contains($0) }
    }

    /// The same number written in national or international form ("0412 345 678", "+61 412 345 678").
    private static func sameNumber(_ a: String, _ b: String) -> Bool {
        let x = a.filter(\.isNumber), y = b.filter(\.isNumber)
        guard x.count >= 6, y.count >= 6 else { return false }
        let tail = min(8, x.count, y.count)
        return x.suffix(tail) == y.suffix(tail)
    }

    private static func normalized(_ text: String) -> String {
        text.unicodeScalars.filter { $0 != "\u{200E}" && $0 != "\u{200F}" && $0 != "\u{2068}" && $0 != "\u{2069}" }
            .map(String.init).joined()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The names Contacts gives the person with this number or address, as a banner may show them.
    static func names(forHandle handle: String) -> Set<String> {
        guard contactsAuthorized else { return [] }
        let predicate = handle.contains("@")
            ? CNContact.predicateForContacts(matchingEmailAddress: handle)
            : CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: handle))
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactGivenNameKey as CNKeyDescriptor, CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor, CNContactOrganizationNameKey as CNKeyDescriptor,
        ]
        guard let contacts = try? CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys) else { return [] }
        var names = Set<String>()
        for contact in contacts {
            let parts: [String?] = [CNContactFormatter.string(from: contact, style: .fullName), contact.givenName,
                         contact.nickname, contact.organizationName,
                         [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " "),
                         [contact.familyName, contact.givenName].filter { !$0.isEmpty }.joined(separator: " ")]
            names.formUnion(parts.compactMap { $0 }.filter { !$0.isEmpty })
        }
        return names
    }
}
