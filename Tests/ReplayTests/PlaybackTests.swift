import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Testing

@testable import Replay
@testable import ReplayTesting

// These tests touch global URLProtocol and PlaybackStore state directly.
// `.serialized` only orders tests inside this suite;
// `.playbackIsolated` also prevents cross-suite interference with tests using `.replay(...)`.
@Suite("Playback Tests", .serialized, .playbackIsolated)
struct PlaybackTests {
    private final class NetworkStubURLProtocol: URLProtocol {
        // Test-only shared state.
        // Safe here because the enclosing suite is `.serialized` and access is deterministic.
        nonisolated(unsafe) static var response: (status: Int, body: Data) = (200, Data())

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host == "network-stub.example"
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }

            let stub = Self.response
            let headers = ["Content-Type": "text/plain"]
            let httpResponse = HTTPURLResponse(
                url: url,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!

            client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    // MARK: - ReplayScope Tests

    @Suite("ReplayScope Tests")
    struct ReplayScopeTests {
        @Test("global scope exists")
        func globalScope() {
            let scope: ReplayScope = .global
            #expect(scope == .global)
        }

        @Test("test scope exists")
        func testScope() {
            let scope: ReplayScope = .test
            #expect(scope == .test)
        }

        @Test("scopes are Sendable")
        func sendable() async {
            let scope: ReplayScope = .test
            await Task.detached {
                _ = scope
            }.value
        }
    }

    // MARK: - PlaybackConfiguration.Source Tests

    @Suite("PlaybackConfiguration.Source Tests")
    struct SourceTests {
        @Test("file source holds URL")
        func fileSource() {
            let url = URL(fileURLWithPath: "/tmp/test.har")
            let source: PlaybackConfiguration.Source = .file(url)

            if case .file(let storedURL) = source {
                #expect(storedURL == url)
            } else {
                Issue.record("Expected .file source")
            }
        }

        @Test("entries source holds HAR.Entry array")
        func entriesSource() {
            let entries = [makeTestEntry()]
            let source: PlaybackConfiguration.Source = .entries(entries)

            if case .entries(let storedEntries) = source {
                #expect(storedEntries.count == 1)
            } else {
                Issue.record("Expected .entries source")
            }
        }

        @Test("stubs source holds Stub array")
        func stubsSource() {
            let stubs: [Stub] = [.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Success" })]
            let source: PlaybackConfiguration.Source = .stubs(stubs)

            if case .stubs(let storedStubs) = source {
                #expect(storedStubs.count == 1)
            } else {
                Issue.record("Expected .stubs source")
            }
        }
    }

    // MARK: - PlaybackConfiguration Tests

    @Suite("PlaybackConfiguration Tests")
    struct ConfigurationTests {
        @Test("initializes with source only")
        func initWithSourceOnly() {
            let stubs: [Stub] = [.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Success" })]
            let config = PlaybackConfiguration(source: .stubs(stubs))

            if case .stubs = config.source {
                #expect(Bool(true))
            } else {
                Issue.record("Expected .stubs source")
            }
            #expect(config.playbackMode == .strict)
            #expect(config.recordMode == .none)
            #expect(config.matchers.isEmpty == false)
            #expect(config.filters.isEmpty)
        }

        @Test("initializes with all parameters")
        func initWithAllParameters() {
            let config = PlaybackConfiguration(
                source: .entries([makeTestEntry()]),
                playbackMode: .passthrough,
                recordMode: .none,
                matchers: [],
                filters: []
            )

            if case .entries = config.source {
                #expect(Bool(true))
            } else {
                Issue.record("Expected .entries source")
            }
            #expect(config.playbackMode == .passthrough)
            #expect(config.recordMode == .none)
            #expect(config.matchers.isEmpty)
            #expect(config.filters.isEmpty)
        }

        @Test("configuration is Sendable")
        func sendable() async {
            let config = PlaybackConfiguration(
                source: .stubs([.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Success" })]),
                playbackMode: .strict,
                recordMode: .none
            )

            await Task.detached {
                _ = config.playbackMode
            }.value
        }
    }

    // MARK: - PlaybackStore Tests

    @Suite("PlaybackStore Tests")
    struct PlaybackStoreTests {
        @Test("shared instance exists")
        func sharedInstance() async {
            _ = PlaybackStore.shared
        }

        @Test("configure with stubs populates entries")
        func configureWithStubs() async throws {
            let store = PlaybackStore()
            let stubs: [Stub] = [
                .get("https://example.com/api", 200, ["Content-Type": "text/plain"]) { "OK" },
                .post("https://example.com/users", 201, ["Content-Type": "text/plain"]) { "Created" },
                .put("https://example.com/users/1", 200, ["Content-Type": "text/plain"]) { "Updated" },
                .delete("https://example.com/users/1", 204, ["Content-Type": "text/plain"]) { "Deleted" },
                .patch("https://example.com/users/1", 200, ["Content-Type": "text/plain"]) { "Patched" },
                .head("https://example.com/users/1", 200, ["Content-Type": "text/plain"]),
                .options("https://example.com/users/1", 200, ["Content-Type": "text/plain"]),
                .trace("https://example.com/users/1", 200, ["Content-Type": "text/plain"]),
                .connect("https://example.com/users/1", 200, ["Content-Type": "text/plain"]),
                Stub(
                    .custom("SYNC"),
                    URL(string: "https://example.com/users")!,
                    status: 200,
                    headers: ["Content-Type": "text/plain"],
                    body: "Sync"
                ),
            ]

            try await store.configure(PlaybackConfiguration(source: .stubs(stubs)))
            let entries = await store.getAvailableEntries()

            #expect(entries.count == stubs.count)
            #expect(entries[0].request.url == "https://example.com/api")
            #expect(entries[0].response.status == 200)
            #expect(entries[0].response.headers.contains { $0.name == "Content-Type" && $0.value == "text/plain" })
        }

        @Test("configure with entries populates entries")
        func configureWithEntries() async throws {
            let store = PlaybackStore()
            let entries = [makeTestEntry(), makeTestEntry()]

            try await store.configure(PlaybackConfiguration(source: .entries(entries)))
            let storedEntries = await store.getAvailableEntries()

            #expect(storedEntries.count == 2)
        }

        @Test("configure with log populates entries")
        func configureWithLog_populatesEntries_removedCase() async throws {
            // `.log` was removed pre-1.0; use `.entries(log.entries)` instead.
            let store = PlaybackStore()
            let entry = makeTestEntry()
            try await store.configure(PlaybackConfiguration(source: .entries([entry])))
            let entries = await store.getAvailableEntries()
            #expect(entries.count == 1)
        }

        @Test("configure with missing file throws in strict mode")
        func configureWithMissingFileStrictThrows() async {
            let store = PlaybackStore()
            let url = URL(fileURLWithPath: "/tmp/replay-missing-\(UUID().uuidString).har")

            await #expect(throws: Error.self) {
                try await store.configure(
                    PlaybackConfiguration(
                        source: .file(url),
                        playbackMode: .strict,
                        recordMode: .none
                    )
                )
            }
        }

        @Test("configure with missing file succeeds when recording is enabled")
        func configureWithMissingFileRecordingSucceeds() async throws {
            let store = PlaybackStore()
            let url = URL(fileURLWithPath: "/tmp/replay-missing-\(UUID().uuidString).har")

            try await store.configure(
                PlaybackConfiguration(
                    source: .file(url),
                    playbackMode: .strict,
                    recordMode: .once
                )
            )
            #expect(await store.getAvailableEntries().isEmpty)
        }

        @Test("Rewrite keeps the archive until the first recording and starts a fresh log")
        func rewriteExistingArchive() async throws {
            let archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".har")
            defer { try? FileManager.default.removeItem(at: archive) }
            var original = HAR.create(creator: "Previous recording")
            original.entries = [makeTestEntry()]
            let originalData = try HAR.encode(original)
            try originalData.write(to: archive)
            let reader = try FileHandle(forReadingFrom: archive)
            defer { reader.closeFile() }

            let store = PlaybackStore()
            let configuration = PlaybackConfiguration(source: .file(archive), recordMode: .rewrite)
            try await store.configure(configuration)
            await store.flush()
            #expect(try Data(contentsOf: archive) == originalData)

            let url = try #require(URL(string: original.entries[0].request.url))
            let request = URLRequest(url: url)
            guard case .network(true) = try await store.checkRequest(request) else {
                Issue.record("Expected to record a new response for the old URL")
                return
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil))
            try await store.recordResponse(
                request: request, response: response, data: Data(), duration: 0, startTime: Date())
            #expect(reader.readDataToEndOfFile() == originalData)
            let first = try HAR.load(from: archive)
            #expect(first.creator == HAR.create().creator)
            #expect(first.entries.map(\.response.status) == [201])

            let next = makeTestEntryFor(url: url, status: 202, body: "Accepted")
            try await store.recordEntry(next)
            #expect(try HAR.load(from: archive).entries.map(\.response.status) == [201, 202])

            try await store.configure(configuration)
            try await store.recordEntry(next)
            #expect(try HAR.load(from: archive).entries.map(\.response.status) == [202])
        }

        @Test("A failed rewrite entry is excluded when the save is retried")
        func rewriteAfterFailedSave() async throws {
            let files = FileManager.default
            let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let archive = directory.appendingPathComponent("recording.har")
            defer { try? files.removeItem(at: directory) }
            let store = PlaybackStore()
            try await store.configure(.init(source: .file(archive), recordMode: .rewrite))
            // A directory at the archive path makes the first write fail.
            try files.createDirectory(at: archive, withIntermediateDirectories: true)
            let entry = makeTestEntry()
            await #expect(throws: Error.self) { try await store.recordEntry(entry) }
            #expect(await store.getAvailableEntries().isEmpty)

            try files.removeItem(at: archive)
            try await store.recordEntry(entry)
            #expect(try HAR.load(from: archive).entries.count == 1)
        }

        @Test("getAvailableEntries returns configured entries")
        func getAvailableEntries() async throws {
            let store = PlaybackStore()
            let stubs: [Stub] = [.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Test" })]

            try await store.configure(PlaybackConfiguration(source: .stubs(stubs)))
            let entries = await store.getAvailableEntries()

            #expect(entries.count == 1)
            #expect(entries[0].request.url == "https://example.com")
        }

        @Test("handleRequest returns matching entry response")
        func handleRequestMatching() async throws {
            let store = PlaybackStore()
            let url = URL(string: "https://example.com/test")!
            let stubs: [Stub] = [.get(url.absoluteString, 200, ["Content-Type": "text/plain"], { "Success" })]

            try await store.configure(PlaybackConfiguration(source: .stubs(stubs)))

            var request = URLRequest(url: url)
            request.httpMethod = "GET"

            let (response, data) = try await store.handleRequest(request)

            #expect(response.statusCode == 200)
            #expect(String(data: data, encoding: .utf8) == "Success")
        }

        @Test("handleRequest throws when not configured")
        func handleRequestNotConfigured() async throws {
            let store = PlaybackStore()
            let request = URLRequest(url: URL(string: "https://example.com")!)

            await #expect(throws: ReplayError.self) {
                try await store.handleRequest(request)
            }
        }

        @Test("handleRequest throws in strict mode when no match")
        func handleRequestStrictNoMatch() async throws {
            let store = PlaybackStore()
            let stubs: [Stub] = [.get("https://example.com/api", 200, ["Content-Type": "text/plain"], { "Success" })]

            try await store.configure(
                PlaybackConfiguration(
                    source: .stubs(stubs),
                    playbackMode: .strict,
                    recordMode: .none
                )
            )

            let request = URLRequest(url: URL(string: "https://different.com")!)

            await #expect(throws: ReplayError.self) {
                try await store.handleRequest(request)
            }
        }

        @Test("clear resets store state")
        func clearResetsState() async throws {
            let store = PlaybackStore()
            let stubs: [Stub] = [.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Success" })]

            try await store.configure(PlaybackConfiguration(source: .stubs(stubs)))
            #expect(await store.getAvailableEntries().count == 1)

            await store.clear()
            #expect(await store.getAvailableEntries().isEmpty)
        }

        @Test("clear allows reconfiguration")
        func clearAllowsReconfiguration() async throws {
            let store = PlaybackStore()

            try await store.configure(
                PlaybackConfiguration(
                    source: .stubs([.get("https://first.com", 200, ["Content-Type": "text/plain"], { "Success" })]))
            )
            #expect(await store.getAvailableEntries().count == 1)

            await store.clear()

            try await store.configure(
                PlaybackConfiguration(
                    source: .stubs([
                        .get("https://second.com", 200, ["Content-Type": "text/plain"], { "Success" }),
                        .get("https://third.com", 200, ["Content-Type": "text/plain"], { "Success" }),
                    ])
                )
            )
            #expect(await store.getAvailableEntries().count == 2)
        }
    }

    // MARK: - PlaybackStoreRegistry Tests

    @Suite("PlaybackStoreRegistry Tests")
    struct PlaybackStoreRegistryTests {
        @Test("shared instance exists")
        func sharedInstance() {
            _ = PlaybackStoreRegistry.shared
        }

        @Test("register returns stable key")
        func registerReturnsStableKey() {
            let registry = PlaybackStoreRegistry()
            let store = PlaybackStore()

            let key1 = registry.register(store)
            let key2 = registry.register(store)

            #expect(key1 == key2)
        }

        @Test("register returns unique keys for different stores")
        func registerReturnsUniqueKeys() {
            let registry = PlaybackStoreRegistry()
            let store1 = PlaybackStore()
            let store2 = PlaybackStore()

            let key1 = registry.register(store1)
            let key2 = registry.register(store2)

            #expect(key1 != key2)
        }

        @Test("store(for:) returns registered store")
        func storeForReturnsRegistered() {
            let registry = PlaybackStoreRegistry()
            let store = PlaybackStore()

            let key = registry.register(store)
            let retrieved = registry.store(for: key)

            #expect(retrieved != nil)
        }

        @Test("store(for:) returns nil for unknown key")
        func storeForReturnsNilForUnknown() {
            let registry = PlaybackStoreRegistry()

            let retrieved = registry.store(for: "unknown-key")

            #expect(retrieved == nil)
        }

        @Test("unregister removes store")
        func unregisterRemovesStore() {
            let registry = PlaybackStoreRegistry()
            let store = PlaybackStore()

            let key = registry.register(store)
            #expect(registry.store(for: key) != nil)

            registry.unregister(key: key)
            #expect(registry.store(for: key) == nil)
        }

        @Test("unregister with unknown key does not crash")
        func unregisterUnknownKey() {
            let registry = PlaybackStoreRegistry()

            registry.unregister(key: "nonexistent")
        }

        @Test("key(for:) generates consistent key")
        func keyForGeneratesConsistentKey() {
            let store = PlaybackStore()

            let key1 = PlaybackStoreRegistry.key(for: store)
            let key2 = PlaybackStoreRegistry.key(for: store)

            #expect(key1 == key2)
        }

        @Test("concurrent register and unregister is thread-safe")
        func concurrentAccess() async {
            let registry = PlaybackStoreRegistry()
            let stores = (0 ..< 10).map { _ in PlaybackStore() }

            await withTaskGroup(of: Void.self) { group in
                for store in stores {
                    group.addTask {
                        let key = registry.register(store)
                        _ = registry.store(for: key)
                        registry.unregister(key: key)
                    }
                }
            }
        }
    }

    // MARK: - Playback Enum Tests

    @Suite("Playback Tests")
    struct PlaybackEnumTests {
        @Test("session creates URLSession with playback configuration")
        func sessionCreatesURLSession() async throws {
            let stubs: [Stub] = [.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Stubbed" })]

            let session = try await Playback.session(
                configuration: PlaybackConfiguration(source: .stubs(stubs))
            )

            #expect(session.configuration.protocolClasses?.contains { $0 == PlaybackURLProtocol.self } == true)
        }

        @Test("session configures protocol classes")
        func sessionConfiguresProtocolClasses() async throws {
            let stubs: [Stub] = [.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Success" })]

            let session = try await Playback.session(
                configuration: PlaybackConfiguration(source: .stubs(stubs))
            )

            #expect(session.configuration.protocolClasses?.first == PlaybackURLProtocol.self)
        }

        @Test("session accepts custom base configuration")
        func sessionAcceptsCustomBaseConfiguration() async throws {
            let stubs: [Stub] = [.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Success" })]
            let baseConfig = URLSessionConfiguration.default
            baseConfig.timeoutIntervalForRequest = 999

            let session = try await Playback.session(
                configuration: PlaybackConfiguration(source: .stubs(stubs)),
                baseConfiguration: baseConfig
            )

            #expect(session.configuration.timeoutIntervalForRequest == 999)
        }

        @Test("clear resets store state")
        func clearResetsStoreState() async throws {
            let store = PlaybackStore()
            let stubs: [Stub] = [.get("https://example.com", 200, ["Content-Type": "text/plain"], { "Success" })]

            try await store.configure(PlaybackConfiguration(source: .stubs(stubs)))
            let entriesBefore = await store.getAvailableEntries()
            #expect(entriesBefore.count == 1)

            await store.clear()

            let entriesAfter = await store.getAvailableEntries()
            #expect(entriesAfter.isEmpty)
        }
    }

    // MARK: - PlaybackURLProtocol Tests

    @Suite("PlaybackURLProtocol Tests")
    struct PlaybackURLProtocolTests {
        @Test("canInit returns true for unhandled requests")
        func canInitForUnhandledRequests() {
            let request = URLRequest(url: URL(string: "https://example.com")!)

            let result = PlaybackURLProtocol.canInit(with: request)

            #expect(result == true)
        }

        @Test("canonicalRequest returns same request")
        func canonicalRequestReturnsSame() {
            let request = URLRequest(url: URL(string: "https://example.com")!)

            let canonical = PlaybackURLProtocol.canonicalRequest(for: request)

            #expect(canonical.url == request.url)
        }

        @Test(
            "streaming delegate forwards task-level challenges and maps every client decision",
            arguments: PlaybackChallengeDecision.allCases
        )
        func streamingDelegateForwardsTaskChallenges(decision: PlaybackChallengeDecision) {
            let credential = URLCredential(user: "user", password: "secret", persistence: .forSession)
            let client = PlaybackChallengeClient { challenge in
                decision.respond(to: challenge, credential: credential)
            }
            let request = URLRequest(url: URL(string: "https://example.com")!)
            let urlProtocol = PlaybackURLProtocol(
                request: request,
                cachedResponse: nil,
                client: client
            )
            let delegate = StreamingDelegate()
            delegate.urlProtocol = urlProtocol

            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let task = session.dataTask(with: request)
            let challenge = makePlaybackChallenge()

            var disposition: URLSession.AuthChallengeDisposition?
            var receivedCredential: URLCredential?
            var completionCount = 0
            delegate.urlSession(session, task: task, didReceive: challenge) {
                completionCount += 1
                disposition = $0
                receivedCredential = $1
            }

            #expect(client.didReceiveChallenge)
            #expect(completionCount == 1)
            #expect(disposition == decision.expectedDisposition)
            if decision == .useCredential {
                #expect(receivedCredential === credential)
            } else {
                #expect(receivedCredential == nil)
            }
        }

        @Test("streaming delegate forwards session-level (connection) challenges to URLProtocol client")
        func streamingDelegateForwardsSessionChallenges() {
            let credential = URLCredential(user: "user", password: "secret", persistence: .forSession)
            let client = PlaybackChallengeClient { challenge in
                challenge.sender?.use(credential, for: challenge)
            }
            let request = URLRequest(url: URL(string: "https://example.com")!)
            let urlProtocol = PlaybackURLProtocol(
                request: request,
                cachedResponse: nil,
                client: client
            )
            let delegate = StreamingDelegate()
            delegate.urlProtocol = urlProtocol

            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let challenge = makePlaybackChallenge()

            var disposition: URLSession.AuthChallengeDisposition?
            var receivedCredential: URLCredential?
            delegate.urlSession(session, didReceive: challenge) {
                disposition = $0
                receivedCredential = $1
            }

            #expect(client.didReceiveChallenge)
            #expect(disposition == .useCredential)
            #expect(receivedCredential === credential)
        }

        @Test("streaming delegate performs default handling when no URLProtocol client is attached")
        func streamingDelegateDefaultsWithoutClient() {
            let delegate = StreamingDelegate()
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let challenge = makePlaybackChallenge()

            var disposition: URLSession.AuthChallengeDisposition?
            delegate.urlSession(session, didReceive: challenge) {
                disposition = $0
                #expect($1 == nil)
            }

            #expect(disposition == .performDefaultHandling)
        }
    }

    // MARK: - Store HandleRequest Tests

    @Suite("PlaybackStore handleRequest Tests")
    struct StoreHandleRequestTests {
        @Test("stub-based store returns correct response")
        func stubBasedStore() async throws {
            let store = PlaybackStore()
            let url = URL(string: "https://api.example.com/data")!
            let stubs: [Stub] = [
                .get(
                    url.absoluteString, 200, ["Content-Type": "application/json"],
                    { "{\"success\":true}" }
                )
            ]

            try await store.configure(PlaybackConfiguration(source: .stubs(stubs)))

            var request = URLRequest(url: url)
            request.httpMethod = "GET"

            let (response, data) = try await store.handleRequest(request)

            #expect(response.statusCode == 200)
            #expect(String(data: data, encoding: .utf8) == "{\"success\":true}")
        }

        @Test("entry-based store returns correct response")
        func entryBasedStore() async throws {
            let store = PlaybackStore()
            let url: URL = URL(string: "https://api.example.com/users")!
            let entry = makeTestEntryFor(url: url, status: 201, body: "Created")

            try await store.configure(PlaybackConfiguration(source: .entries([entry])))

            var request = URLRequest(url: url)
            request.httpMethod = "GET"

            let (response, data) = try await store.handleRequest(request)

            #expect(response.statusCode == 201)
            #expect(String(data: data, encoding: .utf8) == "Created")
        }

        @Test("entries-based store returns correct response (from log entries)")
        func entriesBasedStore_fromLogEntries() async throws {
            let store = PlaybackStore()
            let url = URL(string: "https://api.example.com/status")!
            var log = HAR.create()
            log.entries = [makeTestEntryFor(url: url, status: 204, body: "")]

            try await store.configure(PlaybackConfiguration(source: .entries(log.entries)))

            var request = URLRequest(url: url)
            request.httpMethod = "GET"

            let (response, _) = try await store.handleRequest(request)

            #expect(response.statusCode == 204)
        }

        // URLProtocol.registerClass behavior differs on Linux
        #if !canImport(FoundationNetworking)
            // `.playbackIsolated` is required, not decorative:
            // this test registers a `URLProtocol` globally
            // and performs a real `URLSession.shared` request.
            // Without the lock,
            // a `.replay` test in another suite can register `PlaybackURLProtocol`
            // in between,
            // and `PlaybackURLProtocol.canInit(with:)` accepts every request,
            // so the live request is answered by `PlaybackStore.shared` instead.
            @Test(
                "live mode ignores recorded entries and always hits the network",
                .playbackIsolated
            )
            func liveModeIgnoresEntries() async throws {
                URLProtocol.registerClass(NetworkStubURLProtocol.self)
                defer { URLProtocol.unregisterClass(NetworkStubURLProtocol.self) }

                NetworkStubURLProtocol.response = (status: 204, body: Data())

                let store = PlaybackStore()
                let url = URL(string: "https://network-stub.example/status")!
                let matchingEntry = makeTestEntryFor(url: url, status: 200, body: "fixture")

                try await store.configure(
                    PlaybackConfiguration(
                        source: .entries([matchingEntry]),
                        playbackMode: .live,
                        recordMode: .none
                    )
                )

                var request = URLRequest(url: url)
                request.httpMethod = "GET"

                let (response, _) = try await store.handleRequest(request)
                #expect(response.statusCode == 204)  // from NetworkStubURLProtocol, not fixture
            }
        #endif

        @Test("multiple stubs match by URL")
        func multipleStubsMatchByURL() async throws {
            let store = PlaybackStore()
            let url1 = URL(string: "https://api.example.com/first")!
            let url2 = URL(string: "https://api.example.com/second")!
            let stubs: [Stub] = [
                .get(url1.absoluteString, 200, ["Content-Type": "text/plain"], { "First" }),
                .get(url2.absoluteString, 200, ["Content-Type": "text/plain"], { "Second" }),
            ]

            try await store.configure(PlaybackConfiguration(source: .stubs(stubs)))

            var request1 = URLRequest(url: url1)
            request1.httpMethod = "GET"
            var request2 = URLRequest(url: url2)
            request2.httpMethod = "GET"

            let (_, data1) = try await store.handleRequest(request1)
            let (_, data2) = try await store.handleRequest(request2)

            #expect(String(data: data1, encoding: .utf8) == "First")
            #expect(String(data: data2, encoding: .utf8) == "Second")
        }

        @Test("headers matcher rejects a stub with no expected request headers set")
        func headersMatcherWithoutExpectedHeadersRejectsRequest() async throws {
            let store = PlaybackStore()
            let url = URL(string: "https://api.example.com/reports")!
            let stubs: [Stub] = [.get(url.absoluteString, 200, [:], { "OK" })]

            try await store.configure(
                PlaybackConfiguration(
                    source: .stubs(stubs),
                    matchers: [.method, .url, .headers(["Accept"])]
                )
            )

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("text/csv", forHTTPHeaderField: "Accept")

            // Without `matchingRequestHeaders`,
            // the stub's synthesized candidate request has no headers,
            // so `.headers(["Accept"])` never matches a request that actually sets Accept.
            await #expect(throws: Error.self) {
                try await store.handleRequest(request)
            }
        }

        @Test("headers matcher matches a stub via matchingRequestHeaders")
        func headersMatcherWithMatchingRequestHeaders() async throws {
            let store = PlaybackStore()
            let url = URL(string: "https://api.example.com/reports")!
            let stubs: [Stub] = [
                .get(url.absoluteString, 200, [:], { "OK" })
                    .matchingRequestHeaders(["Accept": "text/csv"])
            ]

            try await store.configure(
                PlaybackConfiguration(
                    source: .stubs(stubs),
                    matchers: [.method, .url, .headers(["Accept"])]
                )
            )

            var matching = URLRequest(url: url)
            matching.httpMethod = "GET"
            matching.setValue("text/csv", forHTTPHeaderField: "Accept")
            let (_, data) = try await store.handleRequest(matching)
            #expect(String(data: data, encoding: .utf8) == "OK")

            var mismatched = URLRequest(url: url)
            mismatched.httpMethod = "GET"
            mismatched.setValue("application/json", forHTTPHeaderField: "Accept")
            await #expect(throws: Error.self) {
                try await store.handleRequest(mismatched)
            }
        }

        @Test("strict mode throws for unmatched requests")
        func strictModeThrowsForUnmatched() async throws {
            let store = PlaybackStore()
            let stubs: [Stub] = [.get("https://expected.com", 200, ["Content-Type": "text/plain"], { "Success" })]

            try await store.configure(
                PlaybackConfiguration(
                    source: .stubs(stubs),
                    playbackMode: .strict,
                    recordMode: .none
                )
            )

            let request = URLRequest(url: URL(string: "https://unexpected.com")!)

            await #expect(throws: ReplayError.self) {
                _ = try await store.handleRequest(request)
            }
        }
    }
}

/// Every decision a `URLProtocolClient` can make through `URLAuthenticationChallengeSender`,
/// paired with the `URLSession` disposition the streaming bridge must produce for it.
enum PlaybackChallengeDecision: CaseIterable {
    case useCredential
    case continueWithoutCredential
    case cancel
    case performDefaultHandling
    case rejectProtectionSpace

    var expectedDisposition: URLSession.AuthChallengeDisposition {
        switch self {
        case .useCredential: return .useCredential
        case .continueWithoutCredential: return .performDefaultHandling
        case .cancel: return .cancelAuthenticationChallenge
        case .performDefaultHandling: return .performDefaultHandling
        case .rejectProtectionSpace: return .rejectProtectionSpace
        }
    }

    func respond(to challenge: URLAuthenticationChallenge, credential: URLCredential) {
        guard let sender = challenge.sender else { return }
        switch self {
        case .useCredential: sender.use(credential, for: challenge)
        case .continueWithoutCredential: sender.continueWithoutCredential(for: challenge)
        case .cancel: sender.cancel(challenge)
        // These two are optional protocol requirements on Darwin
        // but required ones in FoundationNetworking.
        #if canImport(FoundationNetworking)
            case .performDefaultHandling: sender.performDefaultHandling(for: challenge)
            case .rejectProtectionSpace: sender.rejectProtectionSpaceAndContinue(with: challenge)
        #else
            case .performDefaultHandling: sender.performDefaultHandling?(for: challenge)
            case .rejectProtectionSpace: sender.rejectProtectionSpaceAndContinue?(with: challenge)
        #endif
        }
    }
}

private final class PlaybackChallengeClient: NSObject, URLProtocolClient, @unchecked Sendable {
    var didReceiveChallenge = false
    private let respond: (URLAuthenticationChallenge) -> Void

    init(respond: @escaping (URLAuthenticationChallenge) -> Void) {
        self.respond = respond
    }

    func urlProtocol(
        _ protocol: URLProtocol,
        wasRedirectedTo request: URLRequest,
        redirectResponse: URLResponse
    ) {}

    func urlProtocol(_ protocol: URLProtocol, cachedResponseIsValid cachedResponse: CachedURLResponse) {}

    func urlProtocol(
        _ protocol: URLProtocol,
        didReceive response: URLResponse,
        cacheStoragePolicy policy: URLCache.StoragePolicy
    ) {}

    func urlProtocol(_ protocol: URLProtocol, didLoad data: Data) {}

    func urlProtocolDidFinishLoading(_ protocol: URLProtocol) {}

    func urlProtocol(_ protocol: URLProtocol, didFailWithError error: Error) {}

    func urlProtocol(_ protocol: URLProtocol, didReceive challenge: URLAuthenticationChallenge) {
        didReceiveChallenge = true
        respond(challenge)
    }

    func urlProtocol(_ protocol: URLProtocol, didCancel challenge: URLAuthenticationChallenge) {}
}

private final class PlaybackChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}

    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}

    func cancel(_ challenge: URLAuthenticationChallenge) {}

    func performDefaultHandling(for challenge: URLAuthenticationChallenge) {}

    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) {}
}

