import Cocoa
import SwiftUI
import Darwin
import ServiceManagement
import CryptoKit

let claudeDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
let projectsDir = claudeDir.appendingPathComponent("projects")
let sessionsDir = claudeDir.appendingPathComponent("sessions")

let updateRepo = "Witrix/claude-overlay"
let updatePublicKey = "fMlBrVMV8y2LBfwMYPm1ChQGfmg6HfFxczQkEWa6e1c="

struct Release {
    let version: String
    let notes: String
    let assets: [String: URL]
}

final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        if request.url?.host != task.originalRequest?.url?.host {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }
}

final class HTTPResult {
    var status = 0
    var data = Data()
}

let updateSession = URLSession(configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)

func httpGet(_ url: URL, accept: String, token: String?) -> HTTPResult {
    var req = URLRequest(url: url, timeoutInterval: 60)
    req.setValue(accept, forHTTPHeaderField: "Accept")
    if let token, url.host == "api.github.com" {
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    let result = HTTPResult()
    let sem = DispatchSemaphore(value: 0)
    updateSession.dataTask(with: req) { data, resp, _ in
        result.status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        result.data = data ?? Data()
        sem.signal()
    }.resume()
    sem.wait()
    return result
}

func shell(_ script: String, _ args: [String]) -> (ok: Bool, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-c", script, "update"] + args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    guard (try? p.run()) != nil else { return (false, "") }
    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    p.waitUntilExit()
    return (p.terminationStatus == 0, output)
}

func gitHubToken() -> String? {
    let fill = shell("xcode-select -p >/dev/null 2>&1 || exit 1\nprintf 'protocol=https\\nhost=github.com\\n\\n' | GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never git credential fill 2>/dev/null", [])
    guard fill.ok else { return nil }
    return fill.output.split(separator: "\n").first { $0.hasPrefix("password=") }.map { String($0.dropFirst(9)) }
}

func isNewer(_ candidate: String, than current: String) -> Bool {
    let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
    let b = current.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0
        let y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return false
}

func validSignature(_ signature: Data, for data: Data) -> Bool {
    let text = String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: updatePublicKey),
          let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
          let sig = Data(base64Encoded: text) else { return false }
    return key.isValidSignature(sig, for: data)
}

func latestRelease() -> (release: Release?, token: String?, error: String) {
    let url = URL(string: "https://api.github.com/repos/\(updateRepo)/releases/latest")!
    var token: String?
    var r = httpGet(url, accept: "application/vnd.github+json", token: nil)
    if [401, 403, 404].contains(r.status), let found = gitHubToken() {
        token = found
        r = httpGet(url, accept: "application/vnd.github+json", token: found)
    }
    guard r.status == 200,
          let o = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any],
          let tag = o["tag_name"] as? String else {
        switch r.status {
        case 0: return (nil, nil, "GitHub est injoignable.")
        case 404: return (nil, nil, "Aucune release trouvée : rien n'est publié, ou le repo est privé et git n'a pas d'identifiants GitHub.")
        default: return (nil, nil, "GitHub a répondu HTTP \(r.status).")
        }
    }
    var assets: [String: URL] = [:]
    for a in o["assets"] as? [[String: Any]] ?? [] {
        if let name = a["name"] as? String, let u = (a["url"] as? String).flatMap({ URL(string: $0) }) {
            assets[name] = u
        }
    }
    let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    return (Release(version: version, notes: o["body"] as? String ?? "", assets: assets), token, "")
}

func installRelease(_ release: Release, token: String?, over bundle: URL) -> String? {
    guard let zipURL = release.assets["ClaudeOverlay.zip"], let sigURL = release.assets["ClaudeOverlay.zip.sig"] else {
        return "La release ne contient pas ClaudeOverlay.zip et sa signature."
    }
    let zip = httpGet(zipURL, accept: "application/octet-stream", token: token)
    let sig = httpGet(sigURL, accept: "application/octet-stream", token: token)
    guard zip.status == 200, sig.status == 200 else {
        return "Téléchargement impossible (HTTP \(zip.status) / \(sig.status))."
    }
    guard validSignature(sig.data, for: zip.data) else {
        return "Signature invalide : mise à jour refusée."
    }
    let fm = FileManager.default
    do {
        let tmp = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        defer { try? fm.removeItem(at: tmp) }
        let zipFile = tmp.appendingPathComponent("ClaudeOverlay.zip")
        try zip.data.write(to: zipFile)
        let unzip = shell("/usr/bin/ditto -x -k \"$1\" \"$2\" 2>&1", [zipFile.path, tmp.path])
        let app = tmp.appendingPathComponent("ClaudeOverlay.app")
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard unzip.ok, fm.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/ClaudeOverlay").path) else {
            return "Archive illisible."
        }
        guard info?["CFBundleShortVersionString"] as? String == release.version else {
            return "L'archive ne correspond pas à la version annoncée."
        }
        _ = try fm.replaceItemAt(bundle, withItemAt: app)
    } catch {
        return error.localizedDescription
    }
    return nil
}

struct AgentRow: Identifiable, Equatable {
    let id: String
    let label: String
    let kind: String
    let activity: String
    let running: Bool
    let updated: Date
}

struct SessionRow: Identifiable, Equatable {
    let id: String
    let name: String
    let project: String
    let status: String
    let title: String
    let activity: String
    let updated: Date
    let tokens5h: Int
    let pid: Int32
    let agents: [AgentRow]
    let cwd: String
}

struct QuotaRow: Identifiable, Equatable, Codable {
    let id: String
    let label: String
    let pct: Double
    let resetsAt: Date?
}

final class Store: ObservableObject {
    @Published var sessions: [SessionRow] = []
    @Published var quotas: [QuotaRow] = []
    @Published var quotaError: String?
    @Published var quotaUpdated: Date?
    @Published var tokens5h = 0
    @Published var tokensToday = 0
    @Published var collapsed = UserDefaults.standard.bool(forKey: "collapsed") {
        didSet { UserDefaults.standard.set(collapsed, forKey: "collapsed") }
    }
    @Published var now = Date()
    var stopSession: ((SessionRow) -> Void)?
}

