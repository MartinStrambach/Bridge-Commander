import Foundation
import Testing
@testable import ProcessExecution

@Suite("Credentials in URLs")
struct URLCredentialsTests {
	@Test("an HTTP URL loses its user part, any other only its password", arguments: [
		("https://me:s3cret@example.com/a/b.git", "https://<redacted>@example.com/a/b.git"),
		("https://s3cret@example.com/a/b.git", "https://<redacted>@example.com/a/b.git"),
		("HTTPS://me:s3@cret@example.com/a", "HTTPS://<redacted>@example.com/a"),
		("https://me:s3/cret@example.com/a", "https://<redacted>@example.com/a"),
		("https://example.com:8443/@scope/b", "https://example.com:8443/@scope/b"),
		("ssh://git:s3/cret@example.com/a", "ssh://git:<redacted>@example.com/a"),
		("ssh://example.com:22/a@b", "ssh://example.com:22/a@b"),
		("ssh://git:s3cret@example.com/a", "ssh://git:<redacted>@example.com/a"),
		("ssh://git@example.com:22/a", "ssh://git@example.com:22/a"),
		("git@example.com:a/b.git", "git@example.com:a/b.git"),
		("https://example.com/@scope/b", "https://example.com/@scope/b"),
		("see https://t0ken@a.example/x and https://b.example", "see https://<redacted>@a.example/x and https://b.example"),
	])
	func redaction(text: String, expected: String) {
		#expect(text.redactingURLCredentials == expected)
	}

	@Test("a logged command carries no credentials, however long its URL")
	func commandLine() {
		let token = String(repeating: "x", count: 300)
		#expect(
			GitCommandLog.commandLine(["clone", "https://me:\(token)@example.com/a.git"])
				== "clone https://<redacted>@example.com/a.git"
		)
	}

	@Test("a progress meter leaves only its last step in an error")
	func errorWithoutProgress() {
		let result = ProcessResult(
			exitCode: 128,
			output: Data(),
			error: Data("Cloning into 'a'...\nReceiving:  10% (1/10)\rReceiving:  20% (2/10)\rfatal: early EOF\r\nfatal: gone\n".utf8)
		)
		#expect(result.trimmedErrorWithoutProgress == "Cloning into 'a'...\nfatal: early EOF\nfatal: gone")
	}

	@Test("the error stream is handed over as it arrives, and still collected")
	func errorOutputIsStreamed() async {
		let collector = PipeDataCollector()
		let result = await ProcessRunner.run(
			executableURL: URL(filePath: "/bin/sh"),
			arguments: ["-c", "echo one >&2; echo out; echo two >&2"],
			onErrorOutput: { collector.append($0) }
		)
		#expect(String(decoding: collector.getData(), as: UTF8.self) == "one\ntwo\n")
		#expect(result.errorString == "one\ntwo\n")
		#expect(result.trimmedOutput == "out")
	}
}
