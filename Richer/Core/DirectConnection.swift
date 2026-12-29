import Foundation

// Never forward user-supplied MCP authorization or skill links across redirects.
final class DirectConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    static func session(timeout:TimeInterval = 60) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = timeout
        return URLSession(configuration: config, delegate: DirectConnection(), delegateQueue: nil)
    }

    // All state below is confined to this session's serial delegate queue.
    // Bound bytes before enqueueing, including responses without Content-Length.
    enum Part { case header(HTTPURLResponse), data(Data) }
    private final class Transfer {
        var remaining:Int
        let sink:AsyncThrowingStream<Part,Error>.Continuation
        init(_ limit:Int,_ sink:AsyncThrowingStream<Part,Error>.Continuation) {
            remaining = limit
            self.sink = sink
        }
    }
    private var transfers = [Int:Transfer]()

    static func receive<T>(_ request:URLRequest, session:URLSession, limit:Int,
                           handle:(Part) throws -> T?) async throws -> T? {
        try Task.checkCancellation()
        guard let owner = session.delegate as? DirectConnection else { throw URLError(.badServerResponse) }
        let task = session.dataTask(with:request)
        let stream = AsyncThrowingStream<Part,Error> { sink in
            session.delegateQueue.addOperation {
                owner.transfers[task.taskIdentifier] = Transfer(limit,sink)
                task.resume()
            }
        }
        defer { task.cancel() }
        for try await part in stream {
            try Task.checkCancellation()
            if let value = try handle(part) { return value }
        }
        try Task.checkCancellation()
        return nil
    }

    func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive response:URLResponse,
                    completionHandler:@escaping (URLSession.ResponseDisposition)->Void) {
        guard let transfer = transfers[dataTask.taskIdentifier], let response = response as? HTTPURLResponse else {
            completionHandler(.cancel); return
        }
        transfer.sink.yield(.header(response))
        completionHandler(.allow)
    }

    func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive data:Data) {
        guard let transfer = transfers[dataTask.taskIdentifier] else { return }
        guard data.count <= transfer.remaining else {
            transfer.sink.finish(throwing:URLError(.dataLengthExceedsMaximum))
            dataTask.cancel()
            return
        }
        transfer.remaining -= data.count
        transfer.sink.yield(.data(data))
    }

    func urlSession(_ session:URLSession, task:URLSessionTask, didCompleteWithError error:Error?) {
        transfers.removeValue(forKey:task.taskIdentifier)?.sink.finish(throwing:error)
    }

    static func read(_ request:URLRequest, limit:Int, timeout:TimeInterval = 60,
                     validate:(HTTPURLResponse) throws -> Void) async throws -> Data {
        let client = session(timeout:timeout)
        defer { client.invalidateAndCancel() }
        var body = Data()
        let _:Void? = try await receive(request,session:client,limit:limit) { part in
            switch part {
            case .header(let http):
                try validate(http)
                guard http.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
                if http.expectedContentLength > 0 { body.reserveCapacity(min(262144,Int(http.expectedContentLength))) }
            case .data(let chunk): body.append(chunk)
            }
            return nil
        }
        return body
    }
}
