//
//  DropboxClient.swift
//  CloudTune
//
//  The two Dropbox API calls CloudTune needs: list a folder, download a file.
//

import Foundation

/// A file or folder in Dropbox.
struct DropboxEntry: Decodable, Identifiable, Equatable {
    enum Kind: String, Decodable { case file, folder, deleted }

    let kind: Kind
    let name: String
    let id: String
    let pathLower: String?
    let pathDisplay: String?
    let size: Int64?

    var isFolder: Bool { kind == .folder }
    var isAudio: Bool { kind == .file && SongLoader.allowedExtensions.contains((name as NSString).pathExtension.lowercased()) }

    enum CodingKeys: String, CodingKey {
        case kind = ".tag", name, id, size
        case pathLower = "path_lower", pathDisplay = "path_display"
    }

    init(kind: Kind, name: String, id: String, pathLower: String?, pathDisplay: String?, size: Int64? = nil) {
        self.kind = kind; self.name = name; self.id = id
        self.pathLower = pathLower; self.pathDisplay = pathDisplay; self.size = size
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .deleted
        name = try c.decode(String.self, forKey: .name)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""   // "deleted" entries have no id
        pathLower = try? c.decode(String.self, forKey: .pathLower)
        pathDisplay = try? c.decode(String.self, forKey: .pathDisplay)
        size = try? c.decode(Int64.self, forKey: .size)
    }
}

struct DropboxClient {
    var tokens: DropboxTokenStore = .shared
    var session: URLSession = .shared

    struct ListPage: Decodable {
        let entries: [DropboxEntry]
        let cursor: String
        let hasMore: Bool
        enum CodingKeys: String, CodingKey { case entries, cursor, hasMore = "has_more" }
    }

    /// Everything directly inside `path` ("" is the Dropbox root), folders first, then by name.
    func listFolder(path: String) async throws -> [DropboxEntry] {
        var page: ListPage = try await rpc("files/list_folder",
                                           body: ["path": path, "recursive": false, "include_deleted": false])
        var entries = page.entries
        while page.hasMore {
            page = try await rpc("files/list_folder/continue", body: ["cursor": page.cursor])
            entries += page.entries
        }
        return entries
            .filter { $0.kind != .deleted }
            .sorted { a, b in
                a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    /// Downloads a file (by Dropbox id) to `destination`, replacing anything there.
    func download(fileID: String, to destination: URL) async throws {
        var req = URLRequest(url: URL(string: "https://content.dropboxapi.com/2/files/download")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(try await tokens.accessToken())", forHTTPHeaderField: "Authorization")
        req.setValue(Self.apiArg(["path": fileID]), forHTTPHeaderField: "Dropbox-API-Arg")
        let (temp, resp) = try await session.download(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = (try? String(contentsOf: temp, encoding: .utf8)) ?? ""
            throw DropboxError.http(status, body)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: temp, to: destination)
    }

    /// A direct link to the file that works without sign-in for 4 hours (for streaming).
    func temporaryLink(fileID: String) async throws -> URL {
        struct Response: Decodable { let link: String }
        let response: Response = try await rpc("files/get_temporary_link", body: ["path": fileID])
        guard let url = URL(string: response.link) else { throw DropboxError.http(0, "bad link") }
        return url
    }

    /// Downloads only the first `bytes` of a file (where most formats keep their tags and cover).
    func downloadStart(fileID: String, bytes: Int) async throws -> Data {
        try await downloadRange(fileID: fileID, range: "bytes=0-\(max(bytes, 1) - 1)")
    }

    /// Downloads a file from byte `offset` to its end.
    func downloadTail(fileID: String, from offset: Int) async throws -> Data {
        try await downloadRange(fileID: fileID, range: "bytes=\(offset)-")
    }

    private func downloadRange(fileID: String, range: String) async throws -> Data {
        var req = URLRequest(url: URL(string: "https://content.dropboxapi.com/2/files/download")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(try await tokens.accessToken())", forHTTPHeaderField: "Authorization")
        req.setValue(Self.apiArg(["path": fileID]), forHTTPHeaderField: "Dropbox-API-Arg")
        req.setValue(range, forHTTPHeaderField: "Range")
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DropboxError.http(status, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    // MARK: - Helpers

    private func rpc<T: Decodable>(_ endpoint: String, body: [String: Any]) async throws -> T {
        var req = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/\(endpoint)")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(try await tokens.accessToken())", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DropboxError.http(status, String(data: data, encoding: .utf8) ?? "")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// The Dropbox-API-Arg header must be ASCII: non-ASCII characters are escaped as \uXXXX
    /// (UTF-16 code units, so emoji become surrogate pairs, as JSON requires).
    static func apiArg(_ value: [String: String]) -> String {
        let json = String(data: (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data(),
                          encoding: .utf8) ?? "{}"
        return json.utf16.map { $0 < 0x80 ? String(UnicodeScalar(UInt8($0))) : String(format: "\\u%04x", $0) }.joined()
    }
}
