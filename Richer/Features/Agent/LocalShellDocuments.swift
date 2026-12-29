import Foundation
import Darwin

/// A path identifies a candidate, never a grant. Only validate syntax before
/// confirmation. Read each approved file once, without reopening it by name.
extension LocalShell {
    struct Documents {
        static let tool = MCPTool(name:"read_documents",
            hint:"Read 1–8 PDF, Office, text or image files with OCR. Use paths relative to the chosen folder or exact absolute paths. Optional pages [first,last].",
            schema:#"{"type":"object","properties":{"paths":{"type":"array","items":{"type":"string"},"minItems":1,"maxItems":8},"pages":{"type":"array","items":{"type":"integer","minimum":1},"minItems":2,"maxItems":2}},"required":["paths"],"additionalProperties":false}"#,
            readOnly:true)

        private let urls:[URL]
        private let pages:ClosedRange<Int>?
        private static let extensions:Set<String> = [
            "pdf","docx","xlsx","pptx","rtf","txt","csv","tsv","md","markdown","html","htm",
            "png","jpg","jpeg","heic","tiff","tif","webp"
        ]

        init(_ args:AgentObject, root:URL = FileManager.default.homeDirectoryForCurrentUser, scoped:Bool = false) throws {
            guard let paths = args["paths"] as? [String], (1...8).contains(paths.count),
                  args.keys.allSatisfy({ $0 == "paths" || $0 == "pages" }) else {
                throw ToolFailure("Provide 1–8 exact document paths.")
            }
            if let raw = args["pages"] {
                guard let pair = raw as? [NSNumber], pair.count == 2,
                      pair.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue == Double($0.intValue) }),
                      pair[0].intValue > 0, pair[1].intValue >= pair[0].intValue else {
                    throw ToolFailure("Use pages [first,last], starting at 1.")
                }
                pages = pair[0].intValue...pair[1].intValue
            } else { pages = nil }
            var seen = Set<String>()
            urls = try paths.map { path in
                let full:String
                if path.hasPrefix("~/") { full = (scoped ? NSHomeDirectory() : root.path) + String(path.dropFirst()) }
                else if scoped && !path.hasPrefix("/") { full = root.path + "/" + (path.hasPrefix("./") ? String(path.dropFirst(2)) : path) }
                else { full = path }
                let relative = full.dropFirst(root.path.count + 1)
                let parts = relative.split(separator:"/",omittingEmptySubsequences:false)
                guard full.hasPrefix(root.path+"/"), full.utf8.count < 2048,
                      full.rangeOfCharacter(from:.controlCharacters) == nil, !full.unicodeScalars.contains(where:{ $0.properties.isBidiControl }),
                      relative.rangeOfCharacter(from:CharacterSet(charactersIn:"*?\\:")) == nil,
                      parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.lowercased() != "library" }),
                      let last = parts.last, Self.extensions.contains((String(last) as NSString).pathExtension.lowercased()),
                      seen.insert(full).inserted else {
                    throw ToolFailure("Use distinct document paths inside the selected folder, excluding hidden files and Library. No wildcards or traversal.")
                }
                return URL(fileURLWithPath:full,isDirectory:false)
            }
        }

        func run() async throws -> String {
            let budget = 24000 / urls.count
            var results = [String]()
            var successes = 0
            for (index,url) in urls.enumerated() {
                try Task.checkCancellation()
                let label = "[\(index + 1)] " + url.lastPathComponent
                do {
                    let item = try await MaterialReader.shared.readLocal(url,pages:pages)
                    guard !item.text.isEmpty else { throw ToolFailure("No text detected.") }
                    successes += 1
                    let range = item.pageInfo.isEmpty ? "" : " [\(item.pageInfo)]"
                    results.append(label + range + "\n" + AgentContext.excerpt(item.text,bytes:budget))
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try Task.checkCancellation()
                    results.append(label + " — unreadable: " + String(error.localizedDescription.prefix(200)))
                }
            }
            if successes == 0 { throw ToolFailure(results.joined(separator:"\n")) }
            return results.joined(separator:"\n\n")
        }
    }
}

extension MaterialReader {
    fileprivate func readLocal(_ url:URL, pages:ClosedRange<Int>?) async throws -> Material {
        try Task.checkCancellation()
        let data:Data = try {
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard fd >= 0 else { throw ToolFailure("Cannot open this local path. Check file access or attach the document.") }
            let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            defer { try? file.close() }
            var info = stat()
            guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { throw ToolFailure("Choose a downloaded regular document without links.") }
            guard info.st_size <= Self.maxBytes else { throw DocumentReader.tooLarge }
            return try file.read(upToCount:Self.maxBytes+1) ?? Data()
        }()
        let item = Material(name:url.lastPathComponent,source:.file(url),range:pages)
        return try await extract(item,data:data,limit:DocumentPages.limit(),previous:nil)
    }
}
