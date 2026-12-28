import Darwin
import Foundation
import Testing
@testable import SimulatorFeature

/// The server itself, over HTTP: what a terminal is told, and who gets an answer. Only `tools/list`
/// is asked for, which touches no simulator.
struct SimulatorMCPServerTests {
	private struct Environment {
		let url: URL
		let token: String?

		init(_ variables: [String]) throws {
			func value(_ name: String) -> String? {
				variables.first { $0.hasPrefix("\(name)=") }.map { String($0.dropFirst(name.count + 1)) }
			}
			url = try #require(value("BC_SIMULATOR_MCP_URL").flatMap { URL(string: $0) })
			token = value("BC_TERMINAL_SESSION_ID")
		}
	}

	private func status(of url: URL, token: String?) async throws -> Int? {
		var request = URLRequest(url: url, timeoutInterval: 10)
		request.httpMethod = "POST"
		request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
		request.setValue(token, forHTTPHeaderField: SimulatorMCPHandler.sessionHeader)
		let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
		return (response as? HTTPURLResponse)?.statusCode
	}

	@Test
	func aTerminalsTokenIsAcceptedAndNothingElse() async throws {
		let server = SimulatorMCPServer(preferredPort: 0)
		let session = UUID()
		let environment = try Environment(server.terminalEnvironment(sessionId: session, repositoryPath: "/repos/app"))
		let token = try #require(environment.token)

		#expect(try await status(of: environment.url, token: token) == 200)
		#expect(try await status(of: environment.url, token: nil) == 400)
		#expect(try await status(of: environment.url, token: "none") == 400)
		#expect(try await status(of: environment.url, token: session.uuidString) == 400)
	}

	@Test
	func everyTerminalGetsATokenOfItsOwn() throws {
		let server = SimulatorMCPServer(preferredPort: 0)
		let session = UUID()
		let tokens = try (0..<3).map { _ in
			try Environment(server.terminalEnvironment(sessionId: session, repositoryPath: "/repos/app")).token
		}
		#expect(Set(tokens).count == 3)
		#expect(tokens.allSatisfy { $0?.count == 64 })
	}

	/// Also releases a server that never settled, which traps unless `deinit` balances its group.
	@Test
	func aTerminalGetsNoTokenWhileTheServerIsNotListening() throws {
		let server = SimulatorMCPServer(preferredPort: 0)
		let environment = try Environment(server.environment(for: SimulatorMCPCaller(sessionId: UUID(), repositoryPath: "/repos/app")))
		#expect(environment.url.absoluteString == "http://127.0.0.1:0/mcp")
		#expect(environment.token == nil)
	}

	/// Another user's program on the app's port, there before the app: the first terminal is not
	/// sent to it.
	@Test
	func aTakenPortIsNeverHandedOut() async throws {
		let squatter = try #require(Self.listeningSocket())
		defer { close(squatter.descriptor) }

		let server = SimulatorMCPServer(preferredPort: squatter.port)
		let environment = try Environment(server.terminalEnvironment(sessionId: UUID(), repositoryPath: "/repos/app"))

		#expect(environment.url.port != Int(squatter.port))
		#expect(environment.url.port != 0)
		#expect(try await status(of: environment.url, token: environment.token) == 200)
	}

	/// A socket listening on a free loopback port.
	private static func listeningSocket() -> (descriptor: Int32, port: UInt16)? {
		let descriptor = socket(AF_INET, SOCK_STREAM, 0)
		var address = sockaddr_in()
		address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
		address.sin_family = sa_family_t(AF_INET)
		address.sin_addr.s_addr = inet_addr("127.0.0.1")
		var length = socklen_t(MemoryLayout<sockaddr_in>.size)
		let isListening = withUnsafeMutablePointer(to: &address) { pointer in
			pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
				bind(descriptor, address, length) == 0
					&& listen(descriptor, 1) == 0
					&& getsockname(descriptor, address, &length) == 0
			}
		}
		guard isListening else {
			close(descriptor)
			return nil
		}
		return (descriptor, UInt16(bigEndian: address.sin_port))
	}
}
