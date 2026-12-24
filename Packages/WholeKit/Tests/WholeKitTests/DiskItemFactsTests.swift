import Foundation
import Testing

@testable import WholeKit

struct DiskItemFactsTests {
    @Test func kindComesFromTheName() {
        #expect(DiskItemFacts.kind(name: "Photos", isFolder: true) == "Folder")
        #expect(DiskItemFacts.kind(name: "com.apple.Safari", isFolder: true) == "Folder")
        #expect(DiskItemFacts.kind(name: "README", isFolder: false) == "File")
        #expect(DiskItemFacts.kind(name: "x.notatype", isFolder: false) == "File")
        #expect(DiskItemFacts.kind(name: "a.zip", isFolder: false) != "File")
        #expect(DiskItemFacts.kind(name: "Safari.app", isFolder: true) != "Folder")
    }

    @Test func modifiedIsTheFilesOwnDate() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "facts-\(UUID().uuidString)")
        let link = file.appendingPathExtension("link")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try Data("x".utf8).write(to: file)
        defer { for url in [file, link] { try? FileManager.default.removeItem(at: url) } }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(await DiskItemFacts.modified(file.path) == date)
        #expect(await DiskItemFacts.modified(link.path) != date)
        #expect(await DiskItemFacts.modified(file.path + "-gone") == nil)
    }
}
