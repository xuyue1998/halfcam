import Foundation

/// Only the writer queue accesses the encoder. Reuse the encoded bytes of
/// unchanged rolls without introducing another file format or migration.
struct LibraryIndexEncoder {
    private var cache: [UUID: (roll: Roll, data: Data)] = [:]

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    mutating func prewarm(_ rolls: ArraySlice<Roll>) throws {
        let encoder = makeEncoder()
        for roll in rolls where cache[roll.id] == nil {
            cache[roll.id] = (roll, try encoder.encode(roll))
        }
    }

    mutating func encode(_ store: PersistStore) throws -> Data {
        let encoder = makeEncoder()
        var header = store
        header.rolls = []
        let object = try encoder.encode(header)
        // Only splice complete JSONEncoder values into the empty top-level
        // array. Quotes inside string values are escaped, so cannot match.
        guard let marker = object.range(of: Data("\"rolls\":[]".utf8)) else {
            return try encoder.encode(store)
        }
        var hits = 0
        var next: [UUID: (roll: Roll, data: Data)] = [:]
        var result = Data()
        result.reserveCapacity(object.count + cache.values.reduce(0) { $0 + $1.data.count + 1 })
        let split = marker.upperBound - 1
        result.append(object[..<split])
        for (index, roll) in store.rolls.enumerated() {
            if index != 0 { result.append(0x2c) }
            let bytes: Data
            if let existing = cache[roll.id], existing.roll == roll {
                hits += 1
                bytes = existing.data
            } else {
                bytes = try encoder.encode(roll)
            }
            next[roll.id] = (roll, bytes)
            result.append(bytes)
        }
        result.append(object[split...])
        PerformanceTrace.indexCache(hits: hits, encoded: store.rolls.count - hits)
        cache = next
        return result
    }
}

final class LibraryIndexWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "halfcam.index", qos: .userInitiated)
    private var encoder = LibraryIndexEncoder()
    private var previous: Data?
    private var committed: PersistStore?

    // Queue-confined. Yield after each small batch so a real write only
    // waits for the current batch, even on a very large library.
    private var warming: UUID?

    func prewarmForLoad() {
        queue.async {
            guard self.warming == nil, let store = self.committed, !store.rolls.isEmpty else { return }
            let token = UUID()
            self.warming = token
            self.warmBatch(token, from: 0)
        }
    }

    private func warmBatch(_ token: UUID, from start: Int) {
        guard warming == token, let store = committed else { return }
        guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else {
            warming = nil
            return
        }
        let end = min(start + 4, store.rolls.count)
        do {
            try PerformanceTrace.measure("IndexPrewarmBatch") {
                try encoder.prewarm(store.rolls[start..<end])
            }
        } catch {
            warming = nil
            return
        }
        if end < store.rolls.count {
            queue.async { self.warmBatch(token, from: end) }
        } else {
            warming = nil
        }
    }

    func cancelPrewarm() {
        queue.async { self.warming = nil }
    }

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
            self.warming = nil
            self.encoder = LibraryIndexEncoder()
            self.previous = primary
            self.committed = primary == nil ? nil : store
        }
    }

    // A fallback index must never resurrect a roll after we unlink its photos.
    func checkpointDeletion(_ ids: Set<UUID>, backup: URL) throws {
        try queue.sync {
            guard let committed, let previous,
                  ids.isSubset(of: Set(committed.pendingRollRemovals ?? [])),
                  ids.isDisjoint(with: committed.rolls.map(\.id)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try previous.write(to: backup, options: .atomic)
        }
    }

    func trim() {
        queue.async {
            self.warming = nil
            self.encoder = LibraryIndexEncoder()
        }
    }

    func submit(_ store: PersistStore, url: URL, backup: URL) -> Receipt {
        let receipt = Receipt()
        receipt.group.enter()
        let queued = PerformanceTrace.begin("IndexQueueWait")
        queue.async {
            PerformanceTrace.end("IndexQueueWait", queued)
            defer { receipt.group.leave() }
            guard store != self.committed else { return }
            self.warming = nil
            let trace = PerformanceTrace.begin("LibraryPersist")
            defer { PerformanceTrace.end("LibraryPersist", trace) }
            do {
                let data = try PerformanceTrace.measure("IndexEncode") { try self.encoder.encode(store) }
                if data != self.previous {
                    // The backup must always be the last successful primary,
                    // never a failed attempt or a corrupt file loaded on launch.
                    if let previous = self.previous {
                        try? PerformanceTrace.measure("IndexBackupWrite") { try previous.write(to: backup, options: .atomic) }
                    }
                    try PerformanceTrace.measure("IndexPrimaryWrite") { try data.write(to: url, options: .atomic) }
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


// Stage edits against the latest snapshot, including when a previous receipt
// delayed this request. None of these changes are visible before a durable save.
enum LibraryEdit {
    case shot(Roll)
    case load(Roll)
    case submit(UUID, Date)

    mutating func stage(in store: inout PersistStore) -> Bool {
        switch self {
        case .shot(var roll):
            guard let i = store.rolls.firstIndex(where: { $0.id == roll.id }) else { return false }
            roll.stampReturnTicket(alreadyIssued: store.returnTicketIssued == true)
            if roll.returnTicket == true { store.returnTicketIssued = true }
            store.rolls[i] = roll
            self = .shot(roll)
        case .load(let roll):
            guard store.currentRollId == nil, !store.rolls.contains(where: { $0.id == roll.id }) else { return false }
            store.rolls.append(roll)
            store.currentRollId = roll.id
            store.manualSettings?.iso = nil
            if roll.isTutorial { store.guideRollID = roll.id }
            else { store.loadsThisMonth = (store.loadsThisMonth ?? 0) + 1 }
        case .submit(let id, let ready):
            guard let i = store.rolls.firstIndex(where: { $0.id == id && $0.state == .canDevelop }) else { return false }
            store.rolls[i].state = .waiting
            store.rolls[i].developReadyAt = ready
        }
        return true
    }
}
