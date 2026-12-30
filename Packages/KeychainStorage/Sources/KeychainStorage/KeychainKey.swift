import Dependencies
import Foundation
import Sharing

public extension SharedReaderKey {
	/// A secret kept in the login Keychain. A value older versions kept in user defaults under the
	/// same name is moved there the first time the key is used.
	static func keychain(_ name: String) -> Self where Self == KeychainKey<String> {
		KeychainKey(name, empty: "", decode: { $0 }, encode: { $0 })
	}

	/// The same for a type stored as its raw string. `empty` is the value that means nothing is set:
	/// it is stored as no item. A stored string the type does not read is a load error.
	static func keychain<Value: RawRepresentable<String>>(
		_ name: String,
		empty: Value
	) -> Self where Self == KeychainKey<Value> {
		KeychainKey(name, empty: empty.rawValue, decode: { Value(rawValue: $0) }, encode: { $0.rawValue })
	}
}

/// See `SharedReaderKey.keychain(_:)`.
public struct KeychainKey<Value: Sendable>: SharedKey {
	private let name: String
	private let empty: String
	private let store: KeychainStore
	/// Where older versions kept the value. `UserDefaults` is documented as thread-safe.
	private nonisolated(unsafe) let preferences: UserDefaults
	private let decode: @Sendable (String) -> Value?
	private let encode: @Sendable (Value) -> String

	fileprivate init(
		_ name: String,
		empty: String,
		decode: @escaping @Sendable (String) -> Value?,
		encode: @escaping @Sendable (Value) -> String
	) {
		@Dependency(KeychainStore.self) var store
		@Dependency(\.defaultAppStorage) var preferences
		self.name = name
		self.empty = empty
		self.store = store
		self.preferences = preferences
		self.decode = decode
		self.encode = encode
	}

	public var id: KeychainKeyID {
		KeychainKeyID(name: name, store: ObjectIdentifier(store))
	}

	/// The first load is synchronous, so the value is there for the first refresh.
	public func load(context: LoadContext<Value>, continuation: LoadContinuation<Value>) {
		switch context {
		case .initialValue:
			continuation.resume(with: Result { try load().value.flatMap(decode) })

		case .userInitiated:
			// Off the cooperative pool: macOS may ask the user before it answers.
			DispatchQueue.global(qos: .userInitiated).async {
				continuation.resume(with: Result {
					let loaded = try load()
					if let moveError = loaded.moveError {
						throw moveError
					}
					return loaded.value.flatMap(decode)
				})
			}
		}
	}

	private func load() throws(KeychainError) -> KeychainStore.Loaded {
		try store.load(name, empty: empty, isValid: { decode($0) != nil }, movingFrom: preferences)
	}

	/// Nothing else writes these items, so there is nothing to observe. What is reported is a value
	/// that loaded but is still in the preferences file: a load can answer with a value or an
	/// error, not both.
	public func subscribe(context _: LoadContext<Value>, subscriber: SharedSubscriber<Value>) -> SharedSubscription {
		if let moveError = store.moveError(name) {
			subscriber.yield(throwing: moveError)
		}
		return SharedSubscription {}
	}

	/// Synchronous when the value was set, so it survives a quit right after.
	public func save(_ value: Value, context: SaveContext, continuation: SaveContinuation) {
		switch context {
		case .didSet:
			continuation.resume(with: Result { try save(value) })

		case .userInitiated:
			DispatchQueue.global(qos: .userInitiated).async {
				continuation.resume(with: Result { try save(value) })
			}
		}
	}

	private func save(_ value: Value) throws(KeychainError) {
		try store.save(encode(value), name: name, empty: empty, removingFrom: preferences)
	}
}

extension KeychainKey: CustomStringConvertible {
	public var description: String {
		".keychain(\(String(reflecting: name)))"
	}
}

public struct KeychainKeyID: Hashable {
	let name: String
	let store: ObjectIdentifier
}