let isoFrac: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
let isoPlain = ISO8601DateFormatter()

func parseDate(_ s: Any?) -> Date? {
    guard let s = s as? String else { return nil }
    return isoFrac.date(from: s) ?? isoPlain.date(from: s)
}

func num(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

func mtime(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
}

func readTail(_ url: URL, bytes: UInt64) -> [[String: Any]] {
    guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
    defer { try? h.close() }
    let size = (try? h.seekToEnd()) ?? 0
    let start = size > bytes ? size - bytes : 0
    try? h.seek(toOffset: start)
    guard let data = try? h.readToEnd() else { return [] }
    var lines = data.split(separator: 0x0A)
    if start > 0, !lines.isEmpty { lines.removeFirst() }
    return lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
}

func shorten(_ s: String, _ n: Int = 90) -> String {
    let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
    let t = line.trimmingCharacters(in: .whitespaces)
    return t.count > n ? String(t.prefix(n)) + "…" : t
}

func describeTool(_ name: String, _ input: [String: Any]) -> String {
    let file = (input["file_path"] as? String).map { ($0 as NSString).lastPathComponent }
    switch name {
    case "Bash":
        return "⌘ " + shorten((input["description"] as? String) ?? (input["command"] as? String) ?? "Bash")
    case "Read": return "📖 " + (file ?? "Read")
    case "Edit", "MultiEdit": return "✏️ " + (file ?? name)
    case "Write": return "📝 " + (file ?? name)
    case "Grep", "Glob": return "🔍 " + shorten((input["pattern"] as? String) ?? name)
    case "Agent", "Task": return "🤖 " + shorten((input["description"] as? String) ?? "agent")
    case "WebSearch": return "🌐 " + shorten((input["query"] as? String) ?? name)
    case "WebFetch": return "🌐 " + shorten((input["url"] as? String) ?? name)
    case "TodoWrite": return "☑️ todo list"
    case "Skill": return "📚 skill " + ((input["skill"] as? String) ?? "")
    default:
        if name.hasPrefix("mcp__") {
            let parts = name.split(separator: "_", omittingEmptySubsequences: true)
            return "🔌 " + parts.suffix(2).joined(separator: "_")
        }
        return "🛠 " + name
    }
}

func lastActivity(_ entries: [[String: Any]]) -> (String, Date?) {
    for o in entries.reversed() {
        guard (o["type"] as? String) == "assistant",
              let msg = o["message"] as? [String: Any],
              let content = msg["content"] as? [[String: Any]],
              let block = content.last else { continue }
        let date = parseDate(o["timestamp"])
        switch block["type"] as? String {
        case "tool_use":
            return (describeTool(block["name"] as? String ?? "?", block["input"] as? [String: Any] ?? [:]), date)
        case "text":
            return ("💬 " + shorten(block["text"] as? String ?? ""), date)
        case "thinking", "redacted_thinking":
            return ("💭 réfléchit…", date)
        default:
            continue
        }
    }
    return ("", nil)
}

final class Ledger {
    private var offsets: [String: UInt64] = [:]
    private var seen = Set<String>()
    private(set) var events: [(date: Date, tokens: Int, session: String)] = []
    private let usageMarker = Data("\"usage\"".utf8)

    func scan() {
        let cutoff = min(Calendar.current.startOfDay(for: Date()), Date().addingTimeInterval(-5 * 3600))
        guard let en = FileManager.default.enumerator(at: projectsDir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        for case let url as URL in en where url.pathExtension == "jsonl" {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            guard let m = vals?.contentModificationDate, m >= cutoff else { continue }
            let size = UInt64(vals?.fileSize ?? 0)
            var off = offsets[url.path] ?? 0
            if size < off { off = 0 }
            if size == off { continue }
            guard let h = try? FileHandle(forReadingFrom: url) else { continue }
            try? h.seek(toOffset: off)
            let data = (try? h.readToEnd()) ?? Data()
            try? h.close()
            guard let lastNL = data.lastIndex(of: 0x0A) else { continue }
            let chunk = data[data.startIndex...lastNL]
            offsets[url.path] = off + UInt64(chunk.count)
            for line in chunk.split(separator: 0x0A) where line.range(of: usageMarker) != nil {
                guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      (o["type"] as? String) == "assistant",
                      let msg = o["message"] as? [String: Any],
                      let usage = msg["usage"] as? [String: Any],
                      let date = parseDate(o["timestamp"]), date >= cutoff else { continue }
                let key = "\(msg["id"] as? String ?? "")|\(o["requestId"] as? String ?? "")"
                if seen.contains(key) { continue }
                seen.insert(key)
                let tokens = num(usage["input_tokens"]) + num(usage["cache_creation_input_tokens"]) + num(usage["output_tokens"])
                events.append((date, tokens, o["sessionId"] as? String ?? ""))
            }
        }
        events.removeAll { $0.date < cutoff }
    }

    func total(since: Date, session: String? = nil) -> Int {
        events.reduce(0) { acc, e in
            e.date >= since && (session == nil || e.session == session) ? acc + e.tokens : acc
        }
    }
}

final class SessionScanner {
    private var transcriptCache: [String: URL] = [:]
    private var titleCache: [String: String] = [:]

    private func transcript(for sid: String) -> URL? {
        if let u = transcriptCache[sid], FileManager.default.fileExists(atPath: u.path) { return u }
        let dirs = (try? FileManager.default.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: nil)) ?? []
        for d in dirs {
            let u = d.appendingPathComponent("\(sid).jsonl")
            if FileManager.default.fileExists(atPath: u.path) {
                transcriptCache[sid] = u
                return u
            }
        }
        return nil
    }

    private func title(sid: String, url: URL, tail: [[String: Any]]) -> String {
        if let t = tail.reversed().first(where: { ($0["type"] as? String) == "ai-title" })?["aiTitle"] as? String {
            titleCache[sid] = t
            return t
        }
        if let t = titleCache[sid] { return t }
        let all = readTail(url, bytes: 8_000_000)
        let t = all.reversed().first(where: { ($0["type"] as? String) == "ai-title" })?["aiTitle"] as? String ?? ""
        titleCache[sid] = t
        return t
    }

    private func agents(transcript: URL, now: Date) -> [AgentRow] {
        let dir = transcript.deletingPathExtension().appendingPathComponent("subagents")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var rows: [AgentRow] = []
        for meta in files where meta.lastPathComponent.hasSuffix(".meta.json") {
            let base = meta.lastPathComponent.replacingOccurrences(of: ".meta.json", with: "")
            let log = dir.appendingPathComponent(base + ".jsonl")
            let updated = mtime(log)
            let age = now.timeIntervalSince(updated)
            guard age < 600,
                  let data = try? Data(contentsOf: meta),
                  let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let finished = m["finished"] as? Bool
            let running = finished == false || (finished == nil && age < 60)
            guard running || age < 20 else { continue }
            let (act, _) = lastActivity(readTail(log, bytes: 96_000))
            rows.append(AgentRow(id: base,
                                 label: m["description"] as? String ?? base,
                                 kind: m["agentType"] as? String ?? "agent",
                                 activity: running ? act : "✅ terminé",
                                 running: running,
                                 updated: updated))
        }
        return rows.sorted { $0.updated > $1.updated }
    }

    func scan(ledger: Ledger, now: Date) -> [SessionRow] {
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil)) ?? []
        var rows: [SessionRow] = []
        for f in files where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sid = o["sessionId"] as? String else { continue }
            let pid = num(o["pid"])
            guard pid > 0, kill(pid_t(pid), 0) == 0 || errno == EPERM else { continue }
            let cwd = o["cwd"] as? String ?? ""
            var activity = ""
            var updated = Date(timeIntervalSince1970: Double(num(o["updatedAt"])) / 1000)
            var title = ""
            var agentRows: [AgentRow] = []
            if let t = transcript(for: sid) {
                let tail = readTail(t, bytes: 160_000)
                let (act, date) = lastActivity(tail)
                activity = act
                if let date { updated = max(updated, date) }
                title = self.title(sid: sid, url: t, tail: tail)
                agentRows = agents(transcript: t, now: now)
            }
            let status = o["status"] as? String ?? "?"
            if status != "busy" && title.isEmpty && activity.isEmpty && agentRows.isEmpty { continue }
            rows.append(SessionRow(id: "\(pid)-\(sid)",
                                   name: o["name"] as? String ?? (cwd as NSString).lastPathComponent,
                                   project: (cwd as NSString).lastPathComponent,
                                   status: status,
                                   title: title,
                                   activity: activity,
                                   updated: updated,
                                   tokens5h: ledger.total(since: now.addingTimeInterval(-5 * 3600), session: sid),
                                   pid: Int32(pid),
                                   agents: agentRows,
                                   cwd: cwd))
        }
        return rows.sorted {
            if ($0.status == "busy") != ($1.status == "busy") { return $0.status == "busy" }
            return $0.updated > $1.updated
        }
    }
}

