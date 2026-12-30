import XCTest
import OpenGMVoiceCore
@testable import OpenGMApp

final class StickVoiceTests: XCTestCase {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testStickCommands() throws {
        let parser = try CommandParser(contractData: Data(contentsOf: root.appendingPathComponent("contracts/voice-commands.json")))
        let rows = try StickPhrase.load(from: root.appendingPathComponent("firmware/sticks3/phrases.json"))
        for row in rows {
            let verb = try XCTUnwrap(row.verb)
            let mode = verb.hasPrefix("level_") ? "rowing" :
                ["more_time_15s", "continue_training"].contains(verb) ? "guided" :
                (verb.contains("band") || ["blue", "pink", "yellow"].contains(String(verb.split(separator: "_").last!))) ? "pilates" : "free_lift"
            let m = StickMatch.decide([[row.phrase]], parser: parser, mode: mode, unit: "lbs", band: "band")
            XCTAssertEqual(m.actions.count, 1, row.phrase)
            if ["turn_on","turn_off","pause","resume","skip_step"].contains(verb) { XCTAssertEqual(m.actions.first?.action, verb, row.phrase) }
        }
        let unlikely = StickMatch.decide([["unrelated", "weights on"]], parser: parser, mode: "free_lift", unit: "lbs", band: "band")
        XCTAssertTrue(unlikely.actions.isEmpty)
        let unclear = StickMatch.decide([["add 15 pounds"], ["add 50 pounds"]], parser: parser, mode: "free_lift", unit: "lbs", band: "band")
        XCTAssertTrue(unclear.actions.isEmpty)
    }

    func testWire() throws {
        let data = Data([0,128,255,127,1,0,255,255] + [UInt8](repeating:0,count:632))
        let frames = try StickBatch(session:nil, first: 1, pcm:data).samples()
        XCTAssertEqual(Array(frames.prefix(4)), [-1,32767.0/32768,1.0/32768,-1.0/32768] as [Float])
        XCTAssertThrowsError(try StickBatch(first: -1, pcm:data).samples())
        XCTAssertThrowsError(try StickBatch(first: 1, pcm:data.dropLast()).samples())
        let match = StickMatch(text: "Weights on\n\r" + String(repeating:"x",count:123), actions: [])
        XCTAssertEqual(match.feedback("done").count,60)
        XCTAssertFalse(match.feedback("done").contains("\n"))
        for tls in [true, false] {
            let origin = StickOrigin(client:"mac",session:"0123456789abcdef",seq:23,match:match,link:HelperClient(token:"test-token", encrypted:tls))
            if !tls { XCTAssertThrowsError(try origin.request(.init("turn_on"))); continue }
            let req = try origin.request(.init("add_weight",["delta":5]))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: req.httpBody!) as? [String:Any])
            XCTAssertEqual(body["stick_client"] as? String,"mac")
            XCTAssertEqual(body["stick_session"] as? String,origin.session)
            XCTAssertEqual(body["stick_seq"] as? Int,23)
            XCTAssertEqual(body["action"] as? String,"add_weight")
            XCTAssertEqual(req.url?.path,"/command")
        }
    }

    /// "Turn on" goes out at a short pause, once, and more speech in the same phrase is still handled.
    @MainActor func testWeightCommandsDoNotWaitForTheEndOfThePhrase() async throws {
        let quiet = Data(repeating: 0, count: 640), loud = Data(repeating: 27, count: 640)
        for (first, whole, sent, later) in [("turn on", "turn on", 1, nil), ("turn on", "turn on no wait", 1, "turn on no wait"), ("add ten", "add ten pounds", 0, "add ten pounds")] as [(String, String, Int, String?)] {
            var text = first, early = 0, final: String?, before: String?, frame = 0
            let engine = StickSpeech { _, done in done(.success([[text]])) }
            engine.onEarly = { ears, _ in ears == [["turn on"]] ? ("turn_on", { early += 1 }) : nil }
            engine.onWords = { [weak engine] ears, _ in final = ears[0][0]; before = engine?.already }
            func play(_ sound: Data, _ n: Int) async throws {
                for _ in 0..<n { try engine.push(.init(first: frame, pcm: sound)); frame += 1; await Task.yield(); await Task.yield() }
            }
            try await play(quiet, 20); try await play(loud, 20); try await play(quiet, 15)
            XCTAssertEqual(early, 0)
            try await play(quiet, 6)
            XCTAssertEqual(early, sent, first)
            XCTAssertNil(final)
            text = whole
            if whole != first { try await play(loud, 20) }
            try await play(quiet, 45)
            XCTAssertEqual(early, sent, whole)
            XCTAssertEqual(final, later)
            XCTAssertEqual(before, whole.contains("wait") ? "turn_on" : nil)
        }
        let on = ParsedAction(action: "turn_on"), off = ParsedAction(action: "turn_off")
        XCTAssertNil(StickMatch(text: "turn on", actions: [on]).after("turn_on", [["turn on okay"]]))
        XCTAssertEqual(StickMatch(text: "", actions: []).after("turn_on", [["turn on no wait"]])?.actions.map(\.action), ["turn_off"])
        XCTAssertEqual(StickMatch(text: "", actions: []).after("turn_on", [["turn on the radio"]])?.actions.count, 0)
        XCTAssertEqual(StickMatch.quick([off]), "turn_off")
        XCTAssertNil(StickMatch.quick([off, on]))
    }

    @MainActor func testDiscontinuitiesAndStaleTranscripts() async throws {
        var callbacks: [(Result<[[String]],Error>)->Void] = []
        let engine = StickSpeech { _, done in callbacks.append(done) }
        var results: [Int] = []
        engine.onWords = { _, n in results.append(n) }
        let silent = Data(repeating:0,count:640*20)
        let loud = Data(repeating:27,count:640*20)
        for (i, data) in [silent,loud,silent,silent].enumerated() {
            try engine.push(.init(first:20*i,pcm:data))
        }
        XCTAssertEqual(callbacks.count,1)
        XCTAssertThrowsError(try engine.push(.init(first:60,pcm:silent)))
        try engine.push(.init(first:90,pcm:loud))
        callbacks.first?(.success([["weights on"]]))
        await Task.yield()
        XCTAssertTrue(results.isEmpty)
        try engine.push(.init(first:110,pcm:silent))
        try engine.push(.init(first:130,pcm:silent))
        XCTAssertEqual(callbacks.count,1)
        for (i, data) in [loud,silent,silent].enumerated() { try engine.push(.init(first:150+20*i,pcm:data)) }
        XCTAssertEqual(callbacks.count,2)
        callbacks.last?(.success([["stop"]]))
        await Task.yield()
        XCTAssertEqual(results,[204])
    }
}

