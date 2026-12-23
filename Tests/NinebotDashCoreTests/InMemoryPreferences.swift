import Foundation
@testable import NinebotDashCore

final class InMemoryPreferences: CustomPreferenceStore {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    func data(forKey key: String) -> Data? {
        lock.withLock { values[key] as? Data }
    }

    func string(forKey key: String) -> String? {
        lock.withLock { values[key] as? String }
    }

    func set(_ value: Any?, forKey key: String) {
        lock.withLock { values[key] = value }
    }
}
