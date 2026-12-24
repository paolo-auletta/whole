import ArgumentParser
import Foundation
import WholeKit

enum CleanReceiptIPC {
    static let listMethod = "clean.receipt.list"
    static let showMethod = "clean.receipt.show"

    /// Receipt ids are 8 to 16 lowercase hex digits. Anything else (a path, a plan id) never reaches the app.
    static func validateID(_ id: String) throws {
        let digits = id.utf8
        guard (8...16).contains(digits.count),
            digits.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else {
            throw ValidationError(
                "<receipt-id> must be a receipt id from whole clean receipt (8 to 16 lowercase hex digits).")
        }
    }
}

/// `whole clean receipt [<receipt-id>] [--json]`
struct CleanReceiptCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "receipt",
        abstract: "List recent cleanup receipts, or show one.",
        discussion: """
            Starts Whole in the background if needed. Read-only: it scans, removes and puts back nothing. A receipt
            says what one cleanup run did, dry runs included, and is kept for 90 days within a fixed cap.

            Bytes are estimates, in separate figures that must not be added together. Only deletedBytes was removed
            permanently; what went to the Trash, or stayed where it was, isn't freed space. Items from a protected
            folder such as ~/Downloads have no name or path here, only a fixed label.

            OUTPUT (--json), without an id
              data.receipts[]                  The 20 most recent, newest first; each as data.receipt below
              data.omittedReceipts             Older receipts left out
              data.corruptIDs[]                Receipts that couldn't be read (never shown as empty)

            OUTPUT (--json), with an id
              data.receipt.id, .kind           Receipt id; "clean" or "undo"
              .runID, .planID, .sessionID, .approvalID, .undoes   Ids it belongs to (omitted when none)
              .origin, .command, .dryRun       "app" or "cli"; "safe" or "apply"; true when nothing was touched
              .startedAt, .endedAt             RFC 3339 UTC; endedAt is null while running, or if interrupted
              .totals.counts                   Items by outcome
              .totals.deletedBytes             Removed permanently by this run
              .totals.trashedBytes             Moved to the Trash by this run; never changes later, not free space
              .totals.restoredBytes            Put back by this undo
              .totals.potentialBytes           Left where it was; never freed
              .totals.unknownSizeItems         Items missing from every figure, since their size isn't known
              .totals.freeSpaceChange          Measured on the volume, other activity included; may be negative,
                                               null when unknown or for a dry run
              .restorableItems                 Items that were available to put back when last checked
              data.items[]                     id, rule, label or path, kind, disposal, outcome, reason, recovered,
                                               location, estimatedBytes (null when unknown)
              data.items[].restore             status ("available", "restored", "not-restorable", "unavailable"),
                                               reason, checkedAt
              data.omittedItems                Items left out to fit the reply; the totals still count them

            EXAMPLES
              whole clean receipt
              whole clean receipt 0123456789ab
              whole clean receipt 0123456789ab --json
            """)

    @Argument(help: "A receipt id. Without it, recent receipts are listed.")
    var receiptId: String?

    @OptionGroup var output: OutputOptions

    func validate() throws {
        if let receiptId { try CleanReceiptIPC.validateID(receiptId) }
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let link = AppLink(context: context, flavor: flavor)
        if let receiptId {
            let data = try await link.request(
                CleanReceiptIPC.showMethod, params: .object(["receiptId": .string(receiptId)]))
            return CommandOutput(data: data) { () throws(WholeError) -> String in
                do { return CleanReceiptText.render(try WholeJSON.decode(CleanReceipt.self, from: data)) } catch {
                    throw WholeError(.internal, "Couldn't read the app's clean receipt.")
                }
            }
        }
        let data = try await link.request(CleanReceiptIPC.listMethod, params: .object([:]))
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do { return CleanReceiptText.render(try WholeJSON.decode(CleanReceiptList.self, from: data)) } catch {
                throw WholeError(.internal, "Couldn't read the app's clean receipts.")
            }
        }
    }
}