extension StickVoiceTests {
    /// Explicit lab run only, with the Stick connected directly to the Mac.
    /// Uses the shipped installer bridge and Swift recognition without a Helper client.
    @MainActor func testUSBPractice() async throws {
        guard let root = ProcessInfo.processInfo.environment["OPENGM_USB_PRACTICE"] else {
            throw XCTSkip("Requires a StickS3 in USB practice mode.")
        }
        let model = StickS3Setup(resources: URL(fileURLWithPath: root))
        model.scan()
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(100)) }
        guard model.flow.step == .practice else { return XCTFail("No USB practice microphone") }
        model.practice()
        defer { model.stopPractice() }
        var last = "", peak = 0, batches = 0
        for _ in 0..<250 {
            try await Task.sleep(for:.milliseconds(100))
            let msg = model.event?.message ?? ""
            if msg != last { print("USB check",msg); last = msg }
            if let value = model.event?.peak { peak = max(peak,value); batches += 1 }
            if !model.busy { break }
        }
        print("USB practice samples",batches,"highest level",peak,"step",model.event?.step ?? -1)
        XCTAssertGreaterThan(batches, 0)
        XCTAssertEqual(model.flow.step, .move)
    }
}

extension StickVoiceTests {
    /// Offline relay integration. Replay a Helper JVM fixture through a localhost-only
    /// TLS server. The server only acknowledges receipt and has no machine adapter.
    @MainActor func testEncryptedMicrophoneRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["OPENGM_STICK_VECTOR"], let resources = env["OPENGM_TEST_RESOURCES"] else {
            throw XCTSkip("Requires a replay_stick_audio.sh test vector and packaged resources")
        }
        let files = URL(fileURLWithPath: resources)
        let token = UUID().uuidString
        let process = Process(), input = Pipe(), output = Pipe()
        process.currentDirectoryURL = files.appendingPathComponent("OpenManager")
        process.executableURL = files.appendingPathComponent("python/bin/python3")
        process.standardInput = input
        process.standardOutput = output
        process.arguments = ["-I", "-B", "-u", "-c", """
        import sys, os, json, threading, time, base64
        sys.path.insert(0,os.getcwd())
        from bridge.gm_wifi_bridge import start_mock_server
        replies = [json.loads(l) for l in open(sys.argv[1])]
        server, _ = start_mock_server('127.0.0.1', 0, sys.stdin.readline().strip(), encrypted_only=True)
        state={'after':-1, 'cmd':0}
        session=replies[0]['session']
        def post(self):
            if not self._authorized():return self._send_json(401,{})
            body=self._read_json()
            if self.path=='/stick/audio':
                if body.get('after')!=state['after'] or body.get('session',session)!=session:return self._send_json(409,{})
                state.setdefault('client',body['client'])
                if state['client']!=body['client']:return self._send_json(409,{})
                if body.get('feedback','').startswith('done '):state['done']=True
                time.sleep(.08)
                data=replies.pop(0) if replies else dict(first=state['after']+1,session=session,pcm='')
                state['after']+=len(base64.b64decode(data['pcm']))//640
                return self._send_json(200,data)
            if self.path=='/command':
                assert body['stick_session']==session and body['stick_client']==state['client']
                assert 0<=body['stick_seq']<=state['after'] and body['action']=='turn_on'
                state['cmd']+=1
                return self._send_json(200,dict(ok=True,confirmed=True))
            self._send_json(404,{})
        server.tls.RequestHandlerClass.do_POST=post
        threading.Thread(target=server.serve_forever,daemon=True).start()
        print(server.server_address[1],flush=True)
        sys.stdin.read()
        print(state['cmd'],bool(state.get('done')),flush=True)
        """, path]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try input.fileHandleForWriting.write(contentsOf: Data((token + "\n").utf8))
        var lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        let portText = try await lines.next()
        let port = try XCTUnwrap(portText.flatMap(Int.init))
        let client = HelperClient(host:"127.0.0.1", port:port, token:token, encrypted:true)
        let relay = StickRelay()
        defer { relay.stop() }
        let parser = try CommandParser(contractData: Data(contentsOf:files.appendingPathComponent("voice-commands.json")))
        var confirmed = false, status = ""
        relay.start(client, status:{ status = $0 }, parse:{ ears in
            StickMatch.decide(ears, parser:parser, mode:"free_lift", unit:"lbs", band:"band")
        }, send:{ origin in
            Task { @MainActor in
                do {
                    let data = try await origin.send(.init(origin.match.actions[0]))
                    confirmed = commandConfirmed(try JSONSerialization.jsonObject(with:data) as! [String:Any])
                    relay.report("done", origin)
                } catch { XCTFail(error.localizedDescription) }
            }
        })
        for _ in 0..<140 where !confirmed { try await Task.sleep(for:.milliseconds(100)) }
        XCTAssertTrue(confirmed,status)
        try await Task.sleep(for:.milliseconds(450))
        relay.stop()
        try input.fileHandleForWriting.close()
        let outcome = try await lines.next()
        XCTAssertEqual(outcome,"1 True")
    }
}

