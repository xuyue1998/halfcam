// swiftc -D ANALYTICS_TEST HalfCam/UsageAnalytics.swift scripts/test_usage_analytics.swift -o /tmp/hc-usage
import Foundation
import zlib

private class Mock: URLProtocol {
    static var status = 503
    static var compressed = false
    static var requests = [[[String: Any]]]()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        precondition(request.url?.host == "api2.amplitude.com")
        let input = request.httpBodyStream ?? InputStream(data: request.httpBody!)
        input.open()
        defer { input.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let read = input.read(&buffer, maxLength: 1024)
            if read <= 0 { break }
            data.append(contentsOf: buffer.prefix(read))
        }
        if request.value(forHTTPHeaderField: "Content-Encoding") == "gzip" {
            Self.compressed = true
            var stream = z_stream()
            precondition(inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
            defer { inflateEnd(&stream) }
            var output = Data(count: 65536)
            data.withUnsafeMutableBytes { src in
                output.withUnsafeMutableBytes { dst in
                    stream.next_in = src.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_in = uInt(src.count)
                    stream.next_out = dst.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(dst.count)
                    precondition(inflate(&stream, Z_FINISH) == Z_STREAM_END)
                }
            }
            data = output.prefix(Int(stream.total_out))
        }
        let payload = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        let events = payload["events"] as! [[String: Any]]
        Self.requests.append(events)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"events_ingested\":\(events.count)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
struct CheckUsage {
    @MainActor static func main() async throws {
        let key = "test.usage." + UUID().uuidString
        let defaults = UserDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Mock.self]
        let session = URLSession(configuration: config)
        let queue = "halfcam.usage.queue"
        var client: UsageAnalytics? = UsageAnalytics(defaults: defaults, session: session)
        defaults.set(true, forKey: UsageAnalytics.introductionKey)
        client!.record(.roll_first)
        client!.background()
        precondition(Mock.requests.isEmpty && defaults.array(forKey: queue) == nil)
        client!.finishIntroduction()
        precondition(defaults.bool(forKey: UsageAnalytics.consentKey))
        precondition(defaults.object(forKey: UsageAnalytics.introductionKey) == nil)
        client!.activate()
        client!.record(.trial_load)
        client!.background()
        try await Task.sleep(for: .milliseconds(350))
        precondition(defaults.array(forKey: queue)?.count == 2)
        client = nil
        Mock.status = 200
        let restored = UsageAnalytics(defaults: defaults, session: session)
        restored.background()
        try await Task.sleep(for: .milliseconds(350))
        precondition(Mock.requests.count == 2 && defaults.array(forKey: queue)?.count == 0)
        let batch = Mock.requests[0]
        precondition(batch.compactMap { $0["event_type"] as? String } == ["app_open", "trial_load"])
        precondition(batch[0]["insert_id"] as? String == Mock.requests[1][0]["insert_id"] as? String)
        precondition(Set(batch[0].keys) == ["event_type","device_id","session_id","time","event_properties","platform","app_version","insert_id"])
        restored.record(.purchase_verified)
        restored.consent(false)
        defaults.set(true, forKey: UsageAnalytics.introductionKey)
        restored.finishIntroduction()
        precondition(!defaults.bool(forKey: UsageAnalytics.consentKey))
        restored.record(.guide_start)
        precondition(defaults.array(forKey: queue) == nil && defaults.string(forKey: "halfcam.usage.install") == nil)
        restored.consent(true)
        restored.setBusy(true)
        for _ in 0..<4 { restored.record(.roll_load, capacity: 12) }
        restored.background()
        restored.drain()
        precondition(defaults.string(forKey: "halfcam.usage.install") != batch[0]["device_id"] as? String)
        precondition(Mock.requests.count == 2)
        restored.setBusy(false)
        restored.background()
        try await Task.sleep(for: .milliseconds(350))
        precondition(Mock.compressed && Mock.requests.count == 3)
        let names = Mock.requests.last!.compactMap { $0["event_type"] as? String }
        precondition(names == ["app_open","roll_load","roll_one","roll_load","roll_two","roll_load","roll_three","roll_load"])
        let stale = ["time": 1, "insert_id": "expired"] as [String : Any]
        defaults.set([stale], forKey: queue)
        let next = UsageAnalytics(defaults: defaults, session: session)
        next.drain()
        precondition(defaults.array(forKey: queue)?.isEmpty == true)
        next.record(.roll_load)
        next.drain()
        precondition(defaults.array(forKey: queue)?.count == 1)
        for _ in 0...501 { next.record(.wind_missed) }
        next.drain()
        precondition(defaults.array(forKey: queue)?.count == 500)
        next.background()
        try await Task.sleep(for: .milliseconds(350))
        precondition(Mock.requests.last?.count == 20 && defaults.array(forKey: queue)?.count == 480)
        next.consent(false)
        precondition(defaults.object(forKey: "halfcam.usage.rolls") == nil)
        print("OK: consent, offline replay, reset, TTL, batch limit, gzip, busy deferral and repeat rolls")
    }
}
