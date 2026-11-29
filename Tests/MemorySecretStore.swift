import Foundation

/// An in-memory `SecretStore` for tests.
final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    /// Times `read()` was called.
    private(set) var reads = 0

    init(_ value: String? = nil) { self.value = value }

    func read() -> String? {
        lock.lock(); defer { lock.unlock() }
        reads += 1
        return value
    }

    func write(_ value: String?) throws {
        lock.lock(); defer { lock.unlock() }
        self.value = (value?.isEmpty ?? true) ? nil : value
    }
}
