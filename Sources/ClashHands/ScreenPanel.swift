import SwiftUI
import WebKit

/// The Screen panel (Isidro, Dec 19 2026: "integrate iphone mirror to clash hands"): the live screen of the device
/// Clash Hands plays on, from that device's iPhone Mirror 2 server (~/.claude/bin/phone-mirror-server.py).
/// - Watch (default): GET /bare?mode=look, the banner-free picture from phone-look, no input script, so clicks do nothing.
/// - Take over: GET /bare, the same full-window picture from WebDriverAgent with the input script (mouse = finger,
///   trackpad = flick, keys = typing). Its touches need Control on (the server answers 409 otherwise), so the page is
///   loaded only while /health says Control is on and answering; until then the panel says so and stays on Watch.
/// One status line from /health, read every 3 s while the panel shows, and a Control on/off button (POST /control).
struct ScreenPanel: View {
    @EnvironmentObject var m: Model
    let accent: Color
    @State private var health: MirrorHealth? = nil
    @State private var reachable = true
    @State private var size = CGSize(width: 1032, height: 1376)
    @State private var takeOver = false
    @State private var askingControl: Bool? = nil        // the last Control ask, until /health agrees
    @State private var confirmOff = false
    /// Devices whose picture is shown upside down here (Rotate). Only this panel's picture turns: nothing is sent to the
    /// device, so its own screen, the game and the bot are untouched (Isidro, Dec 19 2026: "give me a rotate button on
    /// clash hands so i can flip screen" / "without affecting the ipads scren").
    @AppStorage("flippedDevices") private var flippedDevices = ""
    private var flipped: Bool { device.map { flippedDevices.split(separator: ",").contains(Substring($0)) } ?? false }
    private func toggleFlip() {
        guard let d = device else { return }
        var set = Set(flippedDevices.split(separator: ",").map(String.init))
        if set.contains(d) { set.remove(d) } else { set.insert(d) }
        flippedDevices = set.sorted().joined(separator: ",")
    }

