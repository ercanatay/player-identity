import Foundation

// MARK: - §93.5 Discord webhook

/// `https://(discord.com|discordapp.com|ptb.discord.com|canary.discord.com)/api/webhooks/<id>/<token>`.
struct DiscordWebhookURL: Sendable, Equatable {
    enum Problem: Error, Sendable, Equatable { case notAWebhook }

    static let hosts: Set<String> = ["discord.com", "discordapp.com", "ptb.discord.com", "canary.discord.com"]

    let url: URL
    let id: String
    let token: String

    static func parse(_ text: String) -> Result<DiscordWebhookURL, Problem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed), components.scheme == "https",
              let host = components.host?.lowercased(), hosts.contains(host),
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil, let url = components.url else { return .failure(.notAWebhook) }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0].isEmpty, parts[1] == "api", parts[2] == "webhooks",
              !parts[3].isEmpty, parts[3].allSatisfy({ $0.isASCII && $0.isNumber }),
              !parts[4].isEmpty, parts[4].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            return .failure(.notAWebhook)
        }
        return .success(DiscordWebhookURL(url: url, id: parts[3], token: parts[4]))
    }

    /// For diagnostics and logs: the token never shows.
    var masked: String { "https://discord.com/api/webhooks/\(id)/••••" }
}

struct WebhookAttachment: Sendable, Equatable {
    var name: String
    var data: Data
}

struct WebhookRequest: Sendable, Equatable {
    var url: URL
    var content: String
    var attachment: WebhookAttachment?
}

struct WebhookResponse: Sendable, Equatable {
    var statusCode: Int
    /// HTTP 429: seconds Discord asks to wait.
    var retryAfter: TimeInterval?
    /// The request did not complete (no network, timeout); never contains the URL.
    var failure: String?
}

/// The one place a webhook request leaves the app. Tests inject a counting fake; nothing calls it except a user's Send.
protocol WebhookSending: Sendable {
    func send(_ request: WebhookRequest) async -> WebhookResponse
}

/// The default when nothing is injected: nothing leaves the process.
struct UnavailableWebhookSender: WebhookSending {
    init() {}
    func send(_ request: WebhookRequest) async -> WebhookResponse { WebhookResponse(statusCode: 0, retryAfter: nil, failure: "unavailable") }
}

struct URLSessionWebhookSender: WebhookSending {
    init() {}

    func send(_ request: WebhookRequest) async -> WebhookResponse {
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        urlRequest.httpMethod = "POST"
        // No mention may ever ping anyone: `allowed_mentions.parse` is empty.
        let payload: [String: Any] = ["content": request.content, "allowed_mentions": ["parse": [String]()]]
        guard let json = try? JSONSerialization.data(withJSONObject: payload) else {
            return WebhookResponse(statusCode: 0, retryAfter: nil, failure: "payload")
        }
        if let attachment = request.attachment {
            let boundary = "pi-" + UUID().uuidString
            urlRequest.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            func add(_ string: String) { body.append(Data(string.utf8)) }
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n")
            body.append(json)
            add("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"files[0]\"; filename=\"\(attachment.name)\"\r\nContent-Type: application/zip\r\n\r\n")
            body.append(attachment.data)
            add("\r\n--\(boundary)--\r\n")
            urlRequest.httpBody = body
        } else {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = json
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var retry: TimeInterval?
            if status == 429 {
                retry = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["retry_after"].flatMap { ($0 as? NSNumber)?.doubleValue }
                    ?? (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            }
            return WebhookResponse(statusCode: status, retryAfter: retry, failure: nil)
        } catch {
            return WebhookResponse(statusCode: 0, retryAfter: nil, failure: (error as NSError).localizedDescription
                .replacingOccurrences(of: request.url.absoluteString, with: "…"))
        }
    }
}

enum WebhookOutcome: Sendable, Equatable {
    case sent(messages: Int, statusCode: Int, attachmentSent: Bool, attachmentSkipped: Bool)
    /// A message to this webhook went out less than 30 s ago.
    case cooldown(remaining: TimeInterval)
    case rateLimited(retryAfter: TimeInterval)
    case http(Int)
    case failed(String)

    var isSuccess: Bool { if case .sent = self { return true }; return false }
}

/// §93.5 webhook rules: 30 s between two sends to the same webhook, `retry_after` on HTTP 429, the HTTP result.
final class DiscordWebhookGate: @unchecked Sendable {
    static let cooldown: TimeInterval = 30

    private let lock = NSLock()
    private var nextAllowed: [String: Date] = [:]

    func remaining(_ key: String, now: Date) -> TimeInterval {
        lock.withLock { max(0, (nextAllowed[key] ?? .distantPast).timeIntervalSince(now)) }
    }

    func mark(_ key: String, until date: Date) { lock.withLock { nextAllowed[key] = max(date, nextAllowed[key] ?? .distantPast) } }
}

enum DiscordWebhookService {
    /// Sends the parts one after the other (the attachment with the first), only when called by a user's Send. Stops at
    /// the first problem and says which.
    static func send(parts: [String], attachment: WebhookAttachment?, to webhook: DiscordWebhookURL, key: String, sender: any WebhookSending,
                     gate: DiscordWebhookGate, now: @Sendable () -> Date, pause: @Sendable (TimeInterval) async -> Void) async -> WebhookOutcome {
        let start = now()
        let wait = gate.remaining(key, now: start)
        guard wait <= 0 else { return .cooldown(remaining: wait) }
        gate.mark(key, until: start.addingTimeInterval(DiscordWebhookGate.cooldown))
        var send: WebhookAttachment?
        var skipped = false
        if let attachment {
            if attachment.data.count <= DiscordEvidence.maxAttachmentBytes { send = attachment } else { skipped = true }
        }
        var last = 0
        for (index, part) in parts.enumerated() {
            if index > 0 { await pause(1) }                                       // a polite gap between the parts
            let response = await sender.send(WebhookRequest(url: webhook.url, content: part, attachment: index == 0 ? send : nil))
            if let failure = response.failure { return .failed(failure) }
            if response.statusCode == 429 {
                let retry = response.retryAfter ?? DiscordWebhookGate.cooldown
                gate.mark(key, until: now().addingTimeInterval(retry))
                return .rateLimited(retryAfter: retry)
            }
            guard (200..<300).contains(response.statusCode) else { return .http(response.statusCode) }
            last = response.statusCode
        }
        return .sent(messages: parts.count, statusCode: last, attachmentSent: send != nil, attachmentSkipped: skipped)
    }
}
