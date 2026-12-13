import AppKit
import UniformTypeIdentifiers

/// What a non-file drop carried, read by the panel in priority order
/// (file URLs > promises > web URLs > image data > text — a link drag also
/// carries its title as text and must not land twice). Each case carries every
/// pasteboard item of its kind: a multi-bookmark or multi-image drag lands
/// whole, not just its first item.
enum SnippetPayload {
    case text([String])
    case webURL([(url: URL, title: String?)])
    case image([(data: Data, uti: String)])
}

/// Materializing non-file drags — a text selection, a web URL, raw image
/// data — into real files Swoop owns. They land in the same per-drop folders
/// under the Drops root as promised files, so ownership, persistence and
/// the launch sweep all apply unchanged.
@MainActor
enum SnippetDrops {
    /// Text selection → .txt named after its first words, so a
    /// shelf of snippets stays tellable-apart.
    static func materialize(text: String) -> URL? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let directory = PromiseDrops.makeDropDirectory() else { return nil }
        let name = fileName(fromSnippet: text, fallback: "Text") + ".txt"
        let url = directory.appendingPathComponent(name)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            SwoopLog.write("snippet: text materialized \(name) (\(text.count) chars)")
            return url
        } catch {
            SwoopLog.write("snippet: text write FAILED (\(error.localizedDescription))")
            discard(directory)
            return nil
        }
    }

    /// Web URL → .webloc (the Finder-native link file), named by title or host.
    static func materialize(webURL: URL, title: String?) -> URL? {
        guard let directory = PromiseDrops.makeDropDirectory() else { return nil }
        // Whitespace-only titles (some sources pad url-name) must not name the
        // file "Link.webloc" when the host is right there.
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = trimmedTitle.isEmpty ? (webURL.host ?? "Link") : trimmedTitle
        let name = fileName(fromSnippet: base, fallback: "Link") + ".webloc"
        let url = directory.appendingPathComponent(name)
        let plist: [String: String] = ["URL": webURL.absoluteString]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
            SwoopLog.write("snippet: url materialized \(name) -> \(webURL.absoluteString.prefix(80))")
            return url
        } catch {
            SwoopLog.write("snippet: url write FAILED (\(error.localizedDescription))")
            discard(directory)
            return nil
        }
    }

    /// Raw image data → file. PNG/JPEG bytes keep their format; everything else
    /// (TIFF being the pasteboard lingua franca) is transcoded to PNG.
    static func materialize(imageData: Data, uti: String) -> URL? {
        let type = UTType(uti)
        let name: String
        let payload: Data
        if type == .png || type == .jpeg {
            name = "Image." + (type == .png ? "png" : "jpg")
            payload = imageData
        } else {
            // Decode before touching disk — undecodable data must not leave an
            // empty drop folder behind.
            guard let rep = NSBitmapImageRep(data: imageData),
                  let png = rep.representation(using: .png, properties: [:]) else {
                SwoopLog.write("snippet: image decode FAILED (uti=\(uti))")
                return nil
            }
            name = "Image.png"
            payload = png
        }
        guard let directory = PromiseDrops.makeDropDirectory() else { return nil }
        let url = directory.appendingPathComponent(name)
        do {
            try payload.write(to: url, options: .atomic)
            SwoopLog.write("snippet: image materialized \(name) (\(payload.count) bytes)")
            return url
        } catch {
            SwoopLog.write("snippet: image write FAILED (\(error.localizedDescription))")
            discard(directory)
            return nil
        }
    }

    /// A failed materialization must not leave its empty Drops/<uuid>/ folder
    /// for the launch sweep — same contract as the promise path's cleanup.
    private static func discard(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Drag-out counterpart of the .webloc materializer: a link card must leave
    /// with BOTH identities. public.file-url alone makes browsers open the file
    /// and render plist XML (found in hand testing); adding public.url (+url-name,
    /// +plain text) lets browsers open the page and text fields insert the
    /// address, while Finder still lands the double-clickable link file.
    /// Writers for a whole drag session. Dual identity only when EVERY dragged
    /// file is a .webloc: the added url/text flavors advertise pasteboard-wide
    /// (not per item — verified experimentally), so on a mixed stack a
    /// text-first receiver would insert the link text and never land the other
    /// files, while the card still leaves the shelf. Mixed stacks keep the
    /// plain single-identity writers throughout.
    static func dragOutWriters(for urls: [URL]) -> [NSPasteboardWriting] {
        guard urls.allSatisfy({ $0.pathExtension.lowercased() == "webloc" }) else {
            return urls.map { $0 as NSURL }
        }
        // Extension alone is not enough: one item falling back (corrupt plist,
        // dataless, oversized) inside a dual stack re-creates the exact
        // mixed-flavor failure this gate exists to prevent — degrade the
        // whole stack to plain writers unless EVERY item carries the dual
        // identity.
        let writers = urls.map(dragOutWriter(for:))
        guard writers.allSatisfy({ $0 is NSPasteboardItem }) else {
            return urls.map { $0 as NSURL }
        }
        return writers
    }

    static func dragOutWriter(for fileURL: URL) -> NSPasteboardWriting {
        guard let web = weblocTarget(of: fileURL) else { return fileURL as NSURL }
        let item = NSPasteboardItem()
        item.setString(fileURL.absoluteString, forType: .fileURL)
        item.setString(web.absoluteString, forType: .URL)
        item.setString(fileURL.deletingPathExtension().lastPathComponent,
                       forType: NSPasteboard.PasteboardType("public.url-name"))
        item.setString(web.absoluteString, forType: .string)
        return item
    }

    /// The web URL inside a .webloc plist; nil for non-webloc files, unreadable
    /// files (external, no access — caller falls back to the plain file
    /// identity, today's behavior), or malformed plists.
    static func weblocTarget(of fileURL: URL) -> URL? {
        guard fileURL.pathExtension.lowercased() == "webloc" else { return nil }
        // Metadata gate before the content read: this runs inside mouseDragged
        // on the main thread, where reading a dataless iCloud file would
        // synchronously download it (the mid-drag blocking class ShelfBookmark
        // guards with .withoutMounting), and nothing else caps a huge file
        // merely named .webloc. Real weblocs are < 1 KB; anything the gate
        // rejects falls back to the plain file identity, the pre-fix behavior.
        let meta = try? fileURL.resourceValues(
            forKeys: [.fileSizeKey, .ubiquitousItemDownloadingStatusKey])
        guard let size = meta?.fileSize, size > 0, size <= 16_384 else { return nil }
        if let status = meta?.ubiquitousItemDownloadingStatus, status != .current { return nil }
        // The ubiquity key is iCloud-only; SF_DATALESS is the provider-agnostic
        // flag (Dropbox/OneDrive online-only files carry it too, and stat never
        // materializes).
        var st = stat()
        if stat(fileURL.path, &st) == 0, (st.st_flags & UInt32(SF_DATALESS)) != 0 { return nil }
        guard let data = try? Data(contentsOf: fileURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let raw = plist["URL"] as? String,
              let url = URL(string: raw), !url.isFileURL else { return nil }
        return url
    }

    /// First words of the snippet, filesystem-safe, capped — "Meeting notes for
    /// Tuesday…" beats a shelf full of "Text.txt".
    static func fileName(fromSnippet snippet: String, fallback: String) -> String {
        var name = snippet
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)[0]
        name = name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        // A leading dot would make the materialized file invisible in Finder.
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > 40 {
            name = String(name.prefix(40))
        }
        // APFS caps file names at 255 UTF-16 units, and 40 Characters of
        // ZWJ-combined emoji can blow way past that (write fails, drop snaps
        // back). Trim whole Characters until the name fits with room to spare.
        while name.utf16.count > 80 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? fallback : name
    }
}
