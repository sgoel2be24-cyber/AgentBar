import XCTest
@testable import AgentBar

/// Regression cover for "Claude usage stopped refreshing".
///
/// Observed on 2026-08-11: the access token in `Claude Code-credentials` had
/// expired at 22:20. AgentBar read the token but never looked at the `expiresAt`
/// stored beside it, so every refresh sent a dead credential — the first call
/// returned 401 and the endpoint then rate-limited the account (sustained 429s).
/// `cachedOrThrow` swallowed both, so the row kept showing the last good numbers
/// with no indication anything was wrong.
final class ClaudeCredentialExpiryTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func credential(expiringAt offset: TimeInterval?) -> ClaudeOAuthToken {
        ClaudeOAuthToken(
            accessToken: "token",
            expiresAt: offset.map { (now.timeIntervalSince1970 + $0) * 1_000 }
        )
    }

    // MARK: - Expiry arithmetic

    func testTokenPastItsExpiryIsExpired() {
        XCTAssertTrue(credential(expiringAt: -1).isExpired(at: now))
        XCTAssertTrue(credential(expiringAt: -3_600).isExpired(at: now))
    }

    func testComfortablyValidTokenIsNotExpired() {
        XCTAssertFalse(credential(expiringAt: 3_600).isExpired(at: now))
    }

    /// A token about to lapse is treated as expired; the round trip would land
    /// after it dies and burn a rate-limit slot for nothing.
    func testTokenInsideTheGracePeriodIsTreatedAsExpired() {
        XCTAssertTrue(credential(expiringAt: 5).isExpired(at: now))
        XCTAssertFalse(
            credential(
                expiringAt: ClaudeOAuthToken.expiryGracePeriod + 5
            ).isExpired(at: now)
        )
    }

    /// A credential with no expiry field must not be assumed dead — older
    /// blobs and test fixtures have none, and failing closed there would break
    /// a working sign-in.
    func testMissingExpiryIsNotTreatedAsExpired() {
        XCTAssertFalse(credential(expiringAt: nil).isExpired(at: now))
        XCTAssertFalse(ClaudeOAuthToken(accessToken: "t", expiresAt: 0).isExpired(at: now))
    }

    // MARK: - Parsing the real blob shape

    func testParsesTokenAndExpiryFromTheStoredCredential() throws {
        let json = """
        {"claudeAiOauth":{"accessToken":"sk-ant-oat-example",
         "expiresAt":1800000000000,"refreshToken":"sk-ant-ort-example",
         "scopes":["user:inference"],"subscriptionType":"pro"}}
        """
        let parsed = try XCTUnwrap(ClaudeUsageProvider.parseCredentials(from: json))
        XCTAssertEqual(parsed.accessToken, "sk-ant-oat-example")
        XCTAssertEqual(parsed.expiryDate, Date(timeIntervalSince1970: 1_800_000_000))
        // The existing token-only entry point keeps working.
        XCTAssertEqual(
            ClaudeUsageProvider.parseAccessToken(from: json),
            "sk-ant-oat-example"
        )
    }

    func testGarbageCredentialParsesToNothing() {
        XCTAssertNil(ClaudeUsageProvider.parseCredentials(from: "not json"))
        XCTAssertNil(ClaudeUsageProvider.parseAccessToken(from: "not json"))
    }

    // MARK: - The fix: no request is sent with a dead credential

    /// The core assertion. With an expired credential the provider must not
    /// reach the network at all — that is what stops the 401-then-429 spiral.
    func testExpiredCredentialSendsNoRequest() async {
        let defaults = UserDefaults(suiteName: "claude-expiry-\(UUID().uuidString)")!
        let counter = RequestCounter()
        ExpiryMockURLProtocol.reset()
        ExpiryMockURLProtocol.stubResponse(data: Data("{}".utf8), statusCode: 200)
        ExpiryMockURLProtocol.onRequest = { _ in counter.increment() }
        defer { ExpiryMockURLProtocol.reset() }

        let provider = ClaudeUsageProvider(
            session: ExpiryMockURLProtocol.session(),
            credentialProvider: { "expired-token" },
            credentialStateProvider: { .expired },
            defaults: defaults
        )

        _ = try? await provider.fetchUsage()
        XCTAssertEqual(counter.count, 0, "an expired credential must not be sent")
    }

    func testValidCredentialStillSendsTheRequest() async {
        let defaults = UserDefaults(suiteName: "claude-expiry-\(UUID().uuidString)")!
        let counter = RequestCounter()
        ExpiryMockURLProtocol.reset()
        ExpiryMockURLProtocol.stubResponse(data: Data("{}".utf8), statusCode: 200)
        ExpiryMockURLProtocol.onRequest = { _ in counter.increment() }
        defer { ExpiryMockURLProtocol.reset() }

        let provider = ClaudeUsageProvider(
            session: ExpiryMockURLProtocol.session(),
            credentialProvider: { "good-token" },
            credentialStateProvider: { .valid },
            defaults: defaults
        )

        _ = try? await provider.fetchUsage()
        XCTAssertEqual(counter.count, 1)
    }

    /// An injected token means the caller vouches for it; the Keychain expiry
    /// check must not silently disable those providers (which would have made
    /// every existing provider test short-circuit on a machine whose real token
    /// happened to be expired).
    func testInjectedCredentialDefaultsToUsable() async {
        let defaults = UserDefaults(suiteName: "claude-expiry-\(UUID().uuidString)")!
        let counter = RequestCounter()
        ExpiryMockURLProtocol.reset()
        ExpiryMockURLProtocol.stubResponse(data: Data("{}".utf8), statusCode: 200)
        ExpiryMockURLProtocol.onRequest = { _ in counter.increment() }
        defer { ExpiryMockURLProtocol.reset() }

        let provider = ClaudeUsageProvider(
            session: ExpiryMockURLProtocol.session(),
            credentialProvider: { "token" },
            defaults: defaults
        )

        _ = try? await provider.fetchUsage()
        XCTAssertEqual(counter.count, 1)
    }

    // MARK: - The user-visible reason

    func testExpiredStateNamesTheFix() {
        XCTAssertEqual(
            ClaudeCredentialState.expired.statusMessage,
            "Claude sign-in expired — run `claude` in a terminal to refresh"
        )
        XCTAssertNotNil(ClaudeCredentialState.missing.statusMessage)
        XCTAssertNil(ClaudeCredentialState.valid.statusMessage)
    }

    func testOnlyAValidCredentialCanAuthenticate() {
        XCTAssertTrue(ClaudeCredentialState.valid.canAuthenticate)
        XCTAssertFalse(ClaudeCredentialState.expired.canAuthenticate)
        XCTAssertFalse(ClaudeCredentialState.missing.canAuthenticate)
    }

    @MainActor
    func testFooterReportsTheStaleCredentialAlongsideGoodProviders() async {
        let previous = UsageViewModel.credentialStatusProvider
        UsageViewModel.credentialStatusProvider = {
            ClaudeCredentialState.expired.statusMessage
        }
        defer { UsageViewModel.credentialStatusProvider = previous }

        XCTAssertEqual(
            UsageViewModel.credentialStatusMessage(),
            "Claude sign-in expired — run `claude` in a terminal to refresh"
        )
    }

    @MainActor
    func testFooterStaysQuietWhenTheCredentialIsHealthy() {
        let previous = UsageViewModel.credentialStatusProvider
        UsageViewModel.credentialStatusProvider = { ClaudeCredentialState.valid.statusMessage }
        defer { UsageViewModel.credentialStatusProvider = previous }

        XCTAssertNil(UsageViewModel.credentialStatusMessage())
    }

    @MainActor
    func testFooterExplainsHowToRecoverMissingCredentials() {
        let previous = UsageViewModel.credentialStatusProvider
        UsageViewModel.credentialStatusProvider = { ClaudeCredentialState.missing.statusMessage }
        defer { UsageViewModel.credentialStatusProvider = previous }

        XCTAssertEqual(UsageViewModel.credentialStatusMessage(claudeEnabled: true), ClaudeCredentialState.missing.statusMessage)
    }

    @MainActor
    func testFooterStaysQuietWhenClaudeUsageIsDisabledEvenIfExpired() {
        let previous = UsageViewModel.credentialStatusProvider
        UsageViewModel.credentialStatusProvider = { ClaudeCredentialState.expired.statusMessage }
        defer { UsageViewModel.credentialStatusProvider = previous }

        XCTAssertNil(UsageViewModel.credentialStatusMessage(claudeEnabled: false))
    }
}

/// Thread-safe counter for the mock's escaping request callback.
private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock(); value += 1; lock.unlock()
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }; return value
    }
}

/// Local stand-in: the Claude test file's mock is file-private.
private final class ExpiryMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var stubData = Data()
    nonisolated(unsafe) static var stubStatusCode = 200
    nonisolated(unsafe) static var onRequest: ((URLRequest) -> Void)?

    static func reset() {
        stubData = Data()
        stubStatusCode = 200
        onRequest = nil
    }

    static func stubResponse(data: Data, statusCode: Int) {
        stubData = data
        stubStatusCode = statusCode
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ExpiryMockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.onRequest?(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: Self.stubStatusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.stubData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
