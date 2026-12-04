import Foundation

// State shared by the Swift Testing traits.
// It lives here, rather than with the traits,
// so that the traits in `ReplayTesting`
// and the deprecated copies in `Replay`
// serialize against one lock and read one archive root.

/// Where `.playbackIsolated` points archive resolution when a test
/// doesn't say otherwise.
package enum ArchiveRoot: Sendable, Equatable {
    /// A directory chosen by the caller.
    /// Used for playback and recording alike.
    case directory(URL)

    /// A bundle's resource directory.
    /// Used for playback only, after the test's source tree,
    /// because bundles are rebuilt on every build.
    case bundle(URL)
}

/// Default configuration for `ReplayTrait` archive resolution.
package actor ReplayTestDefaults {
    package static let shared = ReplayTestDefaults()

    private var archiveRoot: ArchiveRoot?

    package func getArchiveRoot() -> ArchiveRoot? {
        archiveRoot
    }

    package func setArchiveRoot(_ root: ArchiveRoot?) {
        archiveRoot = root
    }
}

/// Global async lock for tests that use `Playback`.
///
/// This provides mutual exclusion across async test execution to prevent
/// interference between parallel suites that share `PlaybackStore` and
/// `PlaybackURLProtocol` global state.
package actor PlaybackIsolationLock {
    package static let shared = PlaybackIsolationLock()

    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isLocked = false

    private init() {}

    private enum Context {
        @TaskLocal
        static var isHeld: Bool = false
    }

    private func acquire() async {
        if isLocked {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        } else {
            isLocked = true
        }
    }

    private func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            isLocked = false
        }
    }

    package func withLock<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        // Avoid deadlocks when a test already holds the lock (e.g. when
        // `ReplayTrait` is used alongside `PlaybackIsolationTrait`).
        if Context.isHeld {
            return try await operation()
        }

        await acquire()
        do {
            let result = try await Context.$isHeld.withValue(true) {
                try await operation()
            }
            release()
            return result
        } catch {
            release()
            throw error
        }
    }
}