private func makePlaybackChallenge() -> URLAuthenticationChallenge {
    let protectionSpace = URLProtectionSpace(
        host: "example.com",
        port: 443,
        protocol: "https",
        realm: nil,
        authenticationMethod: NSURLAuthenticationMethodDefault
    )

    return URLAuthenticationChallenge(
        protectionSpace: protectionSpace,
        proposedCredential: nil,
        previousFailureCount: 0,
        failureResponse: nil,
        error: nil,
        sender: PlaybackChallengeSender()
    )
}

// MARK: - Test Helpers

private func makeTestRequest() -> HAR.Request {
    HAR.Request(
        method: "GET",
        url: "https://example.com/api",
        httpVersion: "HTTP/1.1",
        headers: [HAR.Header(name: "Accept", value: "application/json")],
        bodySize: 0
    )
}

private func makeTestResponse() -> HAR.Response {
    let content = HAR.Content(size: 2, mimeType: "text/plain", text: "OK")
    return HAR.Response(
        status: 200,
        statusText: "OK",
        httpVersion: "HTTP/1.1",
        headers: [],
        content: content,
        bodySize: 2
    )
}

private func makeTestEntry() -> HAR.Entry {
    HAR.Entry(
        startedDateTime: Date(),
        time: 100,
        request: makeTestRequest(),
        response: makeTestResponse(),
        timings: HAR.Timings(send: 10, wait: 80, receive: 10)
    )
}

