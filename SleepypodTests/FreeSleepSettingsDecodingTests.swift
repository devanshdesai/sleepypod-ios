import Foundation
import Testing
@testable import Sleepypod

@Suite("Free Sleep settings decoding")
struct FreeSleepSettingsDecodingTests {
    /// Shape captured from free-sleep 3.0.3 `/api/settings`. It has no `rebootTime`.
    private static let freeSleepPayload = """
    {
      "id": "e40d4a94-50e3-46aa-b775-1b517c765267",
      "timeZone": "America/New_York",
      "temperatureFormat": "fahrenheit",
      "rebootDaily": true,
      "primePodDaily": {"enabled": true, "time": "14:00"},
      "left": {
        "name": "Left",
        "awayMode": false,
        "scheduleOverrides": {
          "temperatureSchedules": {"disabled": false, "expiresAt": ""},
          "alarm": {"disabled": false, "timeOverride": "", "expiresAt": ""}
        },
        "taps": {
          "doubleTap": {"type": "temperature", "change": "decrement", "amount": 1},
          "tripleTap": {"type": "temperature", "change": "increment", "amount": 1},
          "quadTap": {"type": "alarm", "behavior": "dismiss", "snoozeDuration": 60, "inactiveAlarmBehavior": "power"}
        }
      },
      "right": {
        "name": "Right",
        "awayMode": false,
        "scheduleOverrides": {
          "temperatureSchedules": {"disabled": false, "expiresAt": ""},
          "alarm": {"disabled": false, "timeOverride": "", "expiresAt": ""}
        },
        "taps": {
          "doubleTap": {"type": "temperature", "change": "decrement", "amount": 1},
          "tripleTap": {"type": "temperature", "change": "increment", "amount": 1},
          "quadTap": {"type": "alarm", "behavior": "dismiss", "snoozeDuration": 60, "inactiveAlarmBehavior": "power"}
        }
      }
    }
    """

    @Test("Free Sleep settings without rebootTime decode")
    func freeSleepWithoutRebootTime() throws {
        let settings = try JSONDecoder().decode(PodSettings.self, from: Data(Self.freeSleepPayload.utf8))
        #expect(settings.rebootTime == nil)
        #expect(settings.left.name == "Left")
        #expect(settings.primePodDaily.enabled == true)
    }

    @Test("Core settings with rebootTime keep their value")
    func coreWithRebootTime() throws {
        let json = Self.freeSleepPayload.replacingOccurrences(
            of: "\"rebootDaily\": true,",
            with: "\"rebootDaily\": true, \"rebootTime\": \"04:30\","
        )
        let settings = try JSONDecoder().decode(PodSettings.self, from: Data(json.utf8))
        #expect(settings.rebootTime == "04:30")
    }

    @Test("Encoding omits nil rebootTime and keeps a set value")
    func encodingMatchesRebootTimePresence() throws {
        let absent = try JSONDecoder().decode(PodSettings.self, from: Data(Self.freeSleepPayload.utf8))
        let absentObject = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(absent)) as? [String: Any])
        #expect(absentObject["rebootTime"] == nil)

        var present = absent
        present.rebootTime = "04:30"
        let presentObject = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(present)) as? [String: Any])
        #expect(presentObject["rebootTime"] as? String == "04:30")
    }
}

@Suite("Core settings update")
struct CoreSettingsUpdateTests {
    @Test("updateSettings sends the 03:00 fallback when rebootTime is nil")
    func updateSettingsDefaultsRebootTime() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SettingsProtocolStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        SettingsProtocolStub.reset()

        let taps = TapSettings(
            doubleTap: .temperature(change: .decrement, amount: 1),
            tripleTap: .temperature(change: .increment, amount: 1),
            quadTap: .alarm(behavior: .dismiss, snoozeDuration: 60, inactiveAlarmBehavior: .power)
        )
        let overrides = ScheduleOverrides(
            temperatureSchedules: TemperatureScheduleOverride(disabled: false, expiresAt: ""),
            alarm: AlarmOverride(disabled: false, timeOverride: "", expiresAt: "")
        )
        let side = SideSettings(name: "Left", awayMode: false, scheduleOverrides: overrides, taps: taps)
        let settings = PodSettings(
            defaultScheduleEndAction: nil,
            id: "1",
            timeZone: "America/New_York",
            left: side,
            right: side,
            primePodDaily: PrimePodDaily(enabled: true, time: "14:00"),
            temperatureFormat: .fahrenheit,
            rebootDaily: true,
            rebootTime: nil
        )

        let client = SleepypodCoreClient(session: session, baseURL: URL(string: "http://127.0.0.1:3000"))
        _ = try await client.updateSettings(settings)

        let body = try #require(SettingsProtocolStub.deviceUpdateBody)
        #expect(body["rebootTime"] as? String == "03:00")
    }
}

private final class SettingsProtocolStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var capturedBody: [String: Any]?

    static var deviceUpdateBody: [String: Any]? { lock.withLock { capturedBody } }
    static func reset() { lock.withLock { capturedBody = nil } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let path = url.path

        if path.hasSuffix("settings.updateDevice") {
            Self.lock.withLock { Self.capturedBody = Self.requestJSON(request) }
        }

        let payload: String
        if path.hasSuffix("settings.getAll") {
            payload = """
            {"result":{"data":{"json":{"device":{"timezone":"America/New_York","rebootTime":"03:00","rebootDaily":true,"primePodDaily":true,"primePodTime":"14:00","temperatureUnit":"F"},"sides":{"left":{"name":"Left"},"right":{"name":"Right"}}}}}}
            """
        } else {
            payload = "{\"result\":{\"data\":{\"json\":{}}}}"
        }

        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }

    private static func requestJSON(_ request: URLRequest) -> [String: Any]? {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            var received = Data()
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                received.append(contentsOf: bytes.prefix(count))
            }
            data = received
        }
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["json"] as? [String: Any]
    }
}
