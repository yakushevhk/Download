import Foundation

public struct WebsiteCopyOptions: Sendable, Hashable {
    public var maxDepth: Int
    public var maxPages: Int
    public var includeExternalAssets: Bool

    public init(maxDepth: Int = 1, maxPages: Int = 100, includeExternalAssets: Bool = true) {
        self.maxDepth = max(0, maxDepth)
        self.maxPages = max(1, maxPages)
        self.includeExternalAssets = includeExternalAssets
    }
}

public struct WebsiteCopyResult: Sendable, Hashable {
    public var rootDirectory: URL
    public var pages: [URL]
    public var assets: [URL]
    public var errors: [String]

    public init(rootDirectory: URL, pages: [URL], assets: [URL], errors: [String]) {
        self.rootDirectory = rootDirectory
        self.pages = pages
        self.assets = assets
        self.errors = errors
    }
}

public enum WebsiteCopier {
    public static func copy(rootURL: URL, destination: URL, options: WebsiteCopyOptions = WebsiteCopyOptions()) async throws -> WebsiteCopyResult {
        guard let rootHost = rootURL.host?.lowercased(), ["http", "https"].contains(rootURL.scheme?.lowercased() ?? "") else {
            throw DownloadManagerError.invalidURL
        }
        try URLHelpers.ensureDirectory(destination)

        var queue: [(url: URL, depth: Int)] = [(normalize(rootURL), 0)]
        var visited = Set<String>()
        var pages: [URL] = []
        var assets: [URL] = []
        var errors: [String] = []

        while !queue.isEmpty, pages.count < options.maxPages {
            let entry = queue.removeFirst()
            guard visited.insert(entry.url.absoluteString).inserted else { continue }

            do {
                var request = URLRequest(url: entry.url)
                request.setValue(NetworkClientIdentity.defaultUserAgent, forHTTPHeaderField: "User-Agent")
                request.timeoutInterval = 30
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    errors.append("\(entry.url.absoluteString): HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                    continue
                }

                let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
                let isHTML = contentType.lowercased().contains("text/html") || entry.url.pathExtension.isEmpty
                let localURL = localFileURL(for: entry.url, rootHost: rootHost, destination: destination, forceHTML: isHTML)
                try URLHelpers.ensureDirectory(localURL.deletingLastPathComponent())
                try data.write(to: localURL, options: .atomic)
                if isHTML {
                    pages.append(localURL)
                } else {
                    assets.append(localURL)
                }

                guard isHTML, let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { continue }
                for link in extractLinks(from: html) {
                    guard let resolved = URL(string: link, relativeTo: entry.url)?.absoluteURL else { continue }
                    let normalized = normalize(resolved)
                    guard ["http", "https"].contains(normalized.scheme?.lowercased() ?? "") else { continue }
                    let sameHost = normalized.host?.lowercased() == rootHost
                    let looksLikePage = normalized.pathExtension.isEmpty || ["html", "htm", "php", "asp", "aspx"].contains(normalized.pathExtension.lowercased())
                    if sameHost, looksLikePage, entry.depth < options.maxDepth {
                        queue.append((normalized, entry.depth + 1))
                    } else if sameHost || options.includeExternalAssets {
                        if !visited.contains(normalized.absoluteString), assets.count + pages.count < options.maxPages * 20 {
                            queue.append((normalized, entry.depth + 1))
                        }
                    }
                }
            } catch {
                errors.append("\(entry.url.absoluteString): \(error.localizedDescription)")
            }
        }

        return WebsiteCopyResult(rootDirectory: destination, pages: pages, assets: assets, errors: errors)
    }

    public static func extractLinks(from html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?:href|src)\s*=\s*[\"']([^\"']+)[\"']"#, options: .caseInsensitive) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let swiftRange = Range(match.range(at: 1), in: html) else { return nil }
            let value = String(html[swiftRange])
            if value.hasPrefix("javascript:") || value.hasPrefix("mailto:") || value.hasPrefix("data:") || value == "#" {
                return nil
            }
            return value
        }
    }

    private static func normalize(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    static func localFileURL(for url: URL, rootHost: String, destination: URL, forceHTML: Bool) -> URL {
        let rawHost = url.host?.lowercased() ?? rootHost
        let host = URLHelpers.sanitizedFileName(rawHost)
        var path = url.path.isEmpty || url.path == "/" ? "/index" : url.path
        if path.hasSuffix("/") { path += "index" }
        var fileName = path.split(separator: "/")
            .map { URLHelpers.sanitizedFileName(String($0)) }
            .joined(separator: "/")
        if fileName.isEmpty { fileName = "index" }
        let ext = (fileName as NSString).pathExtension
        if ext.isEmpty {
            fileName += forceHTML ? ".html" : ".bin"
        }
        if !url.query.isNilOrEmpty, let query = url.query {
            let suffix = query.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }.reduce(into: "", { $0.append($1) })
            let base = (fileName as NSString).deletingPathExtension
            let pathExt = (fileName as NSString).pathExtension
            fileName = base + "-" + String(suffix.prefix(40)) + (pathExt.isEmpty ? "" : "." + pathExt)
        }
        let hostDirectory = rawHost == rootHost ? destination : destination.appendingPathComponent("external-\(host)", isDirectory: true)
        let candidate = hostDirectory.appendingPathComponent(fileName)
        let rootPath = destination.standardizedFileURL.path
        let candidatePath = candidate.standardizedFileURL.path
        guard candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/") else {
            return destination.appendingPathComponent("blocked-download.bin")
        }
        return candidate
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool {
        self?.isEmpty != false
    }
}
