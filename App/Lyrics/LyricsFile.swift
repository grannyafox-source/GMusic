import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Lyrics text that is shared as a real .ttml or .lrc file.
struct LyricsFile: Transferable {
    var text: String
    var name: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in
            let url = URL.temporaryDirectory.appending(path: file.name)
            try file.text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
