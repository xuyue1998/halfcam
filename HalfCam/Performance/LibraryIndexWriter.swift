import Foundation

/// Only the writer queue accesses the encoder. Reuse the encoded bytes of
/// unchanged rolls without introducing another file format or migration.
struct LibraryIndexEncoder {
    private var cache: [UUID: (roll: Roll, data: Data)] = [:]

    mutating func encode(_ store: PersistStore) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        var header = store
        header.rolls = []
        let object = try encoder.encode(header)
        // Only splice complete JSONEncoder values into the empty top-level
        // array. Quotes inside string values are escaped, so cannot match.
        guard let marker = object.range(of: Data("\"rolls\":[]".utf8)) else {
            return try encoder.encode(store)
        }
        var next: [UUID: (roll: Roll, data: Data)] = [:]
        var result = Data()
        result.reserveCapacity(object.count + cache.values.reduce(0) { $0 + $1.data.count + 1 })
        let split = marker.upperBound - 1
        result.append(object[..<split])
        for (index, roll) in store.rolls.enumerated() {
            if index != 0 { result.append(0x2c) }
            let bytes: Data
            if let existing = cache[roll.id], existing.roll == roll {
                bytes = existing.data
            } else {
                bytes = try encoder.encode(roll)
            }
            next[roll.id] = (roll, bytes)
            result.append(bytes)
        }
        result.append(object[split...])
        cache = next
        return result
    }
}

final class LibraryIndexWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "halfcam.index", qos: .userInitiated)
    private var encoder = LibraryIndexEncoder()
    private var previous: Data?
    private var committed: PersistStore?

    final class Receipt: @unchecked Sendable {
        fileprivate let group = DispatchGroup()
        fileprivate var failure: Error?

        func wait() -> Error? {
            group.wait()
            return failure
        }

        func whenFinished(_ completion: @escaping @MainActor @Sendable () -> Void) {
            group.notify(queue: .main) { MainActor.assumeIsolated { completion() } }
        }
    }

    func restore(_ store: PersistStore, primary: Data?) {
        queue.async {
            self.previous = primary
            self.committed = primary == nil ? nil : store
        }
    }

    func trim() {
        queue.async { self.encoder = LibraryIndexEncoder() }
    }

    func submit(_ store: PersistStore, url: URL, backup: URL) -> Receipt {
        let receipt = Receipt()
        receipt.group.enter()
        queue.async {
            defer { receipt.group.leave() }
            guard store != self.committed else { return }
            let trace = PerformanceTrace.begin("LibraryPersist")
            defer { PerformanceTrace.end("LibraryPersist", trace) }
            do {
                let data = try self.encoder.encode(store)
                if data != self.previous {
                    // The backup must always be the last successful primary,
                    // never a failed attempt or a corrupt file loaded on launch.
                    try? self.previous?.write(to: backup, options: .atomic)
                    try data.write(to: url, options: .atomic)
                    self.previous = data
                }
                self.committed = store
            } catch {
                receipt.failure = error
            }
        }
        return receipt
    }
}
