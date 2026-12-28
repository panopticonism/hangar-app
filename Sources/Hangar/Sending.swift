import AppKit
import HangarCore

extension Sent {
    /// Files, text or a picture, from a selection or a copy.
    @MainActor
    init?(_ pb: NSPasteboard, app: String?, paths: Paths) {
        let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
        if let s = Sent(files: files, app: app) { self = s; return }
        if let t = pb.string(forType: .string), let s = Sent(text: t, app: app) { self = s; return }
        guard let image = NSImage(pasteboard: pb)?.tiffRepresentation, let png = NSBitmapImageRep(data: image)?.representation(using: .png, properties: [:]),
              let file = try? Sent.save(png, as: "png", paths), let s = Sent(files: [file], app: app) else { return nil }
        self = s
    }

    /// The picture, if it's one.
    var picture: NSImage? {
        guard isPicture, case .files(let f) = what else { return nil }
        return NSImage(contentsOfFile: f[0])
    }
}
