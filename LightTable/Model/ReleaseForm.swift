//
//  ReleaseForm.swift
//  LightTable
//
//  The blank release form (docs/CONTRACT.md sections 2 and 8): a PDF the user chooses once per persona in Settings,
//  copied into the persona's own folder in Application Support like its logo. A publish of a gallery that requires a
//  release stages it as `release-form.pdf`, which goes up with the images (before the manifest and config), for the
//  engine's `release.php?action=download`. LightTable never writes a form's wording: the user supplies the PDF.
//

import Foundation

/// Marks text whose wording the user has still to supply. Never real terms.
enum Placeholder {
    static let marker = "PLACEHOLDER, wording to be supplied by the user"
}

enum ReleaseForm {
    static let fileName = "release-form.pdf"
    /// The engine takes signed releases up to 15 MB; a blank one is held to the same.
    static let maxBytes = 15 * 1024 * 1024

    /// Why `url` can't be used as a blank release form, or nil. Sniffed (`%PDF-`), never judged by its name.
    static func problem(with url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else {
            return "The blank release form is not a file LightTable can read."
        }
        let size = values.fileSize ?? 0
        if size > maxBytes { return "The blank release form is larger than 15 MB." }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "The blank release form can't be opened." }
        defer { try? handle.close() }
        guard (try? handle.read(upToCount: 5)) == Data("%PDF-".utf8) else { return "The blank release form is not a PDF." }
        return nil
    }

    /// Puts `form` in the upload folder when the gallery requires a release, and takes out any staged before when it
    /// doesn't (the server's copy is left; the engine serves it only while a release is required). Throws when the
    /// chosen form can no longer be used.
    static func stage(_ form: URL?, required: Bool, into upload: URL) throws {
        let fm = FileManager.default
        let staged = upload.appending(path: fileName)
        if (try? fm.attributesOfItem(atPath: staged.path)) != nil { try fm.removeItem(at: staged) }
        guard required, let form else { return }
        if let problem = problem(with: form) {
            throw PublishFailure(message: problem + " Choose it again in Settings › Persona. Nothing was uploaded.")
        }
        try fm.copyItem(at: form, to: staged)
    }

    /// The Publish sheet's reminder when a release is required and the persona has no blank form.
    static func warning(for gallery: Gallery, form: URL?) -> String? {
        guard gallery.releaseRequired, form == nil else { return nil }
        return "Visitors will find no blank release form to download. Choose one for this persona in Settings › Persona › Blank release form."
    }
}