extension StickVoiceTests {
    /// Check the actual helper's pinned audio endpoint while the board is on the Mac.
    /// No /command call, USB session or audio can be supplied by this request.
    func testPhysicalHelperIdleEndpoint() async throws {
        guard ProcessInfo.processInfo.environment["OPENGM_VERIFY_IDLE_MIC"] == "1",
              let prefs = UserDefaults(suiteName:"com.opengm.mac"),
              let host = prefs.string(forKey:"helperHost"), let token = prefs.string(forKey:"helperToken") else {
            throw XCTSkip("Requires paired, idle machine and the Stick on the Mac.")
        }
        let port = Int(prefs.string(forKey:"helperPort") ?? "") ?? 8765
        let link = HelperClient(host:host, port:port, token:token, encrypted:true)
        defer { link.close() }
        let (data, response) = try await link.data(for: URLRequest(url:link.baseURL.appendingPathComponent("state"), timeoutInterval:4))
        XCTAssertEqual(response.url?.scheme, "https")
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        let stick = try XCTUnwrap(state["sticks3"] as? [String:Any])
        guard stick["connected"] as? Bool == false else { throw XCTSkip("A Stick is attached.") }
        var req = URLRequest(url:link.baseURL.appendingPathComponent("stick/audio"), timeoutInterval:4)
        req.httpMethod = "POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject:["client":UUID().uuidString,"after": -1,"session":"0000000000000000"])
        let (body, http) = try await link.data(for:req)
        XCTAssertEqual((http as? HTTPURLResponse)?.statusCode,409)
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with:body) as? [String:Any])
        XCTAssertEqual(reply["error"] as? String,"stick_unavailable")
        XCTAssertNil(reply["pcm"])
    }
}
