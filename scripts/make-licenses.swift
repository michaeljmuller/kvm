// Collect the licenses of the Swift packages into one text file.
// usage: swift make-licenses.swift <checkouts directory> <output file>
//
// Takes every LICENSE and NOTICE file. C code copied into the packages (bcrypt, SHA-1,
// BoringSSL) often has its license only in a comment, so the first copyright comment
// of each C file is added too, each text once.
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-licenses: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else { fail("usage: make-licenses.swift <checkouts> <output>") }
let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let fm = FileManager.default

func text(_ url: URL) -> String? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return String(decoding: data, as: UTF8.self)
}

/// The first comment in the file that contains a copyright line.
func copyrightComment(_ source: String) -> String? {
    var block: [String] = []
    var inBlock = false
    func result() -> String? {
        let joined = block.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.lowercased().contains("copyright") ? joined : nil
    }
    for raw in source.components(separatedBy: .newlines).prefix(400) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if inBlock || line.hasPrefix("/*") {
            inBlock = !line.contains("*/")
            block.append(line.replacingOccurrences(of: "/*", with: "").replacingOccurrences(of: "*/", with: "")
                .replacingOccurrences(of: #"^\s*\*+ ?"#, with: "", options: .regularExpression))
            if !inBlock {
                if let found = result() { return found }
                block = []
            }
        } else if line.hasPrefix("//") {
            block.append(line.replacingOccurrences(of: #"^/+ ?"#, with: "", options: .regularExpression))
        } else {
            if let found = result() { return found }
            block = []
        }
    }
    return result()
}

guard let packages = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    .filter({ $0.hasDirectoryPath && !$0.lastPathComponent.hasPrefix(".") })
    .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }), !packages.isEmpty
else { fail("no packages in \(root.path)") }

let rule = String(repeating: "=", count: 78)
var output = "KVM contains the following third-party software.\n"
for package in packages {
    let sources = package.appendingPathComponent("Sources").path + "/"
    var files: [(String, String)] = []
    var comments: [String] = []
    var seen = Set<String>()
    let all = (fm.enumerator(at: package, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?
        .allObjects as? [URL] ?? []).sorted { $0.path < $1.path }
    for url in all {
        let name = url.lastPathComponent.lowercased()
        let path = url.path
        if ["license", "notice", "copying"].contains(where: { name == $0 || name.hasPrefix($0 + ".") || name.hasPrefix($0 + "-") }) {
            if let t = text(url) { files.append((String(path.dropFirst(package.path.count + 1)), t)) }
        } else if path.hasPrefix(sources), ["c", "h", "cc", "cpp", "s", "inc"].contains(url.pathExtension.lowercased()),
                  let t = text(url), let comment = copyrightComment(t) {
            let key = comment.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if seen.insert(key).inserted { comments.append(comment) }
        }
    }
    guard files.contains(where: { !$0.0.contains("/") && $0.0.lowercased().hasPrefix("license") }) else {
        fail("\(package.lastPathComponent) has no license file")
    }
    output += "\n\(rule)\n\(package.lastPathComponent)\n\(rule)\n"
    for (name, t) in files { output += "\n--- \(name) ---\n\n\(t.trimmingCharacters(in: .newlines))\n" }
    if !comments.isEmpty {
        output += "\n--- Copyright notices in the C code ---\n"
        for c in comments { output += "\n\(c)\n" }
    }
}
do { try output.write(toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8) } catch { fail("\(error)") }
