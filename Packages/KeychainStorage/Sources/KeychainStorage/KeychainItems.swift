import Foundation
import Security
import Synchronization

/// The Keychain items themselves: one string per name.
struct KeychainItems: Sendable {
	/// The item's value, nil when there is no such item.
	var read: @Sendable (_ name: String) throws(KeychainError) -> String?
	/// Sets the item's value, adding the item if needed.
	var write: @Sendable (_ name: String, _ value: String) throws(KeychainError) -> Void
	/// Removes the item; one that does not exist is no error.
	var delete: @Sendable (_ name: String) throws(KeychainError) -> Void
}

extension KeychainItems {
	/// Generic passwords in the login Keychain, under the app's bundle identifier, so a debug build
	/// keeps its own. Only programs signed like the one that added an item read it without macOS
	/// asking the user; why not the data protection Keychain is in the README.
	static func login(service: String, appName: String) -> Self {
		@Sendable
		func query(_ name: String) -> [CFString: Any] {
			[kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
		}

		return Self(
			read: { name throws(KeychainError) in
				var query = query(name)
				query[kSecReturnData] = true
				var result: CFTypeRef?
				let status = SecItemCopyMatching(query as CFDictionary, &result)
				guard status != errSecItemNotFound else {
					return nil
				}
				guard status == errSecSuccess else {
					throw .readFailed(status)
				}
				guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
					throw .readFailed(errSecDecode)
				}
				return value
			},
			write: { name, value throws(KeychainError) in
				let data = Data(value.utf8)
				var status = SecItemUpdate(query(name) as CFDictionary, [kSecValueData: data] as CFDictionary)
				if status == errSecItemNotFound {
					var item = query(name)
					item[kSecValueData] = data
					// What Keychain Access lists the item as.
					item[kSecAttrLabel] = "\(appName): \(name)"
					status = SecItemAdd(item as CFDictionary, nil)
				}
				guard status == errSecSuccess else {
					throw .writeFailed(status)
				}
			},
			delete: { name throws(KeychainError) in
				let status = SecItemDelete(query(name) as CFDictionary)
				guard status == errSecSuccess || status == errSecItemNotFound else {
					throw .writeFailed(status)
				}
			}
		)
	}

	/// Items that live as long as the value does, for tests and previews.
	static func inMemory() -> Self {
		let values = InMemoryValues()
		return Self(
			read: { name throws(KeychainError) in values[name] },
			write: { name, value throws(KeychainError) in values[name] = value },
			delete: { name throws(KeychainError) in values[name] = nil }
		)
	}
}

private final class InMemoryValues: Sendable {
	private let values = Mutex<[String: String]>([:])

	subscript(name: String) -> String? {
		get { values.withLock { $0[name] } }
		set { values.withLock { $0[name] = newValue } }
	}
}
