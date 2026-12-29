import Foundation
import CryptoKit

/// Optional private installs. Discovery does no networking or subprocess work.
struct DesktopInstaller {
    let kind: PluginKind
    var version: String { kind == .cua ? "0.88.0" : "0.3.9" }
    static let nodeVersion = "22.24.0"
    static let packageHash = "RUqiCRTXCxCfdnku7PxanAdVNkc5qrl+zL0hdIZmoP2jCZNBBomLI3e4mzEWZeQkeFFR+uauFbPSJFJ8FNqSaw=="
    #if arch(arm64)
    static let cuaArch = "arm64"
    static let cuaHash = "6411e781dc6ca0f25d23bc390610c2813b2fbd092f3fa565f815a659618caec0"
    static let nodeHash = "3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b"
    #else
    static let cuaArch = "x86_64"
    static let cuaHash = "245880a378b6994fc452dc735bb279d93679fa73d8334d50b2111c15e665a7df"
    static let nodeHash = "c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741"
    #endif

    var root:URL {
        URL.applicationSupportDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.zuoxin.Richer")
            .appendingPathComponent("Plugins/managed-\(kind.rawValue)/\(version)",isDirectory:true)
    }
    var entry:String { kind == .cua ? "CuaDriver.app/Contents/MacOS/cua-driver" : "node_modules/.bin/desktop-commander" }
    var binary:URL { root.appendingPathComponent(entry) }

    static func verify(_ url:URL, hash:String) throws {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var sha = SHA256()
        var strong = SHA512()
        while let bytes = try file.read(upToCount:262144), !bytes.isEmpty {
            try Task.checkCancellation()
            if hash.count == 64 { sha.update(data:bytes) } else { strong.update(data:bytes) }
        }
        let actual = hash.count == 64 ? sha.finalize().map { String(format:"%02x",$0) }.joined() :
            Data(strong.finalize()).base64EncodedString()
        guard hash == actual else { throw TaskIssue("Package verification failed.") }
    }

    private static func download(_ source:String, hash:String, to file:URL) async throws {
        let session = URLSession(configuration:.ephemeral)
        defer { session.invalidateAndCancel() }
        let (tmp, response) = try await session.download(from:URL(string:source)!)
        defer { try? FileManager.default.removeItem(at:tmp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
            throw URLError(.badServerResponse)
        }
        try verify(tmp,hash:hash)
        try FileManager.default.moveItem(at:tmp,to:file)
    }

    private func unpack(_ source:String,hash:String,work:URL,stage:URL) async throws {
        let archive = work.appendingPathComponent("release.tar.gz")
        try await Self.download(source,hash:hash,to:archive)
        try await Self.extract(archive,work:work,stage:stage)
    }

    static func extract(_ archive:URL,work:URL,stage:URL) async throws {
        _ = try await PluginProcess.run(URL(fileURLWithPath:"/usr/bin/tar"),
            ["-xzf",archive.path,"--strip-components","1","-C",stage.path],in:work)
    }

    func resolve() async throws -> URL {
        guard kind.isDesktop else { throw TaskIssue("Unknown installer.") }
        if kind == .cua, let existing = await DesktopPlugin.detect(kind) {
            // Do not implicitly trust an executable discovered on PATH.
            let work = try PluginProcess.directory()
            defer { try? FileManager.default.removeItem(at:work) }
            let executable = existing.resolvingSymlinksInPath()
            let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if app.pathExtension == "app", Bundle(url:app)?.executableURL?.resolvingSymlinksInPath() == executable {
                let publisher = #"anchor apple generic and identifier "com.trycua.driver" and certificate leaf[subject.OU] = "YCK386LBJ7""#
                if (try? await PluginProcess.run(URL(fileURLWithPath:"/usr/bin/codesign"),
                    ["--verify","--strict","-R="+publisher,app.path],in:work)) != nil { return existing }
            }
        } else if kind == .commander, FileManager.default.isExecutableFile(atPath:binary.path) {
            return binary
        }
        try Task.checkCancellation()
        return try await install()
    }

    func install() async throws -> URL {
        let fm = FileManager.default
        guard kind.isDesktop, !fm.fileExists(atPath:root.path) else { throw TaskIssue("Check the existing plugin installation.") }
        let parent = root.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let work = try PluginProcess.directory()
        defer { try? fm.removeItem(at:work); try? fm.removeItem(at:stage) }
        try fm.createDirectory(at:stage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        if kind == .cua {
            let filename = "cua-driver-rs-\(version)-darwin-\(Self.cuaArch)-cli.tar.gz"
            try await unpack("https://github.com/trycua/cua/releases/download/cua-driver-rs-v\(version)/\(filename)",
                             hash:Self.cuaHash,work:work,stage:stage)
            _ = try await PluginProcess.run(URL(fileURLWithPath:"/usr/bin/codesign"),
                ["--verify","--deep","--strict",stage.appendingPathComponent("CuaDriver.app").path],in:work)
        } else {
            let tarball = work.appendingPathComponent("commander.tgz")
            try await Self.download("https://registry.npmjs.org/@wonderwhy-er/desktop-commander/-/desktop-commander-\(version).tgz",
                                    hash:Self.packageHash,to:tarball)
            let filename = "node-v\(Self.nodeVersion)-darwin-\(BrowserPackage.arch).tar.gz"
            try await unpack("https://nodejs.org/dist/v\(Self.nodeVersion)/\(filename)",hash:Self.nodeHash,work:work,stage:stage)
            let node = stage.appendingPathComponent("bin/node")
            let npm = stage.appendingPathComponent("lib/node_modules/npm/bin/npm-cli.js")
            _ = try await PluginProcess.run(node,[npm.path,"install","--prefix",stage.path,
                "--ignore-scripts","--no-audit","--no-fund","--no-save","--no-package-lock",
                "--registry=https://registry.npmjs.org/",tarball.path],in:work,
                env:["HOME":work.path,"npm_config_userconfig":"/dev/null","npm_config_cache":work.appendingPathComponent("cache").path],
                timeout:.seconds(180))
            // npm and headers are unnecessary once the private runtime is provisioned.
            for subpath in ["include","share","bin/npm","bin/npx","bin/corepack","lib/node_modules"] {
                try? fm.removeItem(at:stage.appendingPathComponent(subpath))
            }
        }
        try Task.checkCancellation()
        let program = stage.appendingPathComponent(entry)
        guard program.resolvingSymlinksInPath().path.hasPrefix(stage.resolvingSymlinksInPath().path + "/"),
              fm.isExecutableFile(atPath:program.path) else { throw TaskIssue("Missing plugin executable.") }
        try fm.moveItem(at:stage,to:root)
        return binary
    }
}