func keychain(_ service: String) -> Data {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", service, "-w"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    guard (try? p.run()) != nil else { return Data() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return data
}

struct LinearIssue {
    let id: String
    let title: String
    let branch: String
}

func issueBranch(linearBranch: String, title: String, labels: [String]) -> String {
    let isFix = ([title] + labels).contains { $0.range(of: "\\b(bug|fix|hotfix)", options: [.regularExpression, .caseInsensitive]) != nil }
    return (isFix ? "fix/" : "feat/") + (linearBranch.split(separator: "/").last.map(String.init) ?? linearBranch)
}

let linearService = "claude-overlay-linear"

func fetchLinearIssues(done: @escaping ([LinearIssue]?) -> Void) {
    let key = String(decoding: keychain(linearService), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { return done(nil) }
    var req = URLRequest(url: URL(string: "https://api.linear.app/graphql")!)
    req.httpMethod = "POST"
    req.setValue(key, forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.timeoutInterval = 15
    let query = "{ viewer { assignedIssues(first: 40, orderBy: updatedAt, filter: { state: { type: { in: [\"started\", \"unstarted\"] } } }) { nodes { identifier title branchName labels { nodes { name } } } } } }"
    req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query])
    URLSession.shared.dataTask(with: req) { data, _, _ in
        guard let data,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let nodes = ((o["data"] as? [String: Any])?["viewer"] as? [String: Any])?["assignedIssues"] as? [String: Any],
              let list = nodes["nodes"] as? [[String: Any]] else { return done(nil) }
        done(list.compactMap {
            guard let id = $0["identifier"] as? String else { return nil }
            let title = $0["title"] as? String ?? ""
            let labels = (($0["labels"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            return LinearIssue(id: id, title: title, branch: issueBranch(linearBranch: $0["branchName"] as? String ?? id.lowercased(), title: title, labels: labels))
        })
    }.resume()
}

final class QuotaFetcher {
    private var token: String?

    private func readToken() -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: keychain("Claude Code-credentials")) as? [String: Any],
              let oauth = o["claudeAiOauth"] as? [String: Any] else { return nil }
        return oauth["accessToken"] as? String
    }

    func fetch(retry: Bool = true, done: @escaping ([QuotaRow]?, String?, TimeInterval?) -> Void) {
        if token == nil { token = readToken() }
        guard let token else {
            done(nil, "Token Claude introuvable dans le trousseau", nil)
            return
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("claude-overlay", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 && retry {
                self.token = nil
                self.fetch(retry: false, done: done)
                return
            }
            guard code == 200, let data,
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let retryAfter = ((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init)
                done(nil, code == 429 ? "limite d'appels atteinte" : err?.localizedDescription ?? "HTTP \(code)", retryAfter)
                return
            }
            let labels = ["five_hour": "Session 5 h", "seven_day": "Semaine", "seven_day_opus": "Semaine Opus",
                          "seven_day_sonnet": "Semaine Sonnet", "seven_day_oauth_apps": "Semaine apps"]
            let order = ["five_hour", "seven_day", "seven_day_opus", "seven_day_sonnet", "seven_day_fable"]
            var rows: [QuotaRow] = []
            for (k, v) in o {
                guard let d = v as? [String: Any], let u = d["utilization"] as? NSNumber else { continue }
                rows.append(QuotaRow(id: k, label: labels[k] ?? k.replacingOccurrences(of: "_", with: " "),
                                     pct: u.doubleValue, resetsAt: parseDate(d["resets_at"])))
            }
            for l in o["limits"] as? [[String: Any]] ?? [] {
                guard l["kind"] as? String == "weekly_scoped",
                      let name = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String,
                      let p = (l["percent_precise"] ?? l["percent"]) as? NSNumber else { continue }
                let id = "seven_day_" + name.lowercased()
                if rows.contains(where: { $0.id == id }) { continue }
                rows.append(QuotaRow(id: id, label: "Semaine \(name)", pct: p.doubleValue, resetsAt: parseDate(l["resets_at"])))
            }
            rows.sort { (order.firstIndex(of: $0.id) ?? 99, $0.id) < (order.firstIndex(of: $1.id) ?? 99, $1.id) }
            done(rows, nil, nil)
        }.resume()
    }
}

struct Artifact {
    let url: String
    let title: String
    let date: Date
}

final class ArtifactScanner {
    private var offsets: [String: UInt64] = [:]
    private var byURL: [String: Artifact] = [:]
    private let marker = Data("\"url\":\"https://claude.ai/".utf8)

    func scan() -> [Artifact] {
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        guard let en = FileManager.default.enumerator(at: projectsDir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return [] }
        for case let url as URL in en where url.pathExtension == "jsonl" {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            guard let m = vals?.contentModificationDate, m >= cutoff else { continue }
            let size = UInt64(vals?.fileSize ?? 0)
            var off = offsets[url.path] ?? 0
            if size < off { off = 0 }
            if size == off { continue }
            guard let h = try? FileHandle(forReadingFrom: url) else { continue }
            try? h.seek(toOffset: off)
            let data = (try? h.readToEnd()) ?? Data()
            try? h.close()
            guard let lastNL = data.lastIndex(of: 0x0A) else { continue }
            let chunk = data[data.startIndex...lastNL]
            offsets[url.path] = off + UInt64(chunk.count)
            for line in chunk.split(separator: 0x0A) where line.range(of: marker) != nil {
                guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let r = o["toolUseResult"] as? [String: Any],
                      let link = r["url"] as? String, link.hasPrefix("https://claude.ai/"), link.contains("/artifact/") else { continue }
                let date = parseDate(o["timestamp"]) ?? m
                if let old = byURL[link], old.date > date { continue }
                let file = ((r["path"] as? String ?? link) as NSString).lastPathComponent
                byURL[link] = Artifact(url: link, title: r["title"] as? String ?? byURL[link]?.title ?? file, date: date)
            }
        }
        return Array(byURL.values.sorted { $0.date > $1.date }.prefix(15))
    }
}

func listSkills() -> [(plugin: String, skills: [String])] {
    var roots: [(String, URL)] = [("anthropic-skills", claudeDir.appendingPathComponent("skills"))]
    if let data = try? Data(contentsOf: claudeDir.appendingPathComponent("plugins/installed_plugins.json")),
       let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let plugins = o["plugins"] as? [String: [[String: Any]]] {
        for (key, installs) in plugins {
            guard let path = installs.first?["installPath"] as? String else { continue }
            roots.append((String(key.split(separator: "@").first ?? ""), URL(fileURLWithPath: path).appendingPathComponent("skills")))
        }
    }
    var out: [(plugin: String, skills: [String])] = []
    for (plugin, root) in roots {
        var names = Set<String>()
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
        for case let f as URL in en where f.lastPathComponent == "SKILL.md" {
            if f.path.contains("/deprecated/") || f.path.contains("/in-progress/") { continue }
            names.insert(f.deletingLastPathComponent().lastPathComponent)
        }
        if !names.isEmpty { out.append((plugin, names.sorted())) }
    }
    return out.sorted { $0.plugin < $1.plugin }
}

func recentProjects() -> [String] {
    var seen = Set<String>()
    return readTail(claudeDir.appendingPathComponent("history.jsonl"), bytes: 400_000).reversed()
        .compactMap { $0["project"] as? String }
        .filter { !$0.contains("-worktrees/") && seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0 + "/.git") }
}

func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

func validBranch(_ b: String) -> Bool {
    !b.hasPrefix("-") && b.range(of: "^[A-Za-z0-9._/-]+$", options: .regularExpression) != nil
}

func skillScript(repo: String, skill: String, args: String, branch: String, push: Bool, worktree: Bool) -> String {
    var lines = ["#!/bin/zsh", "cd \(shq(repo)) || exit 1"]
    if !branch.isEmpty && worktree {
        let wt = shq(repo + "-worktrees/" + branch.replacingOccurrences(of: "/", with: "-"))
        lines.append("[ -d \(wt) ] || git worktree add \(wt) \(shq(branch)) 2>/dev/null || git worktree add -b \(shq(branch)) \(wt) || exit 1")
        lines.append("cd \(wt) || exit 1")
    } else if !branch.isEmpty {
        lines.append("git switch \(shq(branch)) 2>/dev/null || git switch -c \(shq(branch)) || exit 1")
    }
    lines.append("claude \(shq(args.isEmpty ? "/\(skill)" : "/\(skill) \(args)"))")
    if push && !branch.isEmpty { lines.append("git push -u origin \(shq(branch))") }
    return lines.joined(separator: "\n") + "\n"
}

func ownerApp(_ pid: pid_t) -> NSRunningApplication? {
    var p = pid
    while p > 1 {
        if let a = NSRunningApplication(processIdentifier: p), a.activationPolicy == .regular { return a }
        var info = proc_bsdinfo()
        guard proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
        p = pid_t(info.pbi_ppid)
    }
    return nil
}

// ponytail: VS Code gets the window of the session's folder, other apps are only brought to front
// (not the exact tab); per-terminal AppleScript by tty if that matters.
func focusSession(_ s: SessionRow) {
    guard let app = ownerApp(s.pid) else { return }
    if let bundle = app.bundleURL, app.bundleIdentifier?.hasPrefix("com.microsoft.VSCode") == true {
        NSWorkspace.shared.open([URL(fileURLWithPath: s.cwd)], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration())
    } else {
        app.activate(options: [.activateAllWindows])
    }
}

func quotaLevel(_ pct: Double) -> Int { pct >= 95 ? 95 : pct >= 80 ? 80 : 0 }

// ponytail: osascript notification (shown under Script Editor, no permission setup);
// UNUserNotificationCenter if it needs its own icon or actions.
func notify(_ title: String, _ text: String) {
    func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "display notification \(q(text)) with title \(q(title)) sound name \"Glass\""]
    try? p.run()
}

