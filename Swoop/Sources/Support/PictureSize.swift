import Foundation
import ImageIO

/// Pixel size of an image file, read from the header without decoding the picture, so a
/// card's height can be decided the moment the file lands — before QuickLook has delivered
/// a thumbnail (added 2026-09-14, for picture-first cards).
///
/// Orientation is honoured: a phone photo stored landscape with an EXIF "rotate 90" tag is a
/// portrait picture to the eye, and the card must be shaped for what the eye sees.
///
/// Results are cached for the life of the process, keyed by path plus the file's modification
/// date and byte size — so a file overwritten in place with a different picture (a screenshot
/// re-saved, an export replaced) gets a fresh read instead of the old shape. Reading a header
/// costs about as much as the stat that builds the key; the cache exists because the size is
/// asked for on every layout pass. The card metrics are computed wherever layout happens, so
/// the cache is guarded by a lock rather than an actor.
enum PictureSize {
    nonisolated(unsafe) private static var cache: [String: CGSize] = [:]
    private static let lock = NSLock()

    /// `nil` when the file is not an image ImageIO can read (SVG, a folder, a broken file).
    static func of(_ url: URL) -> CGSize? {
        let key = cacheKey(url)
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        if let hit { return hit == .zero ? nil : hit }
        let size = read(url) ?? .zero
        lock.lock()
        cache[key] = size
        lock.unlock()
        return size == .zero ? nil : size
    }

    /// A bare `stat(2)`, on purpose. `FileManager.attributesOfItem` builds a whole attribute
    /// dictionary (owner and group names included) and measured 15× slower for these two
    /// values; `URL.resourceValues` is fast but Foundation caches resource values on the URL,
    /// so a file overwritten in place kept reporting its old date and size and the shelf kept
    /// the old shape — the probe's overwrite assertion caught it (2026-09-14).
    private static func cacheKey(_ url: URL) -> String {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return url.path }
        let mtime = st.st_mtimespec
        return "\(url.path)|\(mtime.tv_sec).\(mtime.tv_nsec)|\(st.st_size)"
    }

    /// Debug seam for the probes: forget a file so it is re-read even if unchanged on disk.
    static func forget(_ url: URL) {
        lock.lock(); cache[cacheKey(url)] = nil; lock.unlock()
    }

    private static func read(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        // EXIF orientations 5–8 are the rotated ones: width and height swap.
        let orientation = props[kCGImagePropertyOrientation] as? UInt32 ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
}
