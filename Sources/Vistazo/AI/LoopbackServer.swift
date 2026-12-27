import Foundation
import Network

/// Receives the browser's return from a sign-in. Listens only on 127.0.0.1 and only while needed.
final class LoopbackServer: @unchecked Sendable {
    struct Callback {
        var query: [String: String]
        fileprivate var connection: NWConnection

        /// The page the user sees in the browser.
        func respond(ok: Bool) {
            let title = ok ? String(localized: "Vistazo is connected") : String(localized: "Vistazo could not connect")
            let text = ok ? String(localized: "You can close this page.") : String(localized: "Go back to Vistazo to see what happened.")
            LoopbackServer.send("200 OK", """
                <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>\(title)</title>
                <style>:root{color-scheme:light dark}body{font:17px -apple-system,sans-serif;text-align:center;margin-top:22vh}</style>
                <h1>\(title)</h1><p>\(text)</p>
                """, on: connection)
        }
    }

    private let path: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "vistazo.loopback")
    private let callbacks: AsyncStream<Callback>
    private let arrived: AsyncStream<Callback>.Continuation

    init(path: String) throws {
        self.path = path
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        (callbacks, arrived) = AsyncStream.makeStream()
    }

    /// Returns the port once the server is ready.
    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            read(connection, Data())
        }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: queue)
        for await state in states {
            switch state {
            case .ready: return listener.port?.rawValue ?? 0
            case .failed(let error): throw error
            case .cancelled: throw CancellationError()
            default: continue
            }
        }
        throw CancellationError()
    }

    func callback(timeout: Duration) async throws -> Callback {
        let timer = Task { [arrived] in
            try await Task.sleep(for: timeout)
            arrived.finish()
        }
        defer { timer.cancel() }
        for await callback in callbacks { return callback }
        try Task.checkCancellation()
        throw ChatGPTAccount.Failure.timedOut
    }

    func stop() {
        arrived.finish()
        listener.cancel()
    }

    private func read(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            let request = soFar + (data ?? Data())
            if request.range(of: Data("\r\n\r\n".utf8)) != nil { return handle(request, connection) }
            guard error == nil, !isComplete, request.count < 32768 else { return connection.cancel() }
            read(connection, request)
        }
    }

    private func handle(_ request: Data, _ connection: NWConnection) {
        let line = String(decoding: request, as: UTF8.self).split(separator: "\r\n").first?.split(separator: " ") ?? []
        // Browsers also ask for things like /favicon.ico.
        guard line.count >= 2, line[0] == "GET", let url = URLComponents(string: String(line[1])), url.path == path else {
            return Self.send("404 Not Found", "", on: connection)
        }
        // OpenAI sends spaces as "+".
        let query = URLComponents(string: String(line[1]).replacingOccurrences(of: "+", with: "%20"))?.queryItems ?? []
        arrived.yield(Callback(query: Dictionary(query.map { ($0.name, $0.value ?? "") }) { a, _ in a }, connection: connection))
    }

    private static func send(_ status: String, _ html: String, on connection: NWConnection) {
        let body = Data(html.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
