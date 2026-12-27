import FlyingFox
import Foundation

/// Client identity from the Jellyfin/Emby authorization header.
struct AuthInfo {
    var client: String?
    var device: String?
    var deviceId: String?
    var version: String?
    var token: String?

    init(_ req: HTTPRequest) {
        let candidates = [req.headers[HTTPHeader("Authorization")], req.headers[HTTPHeader("X-Emby-Authorization")]]
        for raw in candidates.compactMap({ $0 }) {
            var s = raw.trimmingCharacters(in: .whitespaces)
            for scheme in ["MediaBrowser ", "Emby "] where s.lowercased().hasPrefix(scheme.lowercased()) {
                s = String(s.dropFirst(scheme.count))
            }
            for pair in AuthInfo.split(s) {
                guard let eq = pair.firstIndex(of: "=") else { continue }
                let key = pair[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                var val = pair[pair.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 { val = String(val.dropFirst().dropLast()) }
                val = val.removingPercentEncoding ?? val
                switch key {
                case "client": client = val
                case "device": device = val
                case "deviceid": deviceId = val
                case "version": version = val
                case "token": token = val
                default: break
                }
            }
        }
        token = token ?? req.headers[HTTPHeader("X-Emby-Token")] ?? req.headers[HTTPHeader("X-MediaBrowser-Token")]
        for q in req.query where ["api_key", "apikey"].contains(q.name.lowercased()) && !q.value.isEmpty {
            token = token ?? q.value
        }
        if token?.isEmpty == true { token = nil }
    }

    /// Splits `a="x, y", b="z"` on commas outside quotes.
    static func split(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQuotes = false
        for ch in s {
            if ch == "\"" { inQuotes.toggle() }
            if ch == ",", !inQuotes { out.append(cur); cur = "" } else { cur.append(ch) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}

/// Everything a route handler needs.
struct Ctx {
    let req: HTTPRequest
    let params: [String: String]
    let auth: AuthInfo
    let body: Data
    let server: PocketServer
    let snap: LibrarySnapshot
    private let queryMap: [String: [String]]

    init(req: HTTPRequest, params: [String: String], auth: AuthInfo, body: Data, server: PocketServer, snap: LibrarySnapshot) {
        self.req = req
        self.params = params
        self.auth = auth
        self.body = body
        self.server = server
        self.snap = snap
        var m: [String: [String]] = [:]
        for q in req.query { m[q.name.lowercased(), default: []].append(q.value) }
        queryMap = m
    }

    func p(_ name: String) -> String { params[name] ?? "" }

    func q(_ name: String) -> String? {
        guard let v = queryMap[name.lowercased()]?.first, !v.isEmpty else { return nil }
        return v
    }

    /// Comma-separated or repeated query values.
    func qList(_ name: String) -> [String] {
        (queryMap[name.lowercased()] ?? []).flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty }
    }

    func qInt(_ name: String) -> Int? { q(name).flatMap { Int($0) } }
    func qInt64(_ name: String) -> Int64? { q(name).flatMap { Int64($0) } }
    func qBool(_ name: String) -> Bool? { q(name).map { $0.lowercased() == "true" || $0 == "1" } }

    var json: JSONObject { (JSON.parse(body) as? JSONObject) ?? [:] }

    var remoteAddress: String {
        switch req.remoteAddress {
        case let .ip4(ip, _), let .ip6(ip, _): return ip
        default: return "?"
        }
    }
}

enum Resp {
    static func json(_ value: Any, status: HTTPStatusCode = .ok) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: [.contentType: "application/json; charset=utf-8"], body: JSON.data(value))
    }

    static func text(_ s: String, type: String = "text/plain; charset=utf-8", status: HTTPStatusCode = .ok) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: [.contentType: type], body: Data(s.utf8))
    }

    static var noContent: HTTPResponse { HTTPResponse(statusCode: .noContent) }
    static var notFound: HTTPResponse { text("Not found", status: .notFound) }
    static var unauthorized: HTTPResponse { text("Unauthorized", status: .unauthorized) }
    static func bad(_ msg: String) -> HTTPResponse { text(msg, status: .badRequest) }

    static func itemsResult(_ items: [JSONObject], total: Int? = nil, start: Int = 0) -> HTTPResponse {
        json(["Items": items, "TotalRecordCount": total ?? items.count, "StartIndex": start])
    }