private func makeTestEntryFor(url: URL, status: Int, body: String) -> HAR.Entry {
    let request = HAR.Request(
        method: "GET",
        url: url.absoluteString,
        httpVersion: "HTTP/1.1",
        headers: [],
        bodySize: 0
    )
    let content = HAR.Content(size: body.count, mimeType: "text/plain", text: body)
    let response = HAR.Response(
        status: status,
        statusText: "OK",
        httpVersion: "HTTP/1.1",
        headers: [],
        content: content,
        bodySize: body.count
    )
    return HAR.Entry(
        startedDateTime: Date(),
        time: 100,
        request: request,
        response: response,
        timings: HAR.Timings(send: 10, wait: 80, receive: 10)
    )
}

// MARK: - Request Bodies

// URLSession hands URLProtocol a request whose body is in httpBodyStream on Darwin.
// Playback.session routes through an HTTP header that FoundationNetworking does not pass to
// URLProtocol, so this runs on Darwin only (where the stream behavior lives anyway).
#if !canImport(FoundationNetworking)
    @Test("body matcher sees the body of a URLSession request")
    func bodyMatcherSeesStreamedBody() async throws {
        func entry(body: String, answer: String) throws -> HAR.Entry {
            var request = URLRequest(url: URL(string: "https://example.com/form")!)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain"])!
            return try HAR.Entry(
                request: request, response: response, data: Data(answer.utf8),
                startTime: Date(), duration: 0.01)
        }

        let session = try await Playback.session(
            configuration: PlaybackConfiguration(
                source: .entries([try entry(body: "a=1", answer: "1"), try entry(body: "a=2", answer: "2")]),
                matchers: [.method, .url, .body]
            )
        )

        var request = URLRequest(url: URL(string: "https://example.com/form")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("a=2".utf8)

        let (data, _) = try await session.data(for: request)
        #expect(String(decoding: data, as: UTF8.self) == "2")
    }
    /// The ways `withBodyReadFromStream()` cannot recover a request body in full.
    enum UnreadableBodyStream: CaseIterable, Sendable {
        /// A stream that returns one byte, then fails.
        case failsAfterFirstByte
        /// A stream that someone else opened and read part of.
        case alreadyOpened
        /// A stream that someone else read in full and closed.
        case alreadyClosed

        func makeStream() -> InputStream {
            switch self {
            case .failsAfterFirstByte:
                return FailingInputStream()
            case .alreadyOpened:
                let stream = InputStream(data: Data("AB".utf8))
                stream.open()
                var byte: UInt8 = 0
                _ = stream.read(&byte, maxLength: 1)
                return stream
            case .alreadyClosed:
                let stream = InputStream(data: Data("AB".utf8))
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 2)
                _ = stream.read(&buffer, maxLength: 2)
                stream.close()
                return stream
            }
        }
    }

    @Test(
        "playback fails a request whose body stream cannot be read in full",
        arguments: UnreadableBodyStream.allCases
    )
    func playbackFailsUnreadableBodyStream(_ kind: UnreadableBodyStream) async throws {
        let url = URL(string: "https://example.com/upload")!

        // A custom matcher makes playback read the body, but matches any request,
        // so a request with a lost body would still get a response.
        let (request, unregister) = try await makeStreamedRequest(
            url: url,
            stream: kind.makeStream(),
            configuration: PlaybackConfiguration(
                source: .entries([makeTestEntryFor(url: url, status: 200, body: "ok")]),
                matchers: [.url, .custom({ _, _ in true })]
            )
        )
        defer { unregister() }

        let outcome = await load(request)

        guard case .failed(let error) = outcome else {
            Issue.record("Expected the request to fail, but it finished loading")
            return
        }
        let urlError = try #require(error as? URLError)
        #expect(urlError.code == .requestBodyStreamExhausted)
        if kind == .failsAfterFirstByte {
            let underlying = try #require(urlError.userInfo[NSUnderlyingErrorKey] as? NSError)
            #expect(underlying.domain == FailingInputStream.errorDomain)
        }
    }

    @Test("playback keeps the body stream of a request whose body it does not need")
    func playbackKeepsUnneededBodyStream() async throws {
        let url = URL(string: "https://example.com/upload")!
        let stream = CountingInputStream(byteCount: 16)
        let (request, unregister) = try await makeStreamedRequest(
            url: url,
            stream: stream,
            configuration: PlaybackConfiguration(
                source: .entries([makeTestEntryFor(url: url, status: 200, body: "ok")]),
                matchers: [.url]
            )
        )
        defer { unregister() }

        let outcome = await load(request)

        guard case .finished = outcome else {
            Issue.record("Expected the request to finish, but it failed: \(outcome)")
            return
        }
        #expect(stream.streamStatus == .notOpen)
        #expect(stream.readCount == 0)
    }

    @Test("playback fails a request whose body is over the size limit", arguments: [4, 5])
    func playbackEnforcesBodySizeLimit(_ bodySize: Int) async throws {
        let url = URL(string: "https://example.com/upload")!
        let body = String(repeating: "A", count: bodySize)
        var recordedRequest = URLRequest(url: url)
        recordedRequest.httpMethod = "POST"
        recordedRequest.httpBody = Data(body.utf8)
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        let entry = try HAR.Entry(
            request: recordedRequest, response: response, data: Data("ok".utf8),
            startTime: Date(), duration: 0)

        let (request, unregister) = try await makeStreamedRequest(
            url: url,
            stream: InputStream(data: Data(body.utf8)),
            configuration: PlaybackConfiguration(
                source: .entries([entry]),
                matchers: [.method, .url, .body],
                maximumRequestBodySize: 4
            )
        )
        defer { unregister() }

        let outcome = await load(request)

        switch (bodySize, outcome) {
        case (4, .finished):
            break
        case (5, .failed(let error)):
            let urlError = try #require(error as? URLError)
            #expect(urlError.code == .dataLengthExceedsMaximum)
        default:
            Issue.record("Unexpected outcome for a \(bodySize)-byte body: \(outcome)")
        }
    }

    @Test("playback reads a whole body when the size limit is Int.max")
    func playbackReadsBodyWithMaximumLimit() async throws {
        let url = URL(string: "https://example.com/upload")!
        let body = Data(String(repeating: "A", count: 100_000).utf8)
        var recordedRequest = URLRequest(url: url)
        recordedRequest.httpMethod = "POST"
        recordedRequest.httpBody = body
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        let entry = try HAR.Entry(
            request: recordedRequest, response: response, data: Data("ok".utf8),
            startTime: Date(), duration: 0)

        let (request, unregister) = try await makeStreamedRequest(
            url: url,
            stream: InputStream(data: body),
            configuration: PlaybackConfiguration(
                source: .entries([entry]),
                matchers: [.method, .url, .body],
                maximumRequestBodySize: .max
            )
        )
        defer { unregister() }

        let outcome = await load(request)

        guard case .finished = outcome else {
            Issue.record("Expected the request to finish, but it failed: \(outcome)")
            return
        }
    }

    @Test("stopping a playback load stops reading a slow body stream")
    func stopLoadingStopsSlowBodyRead() async throws {
        let url = URL(string: "https://example.com/upload")!
        // One byte every 5 ms: reading the whole stream takes about 2 seconds.
        let stream = CountingInputStream(byteCount: 400, delay: 0.005)
        let (request, unregister) = try await makeStreamedRequest(
            url: url,
            stream: stream,
            configuration: PlaybackConfiguration(
                source: .entries([makeTestEntryFor(url: url, status: 200, body: "ok")]),
                matchers: [.method, .url, .body]
            )
        )
        defer { unregister() }

        let client = LoadOutcomeClient()
        let urlProtocol = PlaybackURLProtocol(request: request, cachedResponse: nil, client: client)
        urlProtocol.startLoading()
        try await Task.sleep(nanoseconds: 100_000_000)
        urlProtocol.stopLoading()

        // Give the read loop time to see the cancellation, then check that it stopped.
        try await Task.sleep(nanoseconds: 100_000_000)
        let countAfterStop = stream.readCount
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(stream.readCount == countAfterStop)
        #expect(countAfterStop < 400)
        #expect(stream.streamStatus == .closed)
    }

    /// Returns a POST request with a body stream, routed to a store with the configuration.
    ///
    /// Call the returned closure to unregister the store.
    private func makeStreamedRequest(
        url: URL,
        stream: InputStream,
        configuration: PlaybackConfiguration
    ) async throws -> (URLRequest, @Sendable () -> Void) {
        let store = PlaybackStore()
        try await store.configure(configuration)
        let key = PlaybackStoreRegistry.shared.register(store)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: ReplayProtocolContext.headerName)
        request.httpBodyStream = stream
        return (request, { PlaybackStoreRegistry.shared.unregister(key: key) })
    }

    /// Loads the request with a playback URL protocol and returns how the load ended.
    private func load(_ request: URLRequest) async -> LoadOutcome {
        let client = LoadOutcomeClient()
        let urlProtocol = PlaybackURLProtocol(request: request, cachedResponse: nil, client: client)
        let outcome = await withCheckedContinuation { continuation in
            client.continuation = continuation
            urlProtocol.startLoading()
        }
        urlProtocol.stopLoading()
        return outcome
    }

    /// An input stream that returns one byte per read and counts the reads.
    private final class CountingInputStream: InputStream, @unchecked Sendable {
        private let lock = NSLock()
        private let byteCount: Int
        private let delay: TimeInterval
        private var status: Stream.Status = .notOpen
        private var _readCount = 0

        var readCount: Int { lock.withLock { _readCount } }

        init(byteCount: Int, delay: TimeInterval = 0) {
            self.byteCount = byteCount
            self.delay = delay
            super.init(data: Data())
        }

        override func open() { lock.withLock { status = .open } }
        override func close() { lock.withLock { status = .closed } }
        override var streamStatus: Stream.Status { lock.withLock { status } }
        override var hasBytesAvailable: Bool { streamStatus == .open && readCount < byteCount }
        override var streamError: Error? { nil }

        override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            return lock.withLock {
                guard status == .open else { return -1 }
                guard _readCount < byteCount else {
                    status = .atEnd
                    return 0
                }
                _readCount += 1
                buffer[0] = UInt8(ascii: "A")
                return 1
            }
        }
    }

    /// An input stream that returns one byte, then fails.
    private final class FailingInputStream: InputStream {
        static let errorDomain = "ReplayTests.FailingInputStream"

        private var status: Stream.Status = .notOpen
        private var didReadFirstByte = false

        init() {
            super.init(data: Data())
        }

        override func open() { status = .open }
        override func close() { status = .closed }
        override var streamStatus: Stream.Status { status }
        override var hasBytesAvailable: Bool { status == .open }
        override var streamError: Error? {
            status == .error ? NSError(domain: Self.errorDomain, code: 1) : nil
        }

        override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
            guard status == .open else { return -1 }
            if !didReadFirstByte {
                didReadFirstByte = true
                buffer[0] = UInt8(ascii: "A")
                return 1
            }
            status = .error
            return -1
        }
    }

    /// How a URL protocol load ended.
    enum LoadOutcome: Sendable {
        case finished
        case failed(any Error)
    }

    /// A URL protocol client that reports how a load ended.
    private final class LoadOutcomeClient: NSObject, URLProtocolClient, @unchecked Sendable {
        private let lock = NSLock()
        private var _continuation: CheckedContinuation<LoadOutcome, Never>?

        var continuation: CheckedContinuation<LoadOutcome, Never>? {
            get { lock.withLock { _continuation } }
            set { lock.withLock { _continuation = newValue } }
        }

        private func finish(_ outcome: LoadOutcome) {
            let continuation = lock.withLock {
                defer { _continuation = nil }
                return _continuation
            }
            continuation?.resume(returning: outcome)
        }

        func urlProtocol(
            _ protocol: URLProtocol,
            wasRedirectedTo request: URLRequest,
            redirectResponse: URLResponse
        ) {}

        func urlProtocol(_ protocol: URLProtocol, cachedResponseIsValid cachedResponse: CachedURLResponse) {}

        func urlProtocol(
            _ protocol: URLProtocol,
            didReceive response: URLResponse,
            cacheStoragePolicy policy: URLCache.StoragePolicy
        ) {}

        func urlProtocol(_ protocol: URLProtocol, didLoad data: Data) {}

        func urlProtocolDidFinishLoading(_ protocol: URLProtocol) { finish(.finished) }

        func urlProtocol(_ protocol: URLProtocol, didFailWithError error: Error) { finish(.failed(error)) }

        func urlProtocol(_ protocol: URLProtocol, didReceive challenge: URLAuthenticationChallenge) {}

        func urlProtocol(_ protocol: URLProtocol, didCancel challenge: URLAuthenticationChallenge) {}
    }
#endif