func fmtTokens(_ n: Int) -> String {
    if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
    if n >= 1_000 { return String(format: "%.0fk", Double(n) / 1_000) }
    return "\(n)"
}

func fmtAge(_ d: Date, _ now: Date) -> String {
    let s = Int(max(0, now.timeIntervalSince(d)))
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60) min" }
    if s < 48 * 3600 { return "\(s / 3600) h" }
    return "\(s / 86400) j"
}

func fmtReset(_ d: Date?, _ now: Date) -> String {
    guard let d else { return "" }
    let s = Int(max(0, d.timeIntervalSince(now)))
    let h = s / 3600, m = (s % 3600) / 60
    if h >= 24 { return "↻ \(h / 24)j \(h % 24)h" }
    return h > 0 ? "↻ \(h)h\(String(format: "%02d", m))" : "↻ \(m) min"
}

func quotaColor(_ p: Double) -> Color {
    p >= 90 ? .red : p >= 70 ? .orange : .green
}

func statusColor(_ s: String) -> Color {
    switch s {
    case "busy": return .green
    case "idle": return .gray
    default: return .orange
    }
}

func statusLabel(_ s: String) -> String {
    switch s {
    case "busy": return "travaille"
    case "idle": return "en attente"
    default: return s
    }
}

final class DraggableEffectView: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = DraggableEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct PulseDot: View {
    let color: Color
    let pulsing: Bool
    @State private var on = false
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .opacity(pulsing && on ? 0.35 : 1)
            .animation(pulsing ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : .default, value: on)
            .onAppear { on = true }
    }
}

