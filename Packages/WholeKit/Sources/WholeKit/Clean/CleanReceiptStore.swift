import Dispatch
import Foundation

/// Reads receipts for replies: redacted, bounded, and never creating or changing anything. The chokepoint writes them.
public actor CleanReceiptStore {
    private let storage: CleanReceiptStorage
    private let queue = DispatchQueue(label: "dev.whole.clean.receipts", qos: .utility)
    private let maxReplyBytes: Int
    private let now: @Sendable () -> Date

    public init(flavor: Flavor) {
        storage = CleanReceiptStorage(home: userHomeDirectory(), flavor: flavor)
        maxReplyBytes = FrameCodec.maxPayloadBytes
        now = { Date() }
    }

    #if DEBUG
        /// Absent from Release. Tests own everything beneath this fake home.
        init(
            testHome: String?, flavor: Flavor = .release, policy: CleanReceiptRetentionPolicy = .init(),
            maxReplyBytes: Int = FrameCodec.maxPayloadBytes, lockTimeout: Duration = .seconds(2),
            now: @escaping @Sendable () -> Date = { Date() }
        ) {
            storage = CleanReceiptStorage(home: testHome, flavor: flavor, policy: policy, lockTimeout: lockTimeout)
            self.maxReplyBytes = maxReplyBytes
            self.now = now
        }
    #endif

    public func recent(limit: Int = 20) async throws(WholeError) -> CleanReceiptList {
        let (storage, date) = (storage, now())
        let stored = try await read { directory in
            try storage.scan(in: directory).filter { !storage.isExpired($0.startedAt, now: date) }
        }
        let summaries = (stored ?? []).reversed().compactMap(\.summary)
        let shown = summaries.prefix(max(0, limit))
        return .init(
            receipts: Array(shown), omittedReceipts: summaries.count - shown.count,
            corruptIDs: (stored ?? []).filter(\.isCorrupt).map(\.id).sorted())
    }

    public func receipt(_ id: String) async throws(WholeError) -> CleanReceipt {
        let (storage, date) = (storage, now())
        let found = try await read { directory in
            try CleanReceiptStorage.validate(id)
            let document = try storage.read(id, in: directory).document
            guard !storage.isExpired(document.startedAt, now: date) else { throw CleanReceiptStorage.notFound(id) }
            return document.reply
        }
        guard let found else {
            do { try CleanReceiptStorage.validate(id) } catch let error as WholeError { throw error } catch {}
            throw CleanReceiptStorage.notFound(id)
        }
        return try fitted(found)
    }

    private func read<T: Sendable>(_ body: @escaping @Sendable (Int32) throws -> T) async throws(WholeError) -> T? {
        let storage = storage
        let result: Result<T?, WholeError> = await queue.stoppable { _ in
            do throws(WholeError) { return .success(try storage.locked(exclusive: false, body)) } catch {
                return .failure(error)
            }
        }
        return try result.get()
    }

    /// As many of the items as one reply can hold. The totals still cover all of them.
    private func fitted(_ receipt: CleanReceipt) throws(WholeError) -> CleanReceipt {
        func first(_ count: Int) -> CleanReceipt {
            var part = receipt
            part.items = Array(receipt.items.prefix(count))
            part.omittedItems = receipt.items.count - count
            return part
        }
        func fits(_ value: CleanReceipt) -> Bool {
            ((try? WholeJSON.makeEncoder().encode(value).count) ?? .max) <= maxReplyBytes - 1024
        }
        if fits(receipt) { return receipt }
        var (low, high) = (0, receipt.items.count)
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(first(middle)) { low = middle } else { high = middle - 1 }
        }
        guard fits(first(low)) else { throw WholeError(.replyTooLarge, "The receipt is too large for one reply.") }
        return first(low)
    }
}
