#if DEBUG && os(macOS)
import Combine
import Foundation
import SwiftUI

private final class LocalReviewDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}

@MainActor
private final class LocalReview: ObservableObject {
    @Published var status = ""
    @Published var output = ""
    @Published var busy = false
    @Published var stopping = false
    private var requested = false
    private var connection: URLSessionWebSocketTask?
    private var interrupt: String?

    func run(root: String, draft: String, credential: String) async {
        guard !busy, CodexReviewProtocol.validCredential(credential),
              var client = try? CodexReviewProtocol(root: root),
              let endpoint = URL(string: "ws://127.0.0.1:4500") else { return }
        busy = true
        stopping = false
        requested = false
        output = ""
        status = "Checking local Codex permissions…"
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [
            "HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false,
            "ProxyAutoConfigEnable": false, "ProxyAutoDiscoveryEnable": false,
            "ExceptionsList": ["127.0.0.1"]
        ]
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config, delegate: LocalReviewDelegate(), delegateQueue: nil)
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        connection = socket
        socket.maximumMessageSize = 1_048_576
        socket.resume()
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            stop()
        }
        defer {
            timeout.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
            connection = nil
            interrupt = nil
            busy = false
            stopping = false
        }
        do {
            try await socket.send(.string(CodexReviewProtocol.json(client.initialize)))
            while true {
                guard case .string(let frame) = try await socket.receive() else { throw CodexReviewProtocol.Failure.server }
                switch try client.receive(frame) {
                case .ready:
                    guard !stopping else { return }
                    try await socket.send(.string(#"{"method":"initialized","params":{}}"#))
                    try await socket.send(.string(CodexReviewProtocol.json(client.open)))
                case .opened:
                    guard !stopping else { return }
                    let start = try CodexReviewProtocol.json(client.start(draft))
                    requested = true
                    status = "Starting review…"
                    try await socket.send(.string(start))
                case .started:
                    interrupt = try client.interrupt.map(CodexReviewProtocol.json)
                    if stopping { sendInterrupt() } else { status = "Reviewing…" }
                case .text(let delta):
                    if output.utf8.count + delta.utf8.count <= 128_000 { output += delta }
                    else { stop() }
                case .completed(let result):
                    switch result {
                    case "completed": status = "Review finished."
                    case "interrupted": status = "Codex confirmed cancellation."
                    default: status = "Codex did not complete this review."
                    }
                    return
                case .deny(let error):
                    try await socket.send(.string(error))
                    stop()
                case .ignore: continue
                }
            }
        } catch {
            if requested { status = "Review status unknown. Check the local Codex server before retrying." }
            else if stopping { status = "Stopped before sending the draft." }
            else { status = "Couldn’t confirm an isolated read-only Codex session. Draft withheld." }
        }
    }

    func stop() {
        guard busy, !stopping, let socket = connection else { return }
        stopping = true
        if !requested {
            status = "Stopped before sending the draft."
            socket.cancel(with: .goingAway, reason: nil)
            return
        }
        status = "Waiting for Codex to confirm cancellation…"
        sendInterrupt()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if socket === connection { socket.cancel(with: .goingAway, reason: nil) }
        }
    }

    private func sendInterrupt() {
        guard let interrupt, let socket = connection else { return }
        Task { try? await socket.send(.string(interrupt)) }
    }
}

@MainActor
struct CodexReviewView: View {
    let draft: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var review = LocalReview()
    @State private var root = ""
    @State private var credential = ""
    @State private var trusted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Agent Connect").font(.title2.bold())
            Text("Local Codex review · Developer preview")
            ScrollView { Text(verbatim: draft).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 90)
            Group {
                TextField("Absolute project path under /Users/yourname/", text: $root)
                SecureField("Local server capability token", text: $credential)
                Toggle("I started a trusted, isolated Codex server on 127.0.0.1 port 4500 without hooks, plugins or MCP tools.", isOn: $trusted)
                Text("Codex can send this draft and code from the chosen project to its model provider. Usage may incur charges. Only approve a project you trust.").font(.caption)
            }.disabled(review.busy)
            HStack {
                Button("Approve and send for review") {
                    let token = credential
                    credential = ""
                    trusted = false
                    Task { [root, draft] in await review.run(root: root, draft: draft, credential: token) }
                }
                .disabled(review.busy || !trusted || !CodexReviewProtocol.validCredential(credential) ||
                          (try? CodexReviewProtocol(root: root)) == nil || draft.isEmpty || draft.utf8.count > 2000)
                if review.busy {
                    Button("Stop", role: .destructive) { review.stop() }.disabled(review.stopping)
                }
                Spacer()
                Button("Close") { dismiss() }.disabled(review.busy)
            }
            Text(review.status).font(.callout)
            ScrollView { Text(verbatim: review.output).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(20)
        .frame(minWidth: 540, minHeight: 460)
        .privacySensitive()
        .interactiveDismissDisabled(review.busy)
        .onDisappear { credential = ""; review.stop() }
    }
}
#endif