let placeholderQuotas = [QuotaRow(id: "five_hour", label: "Session 5 h", pct: -1, resetsAt: nil),
                         QuotaRow(id: "seven_day", label: "Semaine", pct: -1, resetsAt: nil)]

struct QuotaBar: View {
    let q: QuotaRow
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(q.label).font(.system(size: 11, weight: .medium))
                Spacer()
                Text(q.pct < 0 ? "– %" : "\(Int(q.pct.rounded())) %").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                Text(fmtReset(q.resetsAt, now)).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    if q.pct >= 0 {
                        Capsule().fill(quotaColor(q.pct)).frame(width: g.size.width * min(1, q.pct / 100))
                    }
                }
            }
            .frame(height: 5)
        }
    }
}

struct SessionView: View {
    let s: SessionRow
    let now: Date
    let onStop: (SessionRow) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                PulseDot(color: statusColor(s.status), pulsing: s.status == "busy")
                Text(s.project).font(.system(size: 12, weight: .semibold))
                Text(statusLabel(s.status)).font(.system(size: 10)).foregroundStyle(statusColor(s.status))
                Spacer()
                Text(fmtTokens(s.tokens5h)).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                Text(fmtAge(s.updated, now)).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                Button { onStop(s) } label: {
                    Image(systemName: "stop.circle").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Arrêter cette session")
            }
            if !s.title.isEmpty {
                Text(s.title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            if !s.activity.isEmpty {
                Text(s.activity).font(.system(size: 11)).lineLimit(2)
            }
            ForEach(s.agents) { a in
                HStack(alignment: .top, spacing: 6) {
                    Text("↳").font(.system(size: 11)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            PulseDot(color: a.running ? .blue : .gray, pulsing: a.running)
                            Text(a.label).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            Spacer()
                            Text(a.kind).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if !a.activity.isEmpty {
                            Text(a.activity).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .padding(.leading, 6)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
        .contentShape(Rectangle())
        .onTapGesture { focusSession(s) }
        .help("Cliquer pour afficher la fenêtre de cette session")
    }
}

struct OverlayView: View {
    @ObservedObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PulseDot(color: store.sessions.contains { $0.status == "busy" } ? .green : .gray,
                         pulsing: store.sessions.contains { $0.status == "busy" })
                Text("Claude").font(.system(size: 13, weight: .bold))
                if store.collapsed, let q = store.quotas.first {
                    Text("\(Int(q.pct.rounded())) %").font(.system(size: 11, weight: .semibold)).foregroundStyle(quotaColor(q.pct))
                    Text("· \(store.sessions.filter { $0.status == "busy" }.count) actives").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Text("5h \(fmtTokens(store.tokens5h)) · jour \(fmtTokens(store.tokensToday))")
                    .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                Button { (NSApp.delegate as? AppDelegate)?.showMenu() } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(.plain)
                Button { store.collapsed.toggle() } label: {
                    Image(systemName: store.collapsed ? "chevron.down" : "chevron.up").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.plain)
            }
            if !store.collapsed {
                if let err = store.quotaError {
                    Text(store.quotaUpdated.map { "Quota d'il y a \(fmtAge($0, store.now)) · \(err)" } ?? "Quota indisponible · \(err)")
                        .font(.system(size: 10)).foregroundStyle(.orange)
                }
                ForEach(store.quotas.isEmpty ? placeholderQuotas : store.quotas) { QuotaBar(q: $0, now: store.now) }
                if store.sessions.isEmpty {
                    Text("Aucune session Claude ouverte").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                ForEach(store.sessions) { SessionView(s: $0, now: store.now, onStop: { store.stopSession?($0) }) }
            }
        }
        .padding(12)
        .frame(width: 360, alignment: .leading)
        .background(VisualEffect())
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12)))
    }
}

final class FirstMouseHostingView<C: View>: NSHostingView<C> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let artifactScanner = ArtifactScanner()
    var artifacts: [Artifact] = []
    let artifactsMenu = NSMenu()
    let skillsMenu = NSMenu()
    var linearIssues: [LinearIssue]?
    var quotaLevels: [String: Int]?
    var nextExtras = Date.distantPast

