import Foundation
import TarteeshCore

/// A .tarteesh project is a folder that Finder shows as one file:
///   project.json   settings, edits and vector paths
///   source/…       an exact copy of the file that was imported
enum ProjectFile {
    static let ext = "tarteesh"

    private struct Payload: Codable {
        var version = 1
        var recipe: ImportRecipe
        var doc: DocState
        var view: ViewOptions
    }

    static func write(_ url: URL, source: SourceArt, doc: DocState, view: ViewOptions) throws {
        let fm = FileManager.default
        let parent = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: parent) }
        let tmp = parent.appendingPathComponent(url.lastPathComponent)
        let src = tmp.appendingPathComponent("source")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try source.data.write(to: src.appendingPathComponent(source.recipe.fileName))
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try e.encode(Payload(recipe: source.recipe, doc: doc, view: view)).write(to: tmp.appendingPathComponent("project.json"))
        if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: url) }
    }

    static func read(_ url: URL) throws -> (SourceArt, DocState, ViewOptions) {
        let p = try JSONDecoder().decode(Payload.self, from: Data(contentsOf: url.appendingPathComponent("project.json")))
        // Only the plain file name is used, so a damaged project cannot point outside its own folder.
        let name = (p.recipe.fileName as NSString).lastPathComponent
        let data = try Data(contentsOf: url.appendingPathComponent("source").appendingPathComponent(name))
        let pending = try Importer.open(data, name: name, url: URL(fileURLWithPath: "/" + name))
        return (try Importer.load(pending, page: p.recipe.page, renderDPI: p.recipe.renderDPI), p.doc, p.view)
    }
}