    private var device: String? { m.target.isEmpty || m.target == Model.apple ? nil : m.target }
    private var base: String? { device.map { "http://localhost:\(Model.port($0))" } }
    private var canTap: Bool { health?.control == true && health?.up == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Screen").font(.headline)
                if device != nil { Text(m.targetName).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if let base {
                    Button("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                        FullScreenMirror.show(url: URL(string: base + (takeOver && canTap ? "/bare" : "/bare?mode=look"))!,
                                              flipped: flipped, title: m.targetName)
                    }
                    .controlSize(.small)
                    .help("Show the device's screen full screen (Esc leaves full screen). Clicks there tap the device only while Take over is on.")
                }
                if device != nil {
                    Button(flipped ? "Rotate back" : "Rotate", systemImage: "rotate.right", action: toggleFlip)
                        .controlSize(.small)
                        .help("Turn the picture here upside down. Only this view turns: the device's own screen stays as it is.")
                }
            }
            if let base {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(.black)
                    if reachable {
                        MirrorWeb(url: URL(string: base + (takeOver && canTap ? "/bare" : "/bare?mode=look"))!, flipped: flipped)
                    } else {
                        Text("iPhone Mirror 2 isn't showing \(m.targetName). Press Play, or open it in iPhone Mirror 2.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(20)
                    }
                }
                .aspectRatio(size, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(takeOver && canTap ? accent : .white.opacity(0.12), lineWidth: takeOver && canTap ? 2 : 1))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                Text(statusLine).font(.callout.monospacedDigit()).foregroundStyle(health?.failed == true || !reachable ? .orange : .secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Toggle("Take over", isOn: $takeOver).toggleStyle(.switch)
                        .help("On: your clicks and trackpad become touches on the device. Off: watch only.")
                    Spacer()
                    Button(controlButtonTitle, systemImage: health?.control == true ? "hand.raised.slash" : "hand.raised") {
                        if health?.control == true {
                            if m.running { confirmOff = true } else { sendControl(false) }
                        } else { sendControl(true) }
                    }
                    .disabled(!reachable || health == nil || askingControl != nil || health?.connecting == true)
                }
                Text(takeOverNote).font(.caption).foregroundStyle(takeOver && !canTap ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.35))
                    Text(m.target == Model.apple
                         ? "The screen shows here for a device played through iPhone Mirror 2. The fallback, this Mac's iPhone Mirroring, has its own window."
                         : "Pick an iPhone or iPad in \"Plays on\" to see its screen here.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(20)
                }
            }
        }
        .frame(width: 340)
        .confirmationDialog("Turn Control off on \(m.targetName)?", isPresented: $confirmOff) {
            Button("Turn Control off", role: .destructive) { sendControl(false) }
        } message: {
            Text("Clash Hands is playing there. With Control off its taps stop working until Control is on again.")
        }
        // follow the device picker: a new target resets Take over and starts its own /health loop
        .task(id: m.target) {
            takeOver = false; health = nil; askingControl = nil; reachable = true
            guard let base else { return }
            if let s = await MirrorHealth.size(base) { size = s }
            while !Task.isCancelled {
                let h = await MirrorHealth.read(base)
                if Task.isCancelled { return }
                reachable = h != nil; health = h
                if let want = askingControl, let h, h.control == want, !h.connecting { askingControl = nil }
                try? await Task.sleep(nanoseconds: askingControl == nil ? 3_000_000_000 : 1_500_000_000)
            }
        }
    }

    private var controlButtonTitle: String {
        if health?.connecting == true || askingControl == true { return "Turning Control on…" }
        if askingControl == false { return "Turning Control off…" }
        return health?.control == true ? "Control off" : "Control on"
    }

    /// One plain line, e.g. "Control on · unlocked · streaming".
    private var statusLine: String {
        guard reachable else { return "No answer from iPhone Mirror 2 on port \(device.map { Model.port($0) } ?? 0)" }
        guard let h = health else { return "Reading the device…" }
        if h.connecting { return "Turning Control on…" }
        var parts: [String] = []
        if h.control {
            parts.append(h.up ? "Control on" : "Control on · not answering")
            if let l = h.locked { parts.append(l ? "locked" : "unlocked") }
            if h.up { parts.append(h.stream ? "streaming" : "no picture from Control") }
        } else {
            parts.append(h.failed ? "Control didn't start" : "Control off")
        }
        if h.lookError == "needs_trust" { parts.append("the device needs to trust this Mac") }
        else if !h.control || !h.stream { parts.append(h.look ? "picture on" : "no picture yet") }
        return parts.joined(separator: " · ")
    }

    private var takeOverNote: String {
        if !takeOver { return "Watching only: clicks on the screen do nothing." }
        if !canTap { return health?.control == true ? "Control is on but the device isn't answering yet, so clicks do nothing." : "Control is off, so clicks can't reach the device. Turn Control on to take over." }
        return m.running ? "Your clicks are touches on the device, while Clash Hands is playing there too." : "Your clicks are touches on the device. Drag = swipe, trackpad = flick, typing goes to it."
    }

    private func sendControl(_ on: Bool) {
        guard let base else { return }
        askingControl = on
        var r = URLRequest(url: URL(string: base + "/control")!, timeoutInterval: 8)
        r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["on": on])
        Task { @MainActor in
            if (try? await URLSession.shared.data(for: r)) == nil {
                askingControl = nil
                m.say("iPhone Mirror 2 didn't take the Control \(on ? "on" : "off") ask for \(m.targetName).")
            } else {
                m.say("Asked iPhone Mirror 2 to turn Control \(on ? "on" : "off") on \(m.targetName).")
            }
        }
    }
}

/// GET /health of a device's iPhone Mirror 2 server.
struct MirrorHealth {
    var control = false, up = false, stream = false, look = false, connecting = false, failed = false
    var locked: Bool? = nil
    var lookError: String? = nil

    static func read(_ base: String) async -> MirrorHealth? {
        guard let j = await json(base + "/health", timeout: 6) else { return nil }
        var h = MirrorHealth()
        h.control = j["control"] as? Bool ?? false; h.up = j["up"] as? Bool ?? false
        h.stream = j["stream"] as? Bool ?? false; h.look = j["look"] as? Bool ?? false
        h.connecting = j["connecting"] as? Bool ?? false; h.failed = j["failed"] as? Bool ?? false
        h.locked = j["locked"] as? Bool; h.lookError = j["look_error"] as? String
        return h
    }
    /// GET /size: the device screen in points, for the panel's shape.
    static func size(_ base: String) async -> CGSize? {
        guard let j = await json(base + "/size", timeout: 6), let w = j["width"] as? Double, let h = j["height"] as? Double, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }
    private static func json(_ url: String, timeout: TimeInterval) async -> [String: Any]? {
        guard let u = URL(string: url), let (d, _) = try? await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: timeout)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
}

