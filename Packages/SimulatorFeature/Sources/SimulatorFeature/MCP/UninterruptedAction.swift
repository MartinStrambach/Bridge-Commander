/// Runs `action` to its end once it has started, though the calling task is cancelled meanwhile; an
/// already cancelled task does not start it.
///
/// An action stopped halfway leaves the simulator in a state nobody asked for: a finger or a
/// modifier key still down (each lifts only after a wait, which cancellation ends by throwing), or
/// a device shut down for an erase and never booted again.
func uninterrupted<Value: Sendable>(_ action: @escaping @Sendable () async throws -> Value) async throws -> Value {
	try Task.checkCancellation()
	// A task of its own does not inherit the caller's cancellation.
	return try await Task { try await action() }.value
}
