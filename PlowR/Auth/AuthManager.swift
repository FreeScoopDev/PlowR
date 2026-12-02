import Foundation
import AuthenticationServices
import Security

/// Where the signed-in Apple user ID is kept between launches.
protocol SavedSignIn {
    func save(_ userID: String)
    func load() -> String?
    func delete()
}

/// One generic-password item in the Keychain, on this device only (never
/// in iCloud Keychain). Save, read and delete share one query, so a delete
/// always finds what a save wrote. The sign-in uses it, and so does the
/// backup's install token (BackupTokenStore).
nonisolated struct KeychainItem: Sendable {
    var account: String
    var service = "com.Scoops.PlowR"
    /// The sign-in's is readable only while the phone is unlocked; the
    /// backup token's after the first unlock (a launch in the background).
    var afterFirstUnlock = false

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrAccount: account,
         kSecAttrService: service]
    }

    /// Whether the item was written.
    @discardableResult
    func save(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        var query = item
        query[kSecValueData] = data
        query[kSecAttrAccessible] = afterFirstUnlock ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemDelete(item as CFDictionary)
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    func delete() {
        SecItemDelete(item as CFDictionary)
    }

    /// What a read found: the text, nothing saved, or no answer (the phone
    /// is locked, or no Keychain access). Only `missing` means none.
    enum Read: Equatable, Sendable {
        case found(String)
        case missing
        case unreadable
    }

    /// The item's text as saved, empty included; nil when there's none or
    /// it can't be read.
    func text() -> String? {
        var query = item
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        guard let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func read() -> Read {
        var query = item
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess:
            guard let data = result as? Data, let text = String(data: data, encoding: .utf8) else { return .unreadable }
            return text.isEmpty ? .missing : .found(text)
        case errSecItemNotFound:
            return .missing
        default:
            return .unreadable
        }
    }
}

/// The signed-in Apple user ID in the Keychain (KeychainItem).
struct KeychainSignIn: SavedSignIn {
    private let keychain = KeychainItem(account: "appleUserID")

    func save(_ userID: String) {
        keychain.save(userID)
    }

    func load() -> String? {
        keychain.text()
    }

    func delete() {
        keychain.delete()
    }

    typealias Read = KeychainItem.Read

    func read() -> Read { keychain.read() }
}

@Observable
final class AuthManager {
    var isSignedIn = false
    var userID: String = ""
    var operatorName: String = ""
    /// A check is waiting on Apple: the launch check and a return to the app
    /// can overlap. Observed: a link that opened the app waits for it
    /// (IncomingLinks), since at launch Apple answers after the app is up.
    private(set) var isChecking = false
    /// Bumped by every sign-in and sign-out, so a slow check that answers
    /// afterwards can't undo what the user just did.
    @ObservationIgnored private var generation = 0
    /// The Keychain in the app. Tests pass their own: a test build isn't
    /// signed, so it has no Keychain access (errSecMissingEntitlement).
    private let saved: any SavedSignIn

    init(saved: any SavedSignIn = KeychainSignIn()) {
        self.saved = saved
        checkExistingCredentials()
    }

    func checkExistingCredentials() {
        // One-time migration: move appleUserID from UserDefaults to Keychain
        if let legacy = UserDefaults.standard.string(forKey: "appleUserID") {
            saved.save(legacy)
            UserDefaults.standard.removeObject(forKey: "appleUserID")
        }

        guard let savedUserID = saved.load() else { return }

        isChecking = true
        let started = generation
        let provider = ASAuthorizationAppleIDProvider()
        provider.getCredentialState(forUserID: savedUserID) { [weak self] state, error in
            let keep = Self.keepsSession(state: state, error: error)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isChecking = false
                // Signed in or out by hand while Apple was answering: that stands.
                guard self.generation == started else { return }
                if keep {
                    self.isSignedIn = true
                    self.userID = savedUserID
                    self.operatorName = UserDefaults.standard.string(forKey: "operatorName") ?? ""
                } else {
                    self.isSignedIn = false
                    self.saved.delete()
                }
            }
        }
    }

    /// Checks again when the app comes to the front signed out. Started in the
    /// background while the phone was locked (a geofence can do that), PlowR
    /// can't read the saved sign-in from the Keychain, and it didn't look again
    /// once opened, so the user saw the sign-in screen and needed signal.
    func recheckIfSignedOut() {
        guard !isSignedIn, !isChecking else { return }
        checkExistingCredentials()
    }

    /// Whether a saved sign-in survives the check at launch. Only an answer
    /// from Apple ends it: revoked, not found or transferred. An error, such
    /// as no signal on a job site, keeps it. Signing out on an error deleted
    /// the saved ID and locked the user out of their routes until they had
    /// signal to sign in again.
    nonisolated static func keepsSession(state: ASAuthorizationAppleIDProvider.CredentialState, error: Error?) -> Bool {
        guard error == nil else { return true }
        return state == .authorized
    }

    func signIn(userID: String, fullName: PersonNameComponents?) {
        generation += 1
        self.userID = userID
        self.isSignedIn = true
        saved.save(userID)

        if let name = fullName, let given = name.givenName, !given.isEmpty {
            let formatter = PersonNameComponentsFormatter()
            let nameStr = formatter.string(from: name)
            self.operatorName = nameStr
            UserDefaults.standard.set(nameStr, forKey: "operatorName")
        } else {
            self.operatorName = UserDefaults.standard.string(forKey: "operatorName") ?? ""
        }
    }

    func signOut() {
        generation += 1
        isSignedIn = false
        userID = ""
        operatorName = ""
        saved.delete()
        UserDefaults.standard.removeObject(forKey: "operatorName")
        // The weather kept for this business: its area, its address's pin
        // and the business the background refresh is for.
        WeatherRefresh.signedOut()
    }
}