    static var emptyResult: HTTPResponse { itemsResult([]) }

    /// Serves a file with byte-range support (needed for seeking in every player).
    static func file(_ url: URL, req: HTTPRequest, contentType: String? = nil) -> HTTPResponse {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.intValue else { return notFound }
        let type = contentType ?? MimeTypes.forExtension(url.pathExtension)
        var headers: HTTPHeaders = [.contentType: type, .acceptRanges: "bytes"]
        if let m = attrs[.modificationDate] as? Date { headers[.lastModified] = DateFormat.http(m) }
        headers[HTTPHeader("Content-Disposition")] = "inline"

        var range: Range<Int>?
        if let r = req.headers[.range], let parsed = parseRange(r, size: size) {
            guard let pr = parsed else {
                headers[.contentRange] = "bytes */\(size)"
                return HTTPResponse(statusCode: .rangeNotSatisfiable, headers: headers)
            }
            range = pr
        }
        if req.method == .HEAD {
            headers[.contentLength] = String(range?.count ?? size)
            if let r = range { headers[.contentRange] = "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(size)" }
            return HTTPResponse(statusCode: range == nil ? .ok : .partialContent, headers: headers)
        }
        do {
            if let r = range {
                headers[.contentRange] = "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(size)"
                return HTTPResponse(statusCode: .partialContent, headers: headers,
                                    body: try HTTPBodySequence(file: url, range: r, suggestedBufferSize: 256 * 1024))
            }
            return HTTPResponse(statusCode: .ok, headers: headers, body: try HTTPBodySequence(file: url, suggestedBufferSize: 256 * 1024))
        } catch {
            return notFound
        }
    }

    /// nil = no usable Range header (serve whole file); .some(nil) = unsatisfiable.
    static func parseRange(_ header: String, size: Int) -> Range<Int>?? {
        let h = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard h.hasPrefix("bytes=") else { return nil }
        let spec = h.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let n = Int(parts[1]), n > 0 else { return nil }
            return .some(max(0, size - n)..<size)
        }
        guard let start = Int(parts[0]) else { return nil }
        guard start < size else { return .some(nil) }
        let end = parts[1].isEmpty ? size - 1 : min(Int(parts[1]) ?? (size - 1), size - 1)
        guard end >= start else { return nil }
        return .some(start..<(end + 1))
    }
}

/// Case-insensitive path router (Jellyfin clients aren't consistent about casing).
struct Router {
    typealias Handler = (Ctx) async throws -> HTTPResponse

    struct Route {
        let methods: Set<String>
        let segments: [String]
        let requiresAuth: Bool
        /// Also accepts requests without a token from a signed-in device's address.
        let allowsSignedInAddress: Bool
        let handler: Handler
    }

    private(set) var routes: [Route] = []

    /// `path` may list several comma-separated alternatives.
    mutating func add(_ methods: String, _ path: String, auth: Bool = true, orSignedInAddress: Bool = false, _ handler: @escaping Handler) {
        for alt in path.split(separator: ",") {
            let segs = alt.split(separator: "/").map(String.init)
            routes.append(Route(methods: Set(methods.split(separator: ",").map { String($0).uppercased() }), segments: segs, requiresAuth: auth, allowsSignedInAddress: orSignedInAddress, handler: handler))
        }
    }

    func match(method: String, path: String) -> (Route, [String: String])? {
        let parts = path.split(separator: "/").map { String($0) }
        let m = method == "HEAD" ? "GET" : method
        for r in routes where r.segments.count == parts.count && (r.methods.contains(method) || r.methods.contains(m)) {
            var params: [String: String] = [:]
            var ok = true
            for (pat, actual) in zip(r.segments, parts) {
                if let open = pat.firstIndex(of: "{"), pat.hasSuffix("}") {
                    let prefix = String(pat[..<open])
                    let name = String(pat[pat.index(after: open)..<pat.index(before: pat.endIndex)])
                    guard actual.lowercased().hasPrefix(prefix.lowercased()) else { ok = false; break }
                    let v = String(actual.dropFirst(prefix.count))
                    params[name] = v.removingPercentEncoding ?? v
                } else if pat.lowercased() != actual.lowercased() {
                    ok = false
                    break
                }
            }
            if ok { return (r, params) }
        }
        return nil
    }
}
