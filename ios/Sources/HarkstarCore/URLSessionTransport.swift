import Foundation

/// The network, through `URLSession` — the system's own, so the library brings no HTTP client to
/// conflict with an app's. An ephemeral session of its own: no cookies, no cache, nothing shared with
/// the app's requests.
package final class URLSessionTransport: NSObject, Transport, URLSessionTaskDelegate, @unchecked Sendable {
    private let now: @Sendable () -> Int64
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    package init(now: @escaping @Sendable () -> Int64 = { SystemClock().nowMillis() }) {
        self.now = now
    }

    package func post(url: String, apiKey: String, body: Data, gzip: Bool, timeoutMillis: Int64) async -> Answer {
        guard let target = URL(string: url) else { return .none }
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey.trimmingCharacters(in: .whitespaces))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload = body
        if gzip, let compressed = Gzip.compress(body) {
            payload = compressed
            request.setValue("gzip", forHTTPHeaderField: "Content-Encoding")
        }
        request.httpBody = payload
        let seconds = Double(timeoutMillis) / 1000
        // Bounds the wait for each piece of the answer…
        request.timeoutInterval = seconds

        // …and this, the whole of it: a server sending a byte at a time never trips the first.
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Answer, Never>) in
                let finish = Once(continuation)
                task.delegate = Collector { data, response, error in
                    finish.resume(self.answer(data, response, error))
                }
                task.resume()
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                    task.cancel()
                    finish.resume(.none)
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func answer(_ data: Data?, _ response: URLResponse?, _ error: Error?) -> Answer {
        // Any failure — no network, a timeout, a cancelled request — is no answer.
        guard error == nil, let http = response as? HTTPURLResponse else { return .none }
        let text = data.flatMap { String(data: $0, encoding: .utf8) }
        return Answer(status: http.statusCode, retryAfterSeconds: retryAfter(http.value(forHTTPHeaderField: "Retry-After")), body: text)
    }

    /// `Retry-After` as seconds, or as an HTTP date.
    private func retryAfter(_ value: String?) -> Int64? {
        guard let text = value?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let seconds = Int64(text) { return seconds }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = format.date(from: text) else { return nil }
        let seconds = (Int64(date.timeIntervalSince1970 * 1000) - now()) / 1000
        return seconds > 0 ? seconds : nil
    }

    // A redirect is not Harkstar answering; followed, a login page's 200 would delete events.
    package func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Gathers one task's answer, and hands it over when the task completes.
private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let done: (Data?, URLResponse?, Error?) -> Void
    private var data = Data()
    private var response: URLResponse?

    init(_ done: @escaping (Data?, URLResponse?, Error?) -> Void) { self.done = done }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        self.data.append(data)
    }

    // Not following redirects, as the session's own delegate says: a task's delegate is asked first.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        done(response == nil ? nil : data, response ?? task.response, error)
    }
}

/// Resumes a continuation once: the answer and the deadline race, and the loser is ignored.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Answer, Never>?

    init(_ continuation: CheckedContinuation<Answer, Never>) { self.continuation = continuation }

    func resume(_ answer: Answer) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: answer)
    }
}
