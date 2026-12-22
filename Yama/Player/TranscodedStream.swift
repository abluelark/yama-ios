import AVFoundation
import os
import UniformTypeIdentifiers

private nonisolated let log = Logger(subsystem: "com.abluelark.yama", category: "TranscodedStream")

/// Feeds AVPlayer an MP3 that the server is still making. Such a response has no length and
/// ignores byte ranges, both of which AVPlayer insists on. So this downloads the song once, from
/// start to end, and answers AVPlayer's range requests from what has arrived. A request further
/// ahead waits for the download, which runs much faster than playback.
///
/// Everything runs on `queue`, which is also where AVFoundation and URLSession call back.
nonisolated final class TranscodedStream: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    let asset: AVURLAsset
    /// Called once with the exact length, when the whole song has arrived.
    var onComplete: (@Sendable (_ duration: Double) -> Void)?

    private let url: URL
    private let estimatedLength: Int
    private let queue = DispatchQueue(label: "com.abluelark.yama.transcoded-stream")
    private var session: URLSession?
    private var data = Data()
    private var contentType: String?
    private var contentLength = 0
    private var isComplete = false
    private var failure: (any Error)?
    private var requests: [AVAssetResourceLoadingRequest] = []

    init(url: URL, duration: Int, bitRate: Int) {
        self.url = url
        estimatedLength = Self.estimatedLength(duration: duration, bitRate: bitRate)
        // A scheme AVFoundation does not know makes it ask the delegate for the data.
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.scheme = "yama-transcoded"
        asset = AVURLAsset(url: components.url!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    /// At least as long as the MP3 will be: the server rounds durations down to whole seconds, and
    /// the file has a header. Whatever is left over is filled with zeros, which hold no audio.
    static func estimatedLength(duration: Int, bitRate: Int) -> Int {
        (duration + 1) * bitRate * 125 + 8192
    }

    /// Stops the download. The session keeps its delegate alive until then.
    func cancel() {
        queue.async { [self] in
            session?.invalidateAndCancel()
            session = nil
            requests = []
        }
    }

    // MARK: AVFoundation

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        requests.append(loadingRequest)
        if session == nil, !isComplete, failure == nil {
            let callbacks = OperationQueue()
            callbacks.underlyingQueue = queue
            callbacks.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: callbacks)
            self.session = session
            session.dataTask(with: url).resume()
        }
        answerRequests()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        requests.removeAll { $0 === loadingRequest }
    }

    private func answerRequests() {
        requests.removeAll { request in
            if let failure {
                request.finishLoading(with: failure)
                return true
            }
            guard let contentType else { return false }
            if let information = request.contentInformationRequest {
                information.contentType = contentType
                information.contentLength = Int64(contentLength)
                information.isByteRangeAccessSupported = true
            }
            guard let wanted = request.dataRequest else {
                request.finishLoading()
                return true
            }
            let end = wanted.requestsAllDataToEndOfResource
                ? contentLength
                : min(Int(wanted.requestedOffset) + wanted.requestedLength, contentLength)
            let start = Int(wanted.currentOffset)
            if start < min(end, data.count) { wanted.respond(with: data[start..<min(end, data.count)]) }
            guard Int(wanted.currentOffset) >= end else { return false }
            request.finishLoading()
            return true
        }
    }

    // MARK: URLSession

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        // A Subsonic error arrives as a normal response with a JSON body.
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let type = http.mimeType.flatMap({ UTType(mimeType: $0) }), type.conforms(to: .audio) else {
            fail(SubsonicClientError(message: "The server could not convert the song."))
            return completionHandler(.cancel)
        }
        contentType = type.identifier
        contentLength = http.expectedContentLength > 0 ? Int(http.expectedContentLength) : estimatedLength
        data.reserveCapacity(contentLength)
        completionHandler(.allow)
        answerRequests()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive received: Data) {
        data.append(received)
        answerRequests()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        session.finishTasksAndInvalidate()
        if let error { return fail(error) }
        isComplete = true
        let audioLength = data.count
        if data.count < contentLength { data.append(Data(count: contentLength - data.count)) }
        if let bitRate = Self.bitRate(of: data), contentType == UTType.mp3.identifier {
            let duration = Double(audioLength) / Double(bitRate * 125)
            log.info("Converted song complete: \(audioLength) bytes, \(duration) seconds")
            onComplete?(duration)
        }
        answerRequests()
    }

    private func fail(_ error: any Error) {
        guard failure == nil, !isComplete else { return }
        log.error("Converted song failed: \(error.localizedDescription, privacy: .public)")
        failure = error
        answerRequests()
    }

    /// kbit/s from the first MPEG-1 Layer III frame header, after any ID3 tag.
    static func bitRate(of data: Data) -> Int? {
        let bytes = [UInt8](data.prefix(64 * 1024))
        var offset = 0
        if bytes.count > 10, bytes[0...2].elementsEqual("ID3".utf8) {
            offset = 10 + bytes[6...9].reduce(0) { $0 << 7 | Int($1 & 0x7F) }
        }
        guard bytes.count >= offset + 4, bytes[offset] == 0xFF, bytes[offset + 1] & 0xFE == 0xFA else { return nil }
        let rates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
        let rate = rates[Int(bytes[offset + 2] >> 4)]
        return rate > 0 ? rate : nil
    }
}