    func notifyQuotas(_ rows: [QuotaRow]) {
        let levels = Dictionary(rows.map { ($0.id, quotaLevel($0.pct)) }, uniquingKeysWith: max)
        if let old = quotaLevels {
            for q in rows where (levels[q.id] ?? 0) > (old[q.id] ?? 0) {
                notify("Quota Claude : \(q.label)", "\(Int(q.pct.rounded())) % utilisés \(fmtReset(q.resetsAt, Date()))")
            }
        }
        quotaLevels = levels
    }
    weak var branchField: NSTextField?

    @objc func linearPicked(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem - 1
        if let issues = linearIssues, issues.indices.contains(i) { branchField?.stringValue = issues[i].branch }
    }
    let store = Store()
    var panel: NSPanel!
    var hosting: FirstMouseHostingView<OverlayView>!
    var statusItem: NSStatusItem!
    let queue = DispatchQueue(label: "claude-overlay.scan")
    let ledger = Ledger()
    let scanner = SessionScanner()
    let quotas = QuotaFetcher()
    var nextQuota = Date.distantPast
    var quotaBackoff: TimeInterval = 0
    let quotaInterval: TimeInterval = 300
    var clickThroughItem: NSMenuItem!
    var updateItem: NSMenuItem!
    var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        hosting = FirstMouseHostingView(rootView: OverlayView(store: store))
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.appearance = NSAppearance(named: .vibrantDark)
        panel.contentView = hosting
        panel.ignoresMouseEvents = UserDefaults.standard.bool(forKey: "clickThrough")
        if !panel.setFrameUsingName("ClaudeOverlay"), let screen = NSScreen.main {
            let v = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: v.maxX - 380, y: v.maxY - 20))
        }
        panel.setFrameAutosaveName("ClaudeOverlay")
        panel.orderFrontRegardless()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Claude overlay")
        let menu = NSMenu()
        menu.addItem(withTitle: "Afficher / masquer", action: #selector(toggleVisible), keyEquivalent: "")
        clickThroughItem = menu.addItem(withTitle: "Clics traversants", action: #selector(toggleClickThrough), keyEquivalent: "")
        clickThroughItem.state = panel.ignoresMouseEvents ? .on : .off
        menu.addItem(withTitle: "Réduire / déplier", action: #selector(toggleCollapsed), keyEquivalent: "")
        menu.addItem(withTitle: "Rafraîchir les quotas", action: #selector(refreshQuota), keyEquivalent: "")
        updateItem = menu.addItem(withTitle: "Vérifier les mises à jour", action: #selector(updateFromGitHub), keyEquivalent: "")
        loginItem = menu.addItem(withTitle: "Lancer au démarrage", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        for (title, sub) in [("Derniers artifacts", artifactsMenu), ("Lancer un skill", skillsMenu)] {
            sub.delegate = self
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = sub
        }
        menu.addItem(withTitle: "Nettoyer les worktrees…", action: #selector(cleanWorktrees), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quitter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        store.stopSession = { [weak self] in self?.confirmStop($0) }
        loadCachedQuotas()
        tick()
        runUpdate(silent: true)
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.tick() }
    }

    func showMenu() {
        statusItem.menu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === artifactsMenu {
            let now = Date()
            for a in artifacts {
                let item = menu.addItem(withTitle: "\(shorten(a.title, 60))  ·  \(fmtAge(a.date, now))", action: #selector(openArtifact(_:)), keyEquivalent: "")
                item.representedObject = a.url
            }
            if artifacts.isEmpty { menu.addItem(withTitle: "Aucun artifact sur 30 jours", action: nil, keyEquivalent: "") }
        } else {
            for group in listSkills() {
                let sub = NSMenu()
                for name in group.skills {
                    let item = sub.addItem(withTitle: name, action: #selector(runSkill(_:)), keyEquivalent: "")
                    item.representedObject = "\(group.plugin):\(name)"
                }
                menu.addItem(withTitle: group.plugin, action: nil, keyEquivalent: "").submenu = sub
            }
        }
    }

    @objc func openArtifact(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? String, let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }

    @objc func runSkill(_ sender: NSMenuItem) {
        guard let skill = sender.representedObject as? String else { return }
        var repos = recentProjects()
        if let last = UserDefaults.standard.string(forKey: "skillRepo"), let i = repos.firstIndex(of: last) {
            repos.insert(repos.remove(at: i), at: 0)
        }
        let popup = NSPopUpButton()
        popup.addItems(withTitles: repos + ["Autre dossier…"])
        let args = NSTextField()
        args.placeholderString = "Arguments (optionnel)"
        let branch = NSTextField()
        branch.placeholderString = "Branche (vide = branche courante)"
        let push = NSButton(checkboxWithTitle: "Pousser la branche quand Claude se termine", target: nil, action: nil)
        let issues = linearIssues ?? []
        let linear = NSPopUpButton()
        linear.addItem(withTitle: linearIssues == nil ? "Linear indisponible (clé « \(linearService) » du trousseau)" : "Aucune tâche Linear")
        linear.addItems(withTitles: issues.map { "\($0.id) — \(shorten($0.title, 50))" })
        linear.target = self
        linear.action = #selector(linearPicked(_:))
        branchField = branch
        let worktree = NSButton(checkboxWithTitle: "Worktree séparé pour la branche (dossier <repo>-worktrees)", target: nil, action: nil)
        worktree.state = .on
        let stack = NSStackView(views: [popup, linear, args, branch, worktree, push])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 175)
        for v in [popup, linear, args, branch] { v.widthAnchor.constraint(equalToConstant: 380).isActive = true }

        let alert = NSAlert()
        alert.messageText = "/\(skill)"
        alert.informativeText = "Ouvre Claude Code dans le Terminal, dans le dossier choisi."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Lancer")
        alert.addButton(withTitle: "Annuler")
        alert.window.initialFirstResponder = args
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        var repo = popup.titleOfSelectedItem ?? ""
        if popup.indexOfSelectedItem == repos.count {
            let open = NSOpenPanel()
            open.canChooseDirectories = true
            open.canChooseFiles = false
            guard open.runModal() == .OK, let u = open.url else { return }
            repo = u.path
        }
        let b = branch.stringValue.trimmingCharacters(in: .whitespaces)
        guard b.isEmpty || validBranch(b) else {
            let err = NSAlert()
            err.messageText = "Nom de branche invalide : \(b)"
            err.runModal()
            return
        }
        UserDefaults.standard.set(repo, forKey: "skillRepo")
        let picked = linear.indexOfSelectedItem - 1
        let allArgs = ((issues.indices.contains(picked) ? [issues[picked].id] : []) + [args.stringValue])
            .filter { !$0.isEmpty }.joined(separator: " ")
        runInTerminal(skillScript(repo: repo, skill: skill, args: allArgs, branch: b, push: push.state == .on, worktree: worktree.state == .on))
    }

    func runInTerminal(_ script: String) {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("claude-overlay-\(UUID().uuidString.prefix(8)).command")
        guard (try? script.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        NSWorkspace.shared.open(file)
    }

    @objc func cleanWorktrees() {
        guard let tool = Bundle.main.path(forResource: "clean-worktrees", ofType: "sh") else { return }
        let repos = Set(recentProjects() + [UserDefaults.standard.string(forKey: "skillRepo")].compactMap { $0 })
        runInTerminal("#!/bin/zsh\nbash \(shq(tool)) \(repos.sorted().map(shq).joined(separator: " "))\n")
    }

    @objc func toggleVisible() {
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }

    @objc func toggleClickThrough() {
        panel.ignoresMouseEvents.toggle()
        UserDefaults.standard.set(panel.ignoresMouseEvents, forKey: "clickThrough")
        clickThroughItem.state = panel.ignoresMouseEvents ? .on : .off
    }

    @objc func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Impossible de changer le lancement au démarrage"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        loginItem.state = service.status == .enabled ? .on : .off
    }

    @objc func toggleCollapsed() {
        store.collapsed.toggle()
        relayout()
    }

    func confirmStop(_ s: SessionRow) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Arrêter la session \(s.project) ?"
        alert.informativeText = [s.title, "Le processus Claude Code (pid \(s.pid)) et ses agents seront arrêtés."]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Arrêter")
        alert.addButton(withTitle: "Annuler")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if kill(s.pid, SIGTERM) != 0 {
            showAlert("Impossible d'arrêter la session", String(cString: strerror(errno)))
        }
        tick()
    }

    @objc func updateFromGitHub() {
        runUpdate(silent: false)
    }

    func runUpdate(silent: Bool) {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        if silent && current == "dev" { return }
        updateItem.title = "Mise à jour…"
        updateItem.action = nil
        let finish = {
            self.updateItem.title = "Vérifier les mises à jour"
            self.updateItem.action = #selector(self.updateFromGitHub)
        }
        DispatchQueue.global().async {
            let latest = latestRelease()
            DispatchQueue.main.async {
                guard let release = latest.release else {
                    finish()
                    if !silent { self.showAlert("Échec de la mise à jour", latest.error) }
                    return
                }
                guard isNewer(release.version, than: current) else {
                    finish()
                    if !silent { self.showAlert("Déjà à jour", "Version \(current).") }
                    return
                }
                guard self.confirmUpdate(release, current: current) else {
                    finish()
                    return
                }
                let bundle = Bundle.main.bundleURL
                DispatchQueue.global().async {
                    let error = installRelease(release, token: latest.token, over: bundle)
                    DispatchQueue.main.async {
                        finish()
                        if let error {
                            self.showAlert("Échec de la mise à jour", error)
                            return
                        }
                        let relaunch = Process()
                        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
                        relaunch.arguments = ["-c", "sleep 1; open \"$0\"", bundle.path]
                        try? relaunch.run()
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    func confirmUpdate(_ release: Release, current: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Version \(release.version) disponible"
        alert.informativeText = "Version actuelle : \(current)\n\n\(String(release.notes.prefix(1500)))\n\nL'app sera téléchargée, vérifiée puis relancée."
        alert.addButton(withTitle: "Mettre à jour")
        alert.addButton(withTitle: "Plus tard")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func showAlert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    @objc func refreshQuota() {
        nextQuota = .distantPast
        tick()
    }

    func applyQuotas(_ rows: [QuotaRow], updated: Date) {
        store.quotas = rows
        store.quotaUpdated = updated
        updateStatusTitle(rows)
        notifyQuotas(rows)
    }

    func loadCachedQuotas() {
        guard let data = UserDefaults.standard.data(forKey: "quotaRows"),
              let rows = try? JSONDecoder().decode([QuotaRow].self, from: data),
              let updated = UserDefaults.standard.object(forKey: "quotaUpdated") as? Date,
              Date().timeIntervalSince(updated) < 6 * 3600 else { return }
        applyQuotas(rows, updated: updated)
        nextQuota = updated.addingTimeInterval(quotaInterval)
    }

    func updateStatusTitle(_ rows: [QuotaRow]) {
        guard let button = statusItem.button else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let title = NSMutableAttributedString()
        for (i, q) in rows.filter({ $0.id == "five_hour" || $0.id == "seven_day" }).enumerated() {
            if i > 0 {
                title.append(NSAttributedString(string: " · ", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            }
            let color: NSColor = q.pct >= 90 ? .systemRed : q.pct >= 70 ? .systemOrange : .labelColor
            title.append(NSAttributedString(string: "\(Int(q.pct.rounded()))%", attributes: [.font: font, .foregroundColor: color]))
        }
        button.attributedTitle = title
        button.imagePosition = title.length > 0 ? .imageLeading : .imageOnly
        button.toolTip = rows.map { "\($0.label) : \(Int($0.pct.rounded())) % \(fmtReset($0.resetsAt, Date()))" }.joined(separator: "\n")
    }

    func relayout() {
        DispatchQueue.main.async {
            let size = self.hosting.fittingSize
            var f = self.panel.frame
            guard abs(f.height - size.height) > 0.5 || abs(f.width - size.width) > 0.5 else { return }
            let top = f.maxY
            f.size = size
            f.origin.y = top - size.height
            self.panel.setFrame(f, display: true)
        }
    }

    func tick() {
        let now = Date()
        if now >= nextExtras {
            nextExtras = now.addingTimeInterval(60)
            queue.async {
                let found = self.artifactScanner.scan()
                DispatchQueue.main.async { self.artifacts = found }
                fetchLinearIssues { issues in DispatchQueue.main.async { self.linearIssues = issues } }
            }
        }
        if now >= nextQuota {
            nextQuota = now.addingTimeInterval(3600)
            queue.async {
                self.quotas.fetch { rows, err, retryAfter in
                    DispatchQueue.main.async {
                        if let rows {
                            self.quotaBackoff = 0
                            self.nextQuota = Date().addingTimeInterval(self.quotaInterval)
                            self.applyQuotas(rows, updated: Date())
                            UserDefaults.standard.set(try? JSONEncoder().encode(rows), forKey: "quotaRows")
                            UserDefaults.standard.set(Date(), forKey: "quotaUpdated")
                        } else {
                            self.quotaBackoff = min(max(self.quotaBackoff * 2, self.quotaInterval), 900)
                            self.nextQuota = Date().addingTimeInterval(max(retryAfter ?? 0, self.quotaBackoff))
                        }
                        self.store.quotaError = err
                        self.relayout()
                    }
                }
            }
        }
        queue.async {
            self.ledger.scan()
            let sessions = self.scanner.scan(ledger: self.ledger, now: now)
            let t5 = self.ledger.total(since: now.addingTimeInterval(-5 * 3600))
            let today = self.ledger.total(since: Calendar.current.startOfDay(for: now))
            DispatchQueue.main.async {
                self.store.now = now
                if self.store.sessions != sessions { self.store.sessions = sessions }
                self.store.tokens5h = t5
                self.store.tokensToday = today
                self.relayout()
            }
        }
    }
}

if CommandLine.arguments.contains("--dump") {
    let ledger = Ledger()
    ledger.scan()
    let now = Date()
    print("tokens 5h:", fmtTokens(ledger.total(since: now.addingTimeInterval(-5 * 3600))),
          "today:", fmtTokens(ledger.total(since: Calendar.current.startOfDay(for: now))))
    for s in SessionScanner().scan(ledger: ledger, now: now) {
        print("[\(s.status)] \(ownerApp(s.pid)?.localizedName ?? "?") · \(s.project) — \(s.title) — \(s.activity) (\(fmtAge(s.updated, now)), \(fmtTokens(s.tokens5h)))")
        for a in s.agents { print("   ↳ \(a.label) [\(a.kind)] \(a.activity)") }
    }
    for a in ArtifactScanner().scan() { print("artifact: \(a.title) (\(fmtAge(a.date, now))) \(a.url)") }
    for g in listSkills() { print("skills \(g.plugin): \(g.skills.joined(separator: ", "))") }
    print("repos:", recentProjects().joined(separator: ", "))
    let sem = DispatchSemaphore(value: 0)
    fetchLinearIssues { issues in
        print("linear:", issues.map { "\($0.count) issues" } ?? "unavailable")
        for i in issues ?? [] { print("   \(i.id) — \(shorten(i.title, 50)) [\(i.branch)]") }
        sem.signal()
    }
    sem.wait()
    precondition(quotaLevel(79.9) == 0 && quotaLevel(80) == 80 && quotaLevel(96) == 95)
    if CommandLine.arguments.contains("--notify") { notify("Quota Claude : test \"x\"", "80 % utilisés"); sleep(1) }
    precondition(issueBranch(linearBranch: "jane/eng-1-add-x", title: "Add x", labels: ["Feature"]) == "feat/eng-1-add-x")
    precondition(issueBranch(linearBranch: "jane/eng-2-crash", title: "Crash", labels: ["Bug"]) == "fix/eng-2-crash")
    precondition(issueBranch(linearBranch: "eng-3-prefix", title: "Fix the prefix", labels: []) == "fix/eng-3-prefix")
    precondition(skillScript(repo: "/r", skill: "s", args: "A-1", branch: "feat/x", push: false, worktree: true)
        == "#!/bin/zsh\ncd '/r' || exit 1\n[ -d '/r-worktrees/feat-x' ] || git worktree add '/r-worktrees/feat-x' 'feat/x' 2>/dev/null || git worktree add -b 'feat/x' '/r-worktrees/feat-x' || exit 1\ncd '/r-worktrees/feat-x' || exit 1\nclaude '/s A-1'\n")
    precondition(shq("a'b") == "'a'\\''b'")
    precondition(isNewer("1.2.0", than: "1.1.9") && isNewer("1.10", than: "1.9.3") && isNewer("0.1", than: "dev"))
    precondition(!isNewer("1.2", than: "1.2.0") && !isNewer("1.1.9", than: "1.2.0"))
    precondition(validBranch("feat/x-1") && !validBranch("-f") && !validBranch("a b") && !validBranch("a;b"))
    precondition(skillScript(repo: "/r", skill: "p:s", args: "", branch: "b", push: true, worktree: false)
        == "#!/bin/zsh\ncd '/r' || exit 1\ngit switch 'b' 2>/dev/null || git switch -c 'b' || exit 1\nclaude '/p:s'\ngit push -u origin 'b'\n")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