/// The server's page in a web view. Loads again only when the address changes (Watch ↔ Take over, or a new device).
struct MirrorWeb: NSViewRepresentable {
    let url: URL
    var flipped = false
    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: URL?
        var flipped = false
        func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) { MirrorWeb.applyFlip(w, flipped) }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    /// Rotate, view only: CSS turns the picture 180°, and while turned every real click, drag and trackpad flick is
    /// mirrored about the picture's centre (flicks reversed) before the page's own input code reads it, so a touch still
    /// lands where you clicked on the picture. Nothing about the device's orientation changes.
    static let flipScript = """
    (function(){
      const st=document.createElement('style');
      st.textContent='body.cr-flip #v{transform:rotate(180deg)}';
      document.head.appendChild(st);
      window.__crFlip=false;
      window.__crSetFlip=function(b){window.__crFlip=!!b;document.body.classList.toggle('cr-flip',!!b);};
      function centre(){const v=document.getElementById('v');if(!v)return null;const r=v.getBoundingClientRect();return [r.left+r.width/2,r.top+r.height/2];}
      function mirror(e){
        if(!window.__crFlip||!e.isTrusted)return;
        const c=centre();if(!c)return;
        e.stopImmediatePropagation();e.preventDefault();
        const o={bubbles:true,cancelable:true,clientX:2*c[0]-e.clientX,clientY:2*c[1]-e.clientY,screenX:e.screenX,screenY:e.screenY,
                 button:e.button,buttons:e.buttons,altKey:e.altKey,shiftKey:e.shiftKey,ctrlKey:e.ctrlKey,metaKey:e.metaKey};
        let n;
        if(e.type==='wheel'){o.deltaX=-e.deltaX;o.deltaY=-e.deltaY;o.deltaMode=e.deltaMode;n=new WheelEvent('wheel',o);}
        else n=new MouseEvent(e.type,o);
        (e.target||document).dispatchEvent(n);
      }
      for(const t of ['mousedown','mousemove','mouseup','wheel']) window.addEventListener(t,mirror,{capture:true,passive:false});
    })();
    """
    static func applyFlip(_ w: WKWebView, _ b: Bool) { w.evaluateJavaScript("window.__crSetFlip && window.__crSetFlip(\(b))") }
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addUserScript(WKUserScript(source: MirrorWeb.flipScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = context.coordinator
        w.allowsBackForwardNavigationGestures = false
        w.allowsMagnification = false
        w.underPageBackgroundColor = .black
        return w
    }
    func updateNSView(_ w: WKWebView, context: Context) {
        if context.coordinator.flipped != flipped { context.coordinator.flipped = flipped; MirrorWeb.applyFlip(w, flipped) }
        guard context.coordinator.loaded != url else { return }
        context.coordinator.loaded = url
        w.load(URLRequest(url: url))
    }
    static func dismantleNSView(_ w: WKWebView, coordinator: Coordinator) {
        w.stopLoading(); w.loadHTMLString("", baseURL: nil)       // close the picture stream when the panel goes
    }
}

/// The device's screen in its own full-screen window (Isidro, Dec 19 2026: "give me fulllscreen of the ipad mirror").
/// The same page as the panel (Watch, or Take over when it was on), letterboxed to the device's shape on black.
/// Esc leaves full screen; closing the window closes its picture stream.
@MainActor enum FullScreenMirror {
    private static var window: NSWindow?
    private static var closeObserver: NSObjectProtocol?
    static func show(url: URL, flipped: Bool, title: String) {
        if let w = window { w.close() }
        let host = NSHostingView(rootView: MirrorWeb(url: url, flipped: flipped).background(Color.black).ignoresSafeArea())
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 1180),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = title + " — Clash Hands"
        w.contentView = host
        w.backgroundColor = .black
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.fullScreenPrimary]
        w.center(); w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        w.toggleFullScreen(nil)
        if let o = closeObserver { NotificationCenter.default.removeObserver(o) }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { w.contentView = nil; window = nil }       // tears the web view down: stream closed
        }
        window = w
    }
}
