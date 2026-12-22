import AppKit
import MarkDownGoCore

/// One Markdown file. Autosave-in-place is on (SPEC Q27/Q28), so the document is the text of record
/// and the editor writes through it on every change; "revert to opened state" restores the snapshot
/// taken when the file was read.
final class Document: NSDocument {
    var text = ""
    private var opened: (text: String, encoding: TextEncoding, hasBOM: Bool)?
    private var encoding: TextEncoding = .utf8

    override class var autosavesInPlace: Bool { true }

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(document: self))
    }

    override func data(ofType typeName: String) throws -> Data {
        // Keep the file's original encoding when the content still fits it; fall back to UTF-8
        // (never lossy) when the user added characters the legacy encoding cannot represent.
        if let data = encoding.encode(text, hasBOM: opened?.hasBOM == true) { return data }
        encoding = .utf8
        return Data(text.utf8)
    }

    override func read(from data: Data, ofType typeName: String) throws {
        let decoded = try TextEncoding.decode(data)
        opened = decoded
        restore(decoded)
    }

    private func restore(_ snapshot: (text: String, encoding: TextEncoding, hasBOM: Bool)) {
        undoManager?.removeAllActions()
        text = snapshot.text
        encoding = snapshot.encoding
        (windowControllers.first as? DocumentWindowController)?.editor.replaceText(text)
    }

    /// The file changed outside the editor (Finder edit, git checkout, sync). With autosave-in-place
    /// the document is rarely dirty, so a silent reload is the right default; a dirty document keeps
    /// its in-memory text (the user's typing wins over a race we cannot merge).
    override func presentedItemDidChange() {
        super.presentedItemDidChange()
        guard let url = fileURL else { return }
        let diskDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        switch FileChangePolicy.resolve(
            currentModificationDate: fileModificationDate,
            diskModificationDate: diskDate,
            hasUnsavedEdits: isDocumentEdited
        ) {
        case .reload:
            guard let data = try? Data(contentsOf: url),
                  (try? read(from: data, ofType: fileType ?? "")) != nil else { return }
            fileModificationDate = diskDate
            updateChangeCount(.changeCleared)
        case .keepLocalEdits, .ignore:
            break
        }
    }

    func editorDidChange(_ newText: String) {
        text = newText
        updateChangeCount(.changeDone)
    }

    @objc func revertToOpenedState(_ sender: Any?) {
        guard let opened else { NSSound.beep(); return }
        restore(opened)
        updateChangeCount(.changeDone)
    }
}
