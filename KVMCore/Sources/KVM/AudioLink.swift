import AppKit
import KVMCore
import os
import WebKit

/// Plays the sound of the remote machine and sends the Mac microphone to it.
///
/// WebRTC comes from WebKit, in a transparent web view of one point. The page in it only
/// handles WebRTC and loads nothing from the network. The signaling goes through
/// `AudioSocket`, which checks the pinned certificate.
@MainActor
final class AudioLink: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    enum Failure {
        /// The connection failed or ended.
        case connection
        /// The Mac microphone did not start.
        case microphone
    }

    let client: DeviceClient
    let speaker: Bool
    let mic: Bool
    /// The name of the microphone to use, or nil for the system default.
    let micName: String?
    /// Called at most one time, and not after `stop`.
    var onFailure: ((Failure) -> Void)?

    private let socket: AudioSocket
    private let web: WKWebView
    /// Plays the sound on a chosen output. Without it, WebKit plays on the system default.
    private var player: SpeakerPlayer?
    private var timeout: Timer?
    private var loaded = false
    private var stopped = false
    private let log = Logger(subsystem: "org.themullers.kvm", category: "audio")

    /// WebKit plays sound only when its view is in a window, and starts the microphone only
    /// when that window is visible. After the start, the window can be hidden. So the web
    /// view goes into `host`, a view in the window of the KVM.
    init(client: DeviceClient, speaker: Bool, mic: Bool, micName: String?, host: NSView) {
        self.client = client
        self.speaker = speaker
        self.mic = mic
        self.micName = micName
        socket = AudioSocket(client: client)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.inactiveSchedulingPolicy = .none
        web = PassiveWebView(frame: NSRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        super.init()
        web.alphaValue = 0
        host.addSubview(web)
        web.navigationDelegate = self
        web.uiDelegate = self
        config.userContentController.add(self, name: "kvm")
        socket.onMessage = { [weak self] message in
            MainActor.assumeIsolated { self?.run("await receive(message)", ["message": message]) }
        }
        socket.onClose = { [weak self] error in
            MainActor.assumeIsolated { self?.fail(.connection, "signaling closed: \(error)") }
        }
    }

    func start() {
        timeout = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fail(.connection, "no connection after 15 seconds") }
        }
        // The microphone API exists only on a page with an https address. The name never resolves.
        web.loadHTMLString("<script>\(Self.script)</script>", baseURL: URL(string: "https://kvm.invalid/"))
    }

    /// Plays on the output with this UID, or on the system default for nil. This does not
    /// interrupt the connection. Call it also when a device was connected or disconnected.
    func setOutput(_ uid: String?) {
        guard !stopped else { return }
        if uid == player?.uid {
            player?.refresh()
            return
        }
        let change = (uid == nil) != (player == nil)
        player = uid.map { SpeakerPlayer(uid: $0) }
        if change, loaded { run("await setAppOutput(on)", ["on": uid != nil]) }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        player = nil
        timeout?.invalidate()
        socket.stop()
        // Release the microphone at once, not when WebKit ends the page.
        web.evaluateJavaScript("stop(); 0")
        web.setMicrophoneCaptureState(.none)
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.loadHTMLString("", baseURL: nil)
        web.removeFromSuperview()
    }

    private func fail(_ failure: Failure, _ reason: String) {
        guard !stopped else { return }
        log.error("audio stopped: \(reason, privacy: .public)")
        stop()
        onFailure?(failure)
    }

    private func run(_ code: String, _ arguments: [String: Any]) {
        guard !stopped else { return }
        web.callAsyncJavaScript(code, arguments: arguments, in: nil, in: .page) { [weak self] result in
            if case let .failure(error) = result {
                MainActor.assumeIsolated { self?.fail(.connection, "\(error)") }
            }
        }
    }

    // MARK: WebKit

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !stopped, !loaded else { return }
        loaded = true
        run("await setAppOutput(on)", ["on": player != nil])
        socket.start(speaker: speaker, mic: mic)
        run("await start(speaker, mic, micName)", ["speaker": speaker, "mic": mic, "micName": micName ?? NSNull()])
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail(.connection, "the WebKit process ended")
    }

    /// The app asks macOS for the microphone before it makes a link with `mic` set.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(mic && !stopped && type == .microphone ? .grant : .deny)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !stopped, let body = message.body as? [String: Any] else { return }
        if let pcm = body["pcm"] as? String {
            if let player, let data = Data(base64Encoded: pcm) { player.play(data) }
        } else if let signal = body["signal"] as? [String: Any] {
            socket.send(signal)
        } else if let error = body["microphone"] as? String {
            fail(.microphone, "microphone: \(error)")
        } else if let error = body["playback"] as? String {
            fail(.connection, "playback: \(error)")
        } else if let state = body["state"] as? String {
            log.notice("audio \(state, privacy: .public)")
            switch state {
            case "connected": timeout?.invalidate()
            case "failed", "closed": fail(.connection, "WebRTC \(state)")
            default: break
            }
        }
    }

    /// The client sends the offer. No STUN or TURN servers: the client connects only to
    /// the addresses that the device sends.
    private static let script = #"""
    const post = message => webkit.messageHandlers.kvm.postMessage(message);
    const pc = new RTCPeerConnection({iceServers: []});
    const player = new Audio();
    let microphone = null, pending = [], stopped = false;

    pc.onicecandidate = e => {
      if (e.candidate) post({signal: {type: 'candidate', candidate: e.candidate.candidate,
                                      sdpMid: e.candidate.sdpMid, sdpMLineIndex: e.candidate.sdpMLineIndex}});
    };
    pc.onicegatheringstatechange = () => {
      if (pc.iceGatheringState === 'complete') post({signal: {type: 'client-ice-complete'}});
    };
    pc.onconnectionstatechange = () => post({state: pc.connectionState});
    pc.ontrack = e => {
      track = e.track;
      play();
    };

    // The sound goes to one of two places. For the system default, `player` plays it. For a
    // chosen output, the app plays it, because WebKit lists the outputs only after it
    // opened a microphone. Then `context` sends the samples to the app and plays silence.
    let track = null, appOutput = false, context = null, version = 0;
    const tapCode = `registerProcessor('tap', class extends AudioWorkletProcessor {
      constructor() { super(); this.block = new Int16Array(1920); this.used = 0; }
      process([input]) {
        if (!input.length) return true;
        const left = input[0], right = input[1] || left;
        for (let i = 0; i < left.length; i++) {
          this.block[this.used++] = Math.max(-1, Math.min(1, left[i])) * 32767;
          this.block[this.used++] = Math.max(-1, Math.min(1, right[i])) * 32767;
          if (this.used === this.block.length) { this.port.postMessage(this.block.slice().buffer); this.used = 0; }
        }
        return true;
      }
    });`;

    async function setAppOutput(on) {
      if (appOutput === on) return;
      appOutput = on;
      await play();
    }

    function silence() {
      version++;
      if (context) context.close();
      context = null;
      player.srcObject = null;
    }

    async function play() {
      silence();
      if (!track || stopped) return;
      // A newer call replaces this one. Its errors then do not matter.
      const current = version;
      try {
        if (appOutput) await sendToApp(current);
        else { player.srcObject = new MediaStream([track]); await player.play(); }
      } catch (error) {
        if (current === version) post({playback: String(error)});
      }
    }

    async function sendToApp(current) {
      const created = context = new AudioContext({sampleRate: 48000, latencyHint: 'interactive'});
      created.onstatechange = () => {
        if (created === context && created.state !== 'running') created.resume().catch(() => {});
      };
      const url = URL.createObjectURL(new Blob([tapCode], {type: 'text/javascript'}));
      try { await created.audioWorklet.addModule(url); } finally { URL.revokeObjectURL(url); }
      if (current !== version) return;
      const tap = new AudioWorkletNode(created, 'tap', {channelCount: 2, channelCountMode: 'explicit', outputChannelCount: [2]});
      tap.port.onmessage = e => {
        if (current === version) post({pcm: btoa(String.fromCharCode(...new Uint8Array(e.data)))});
      };
      created.createMediaStreamSource(new MediaStream([track])).connect(tap);
      tap.connect(created.destination);
      await created.resume();
    }

    // Opus is mono unless the description asks for stereo.
    function stereo(sdp) {
      const opus = sdp.match(/a=rtpmap:(\d+) opus\/48000/i);
      return opus ? sdp.replace(new RegExp('(a=fmtp:' + opus[1] + ' [^\\r\\n]*)', 'g'), '$1;stereo=1;sprop-stereo=1') : sdp;
    }

    function closeMicrophone() {
      if (microphone) { microphone.onended = null; microphone.stop(); }
      microphone = null;
    }

    async function capture(constraints) {
      // Echo cancellation keeps the sound from the Mac speakers out of the microphone.
      const stream = await navigator.mediaDevices.getUserMedia({audio: {echoCancellation: true, ...constraints}});
      microphone = stream.getAudioTracks()[0];
      if (stopped) { closeMicrophone(); throw 'stopped'; }
      return stream;
    }

    // WebKit lists the microphones only while one is open. To find another one, this opens
    // the default microphone first. Nothing is sent before this function returns. It never
    // returns a microphone other than the chosen one.
    async function openMicrophone(name) {
      const first = await capture({});
      if (name === null || microphone.label === name) return first;
      const devices = await navigator.mediaDevices.enumerateDevices();
      closeMicrophone();
      if (stopped) throw 'stopped';
      const device = devices.find(d => d.kind === 'audioinput' && d.label === name);
      if (!device) throw 'the chosen microphone was not found';
      const chosen = await capture({deviceId: {exact: device.deviceId}});
      if (microphone.label !== name) { closeMicrophone(); throw 'a different microphone opened'; }
      return chosen;
    }

    async function start(useSpeaker, useMicrophone, microphoneName) {
      if (useSpeaker) pc.addTransceiver('audio', {direction: 'recvonly'});
      if (useMicrophone) {
        let stream;
        try {
          // In a hidden window WebKit does not answer. Without a limit, this also blocks the
          // sound. After the limit, `stopped` makes `capture` close a late microphone.
          stream = await Promise.race([openMicrophone(microphoneName), new Promise((_, reject) =>
            setTimeout(() => reject('no answer after 8 seconds'), 8000))]);
        } catch (error) {
          stopped = true;
          closeMicrophone();
          post({microphone: String(error)});
          return;
        }
        if (stopped) { closeMicrophone(); return; }
        microphone.onended = () => post({microphone: 'the microphone stopped'});
        pc.addTransceiver(microphone, {direction: 'sendonly', streams: [stream]});
      }
      const offer = await pc.createOffer();
      await pc.setLocalDescription({type: 'offer', sdp: stereo(offer.sdp)});
      post({signal: {type: 'offer', sdp: btoa(JSON.stringify(pc.localDescription))}});
    }

    async function receive(message) {
      if (message.type === 'answer') {
        await pc.setRemoteDescription(JSON.parse(atob(message.sdp)));
        for (const candidate of pending) await add(candidate);
        pending = [];
      } else if (message.type === 'candidate' && message.candidate) {
        const candidate = {candidate: message.candidate, sdpMid: message.sdpMid, sdpMLineIndex: message.sdpMLineIndex};
        if (pc.remoteDescription) await add(candidate); else pending.push(candidate);
      }
    }

    // One bad candidate does not matter if another one works.
    async function add(candidate) {
      try { await pc.addIceCandidate(candidate); } catch (error) {}
    }

    function stop() {
      stopped = true;
      closeMicrophone();
      silence();
      pc.close();
    }
    """#
}

/// A web view that takes no mouse or keyboard input, so all input stays with the video view.
private final class PassiveWebView: WKWebView {
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
}
