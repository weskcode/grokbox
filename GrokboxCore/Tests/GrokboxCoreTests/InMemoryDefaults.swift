import Foundation

/// A `UserDefaults` that never touches the disk, for tests that only read and write the taxonomy.
/// A named suite leaves a plist in `~/Library/Preferences` for every test run.
final class InMemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func set(_ value: Any?, forKey defaultName: String) {
        lock.lock(); defer { lock.unlock() }
        values[defaultName] = value
    }

    override func data(forKey defaultName: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return values[defaultName] as? Data
    }

    override func removeObject(forKey defaultName: String) {
        lock.lock(); defer { lock.unlock() }
        values[defaultName] = nil
    }
}
