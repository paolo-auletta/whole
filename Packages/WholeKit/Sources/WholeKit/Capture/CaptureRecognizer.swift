import CoreGraphics
import Foundation
import Synchronization

/// Races document recognition against a short bound. Unstructured OCR is paid for only on fallback. The losing
/// document task is deliberately unstructured: a task group would wait for the cold model compile before returning.
public struct CaptureRecognizer: Sendable {
    private let document: @Sendable () async throws -> CaptureDocument
    private let text: @Sendable () async throws -> String
    private let warmup: CaptureDocumentWarmup
    private let wait: @Sendable () async throws -> Void

    public init(image: CGImage) {
        document = { try await DocumentRecognizer.document(in: image) }
        text = { try await TextRecognizer.cleanText(in: image) }
        warmup = .shared
        wait = { try await Task.sleep(for: CaptureThresholds.documentTimeout) }
    }

    init(
        document: @escaping @Sendable () async throws -> CaptureDocument,
        text: @escaping @Sendable () async throws -> [RecognizedPiece],
        warmup: CaptureDocumentWarmup = CaptureDocumentWarmup(),
        wait: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: CaptureThresholds.documentTimeout)
        }
    ) {
        self.document = document
        self.text = { CapturedText.clean(try await text()) }
        self.wait = wait
        self.warmup = warmup
    }

    @concurrent public func recognize() async throws -> CaptureResult {
        try Task.checkCancellation()
        guard let lease = warmup.acquire() else {
            return try await fallback()
        }
        let race = DocumentRace()
        let document = document
        let warmup = warmup
        // Keep running on timeout and cancellation to warm Vision's system cache. Completion never updates the
        // pasteboard or a later capture's toast; the race accepts exactly one result and releases its continuation.
        Task.detached(priority: .userInitiated) {
            let result = try? await document()
            warmup.release(lease)
            race.finish(result?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? result : nil)
        }
        let wait = wait
        let timeout = Task {
            do {
                try await wait()
                race.finish(nil)
            } catch {}
        }
        defer { timeout.cancel() }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { race.install($0) }
        } onCancel: {
            race.finish(nil)
        }
        try Task.checkCancellation()
        if let result { return CaptureResult(document: result) }
        return try await fallback()
    }
    private func fallback() async throws -> CaptureResult {
        let value = try await text()
        try Task.checkCancellation()
        return CaptureResult(text: value)
    }
}

/// The lock is held only for a state transition, never while resuming a task or doing recognition.
private final class DocumentRace: Sendable {
    private enum State {
        case pending(CheckedContinuation<CaptureDocument?, Never>?)
        case finished(CaptureDocument?)
    }
    private let state = Mutex<State>(.pending(nil))

    func install(_ continuation: CheckedContinuation<CaptureDocument?, Never>) {
        let completed: (Bool, CaptureDocument?) = state.withLock { state in
            switch state {
            case .pending:
                state = .pending(continuation)
                return (false, nil)
            case .finished(let result): return (true, result)
            }
        }
        if completed.0 { continuation.resume(returning: completed.1) }
    }

    func finish(_ result: CaptureDocument?) {
        let continuation = state.withLock { state -> CheckedContinuation<CaptureDocument?, Never>? in
            guard case .pending(let continuation) = state else { return nil }
            state = .finished(result)
            return continuation
        }
        continuation?.resume(returning: result)
    }
}

/// Shared by live captures; tests inject their own instance. A cold compile has one owner even after its capture
/// times out. Later selections use text OCR immediately until that document request finishes.
final class CaptureDocumentWarmup: Sendable {
    static let shared = CaptureDocumentWarmup()
    private struct Owner {
        var id: UUID
        var expires: ContinuousClock.Instant
    }
    private let running = Mutex<Owner?>(nil)
    private let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) { self.now = now }

    var isRunning: Bool { running.withLock { $0.map { $0.expires > now() } ?? false } }

    func acquire() -> UUID? {
        let time = now()
        return running.withLock { running in
            guard running.map({ $0.expires <= time }) ?? true else { return nil }
            let id = UUID()
            running = Owner(id: id, expires: time.advanced(by: CaptureThresholds.warmupLifetime))
            return id
        }
    }

    // An expired request may finish after its successor starts. It must not release that successor's lease.
    func release(_ id: UUID) { running.withLock { if $0?.id == id { $0 = nil } } }
}
