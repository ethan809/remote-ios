import SwiftUI
import ReplayKit
import Network
import CoreImage
import UIKit

@main struct RemoteIOS: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

final class Session: ObservableObject {
    @Published var status = "Stopped"
    @Published var count = 0
    @Published var touch = CGPoint(x: 0.5, y: 0.5)
    @Published var address = ""
    private let queue = DispatchQueue(label: "remote.lan")
    private let context = CIContext()
    private var listener: NWListener?
    private var jpeg = Data()
    private var last = Date.distantPast
    private var token = ""
    private var active = false
    private let frameGate = DispatchSemaphore(value: 1)

    func start() {
        let code = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        address = "http://" + (Self.wifiAddress() ?? "YOUR-IP") + ":8765/?key=" + code
        status = "Starting capture"
        queue.async {
            do {
                self.token = code
                self.active = true
                let listener = try NWListener(using: .tcp, on: 8765)
                self.listener = listener
                listener.newConnectionHandler = { [weak self] connection in
                    guard let self else { connection.cancel(); return }
                    connection.start(queue: self.queue)
                    self.receive(connection, buffer: Data())
                }
                listener.stateUpdateHandler = { [weak self] state in
                    if case .failed(let error) = state {
                        DispatchQueue.main.async { self?.status = error.localizedDescription; self?.stop() }
                    }
                }
                listener.start(queue: self.queue)
            } catch {
                self.active = false
                DispatchQueue.main.async { self.status = error.localizedDescription; self.stop() }
            }
        }
        RPScreenRecorder.shared().startCapture(handler: { [weak self] buffer, type, error in
            guard let self, type == .video, error == nil, let pixel = CMSampleBufferGetImageBuffer(buffer) else { return }
            guard self.frameGate.wait(timeout: .now()) == .success else { return }
            self.queue.async {
                defer { self.frameGate.signal() }
                guard self.active, Date().timeIntervalSince(self.last) >= 1.0 / 60.0 else { return }
                self.last = Date()
                let image = CIImage(cvPixelBuffer: pixel)
                let scale = min(1, 720 / max(image.extent.width, image.extent.height))
                let resized = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                if let cg = self.context.createCGImage(resized, from: resized.extent),
                   let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.45) { self.jpeg = data }
            }
        }, completionHandler: { [weak self] error in
            DispatchQueue.main.async {
                if let error { self?.stop(); self?.status = error.localizedDescription }
                else { self?.status = "Sharing in-app screen" }
            }
        })
    }

    func stop() {
        queue.async {
            self.active = false
            self.listener?.cancel()
            self.listener = nil
            self.jpeg = Data()
            self.token = ""
        }
        if RPScreenRecorder.shared().isRecording { RPScreenRecorder.shared().stopCapture { _ in } }
        address = ""
        status = "Stopped"
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self, error == nil, self.active else { c.cancel(); return }
            var b = buffer
            if let data { b.append(data) }
            guard b.count <= 16384 else { c.cancel(); return }
            if let request = String(data: b, encoding: .utf8), request.contains("\r\n\r\n") {
                self.respond(c, request)
            } else if done { c.cancel() }
            else { self.receive(c, buffer: b) }
        }
    }

    private func respond(_ c: NWConnection, _ request: String) {
        let parts = request.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
        guard parts.count == 3, let url = URLComponents(string: String(parts[1])),
              url.queryItems?.first(where: { $0.name == "key" })?.value == token else {
            send(c, "403 Forbidden", "text/plain", Data("Invalid session".utf8)); return
        }
        switch (String(parts[0]), url.path) {
        case ("GET", "/"):
            send(c, "200 OK", "text/html; charset=utf-8", Data(Self.page.utf8))
        case ("GET", "/frame"):
            send(c, jpeg.isEmpty ? "503 Service Unavailable" : "200 OK", "image/jpeg", jpeg)
        case ("POST", "/touch"):
            let items = url.queryItems ?? []
            guard let x = Double(items.first(where: {$0.name == "x"})?.value ?? ""),
                  let y = Double(items.first(where: {$0.name == "y"})?.value ?? ""),
                  x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
                send(c, "400 Bad Request", "text/plain", Data()); return
            }
            DispatchQueue.main.async { self.touch = CGPoint(x: x, y: y) }
            send(c, "200 OK", "text/plain", Data("OK".utf8))
        case ("POST", "/tap"):
            DispatchQueue.main.async { self.count += 1 }
            send(c, "200 OK", "text/plain", Data("OK".utf8))
        default: send(c, "404 Not Found", "text/plain", Data())
        }
    }

    private func send(_ c: NWConnection, _ status: String, _ type: String, _ data: Data) {
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n".utf8)
        response.append(data)
        c.send(content: response, completion: .contentProcessed { _ in c.cancel() })
    }

    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var cursor = list
        while let item = cursor {
            defer { cursor = item.pointee.ifa_next }
            let interface = item.pointee
            guard String(cString: interface.ifa_name) == "en0",
                  let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { return String(cString: host) }
        }
        return nil
    }

    static let page = """
    <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><title>Remote iOS</title>
    <style>body{background:#10141c;color:white;font:16px system-ui;text-align:center}img{max-width:95vw;max-height:75vh;border-radius:20px}button{padding:14px;border:0;border-radius:12px;margin:12px}</style>
    <h1>Remote iOS</h1><p>In-app screen preview</p><img id="screen" alt="Waiting for frames"><br><button id="tap">Tap demo button</button><p id="status"></p>
    <script>
    const key=new URLSearchParams(location.search).get('key'), q='?key='+encodeURIComponent(key);
    const img=document.getElementById('screen'), status=document.getElementById('status');
    async function loop(){try{const r=await fetch('/frame'+q,{cache:'no-store'});if(r.ok){const old=img.src;img.src=URL.createObjectURL(await r.blob());if(old.startsWith('blob:'))URL.revokeObjectURL(old);status.textContent='Connected';}else status.textContent='Waiting for capture';}catch{status.textContent='Disconnected';}setTimeout(loop,0);}
    img.style.touchAction='none'; let lastTouch=0;
    function touch(e){const r=img.getBoundingClientRect();const x=Math.max(0,Math.min(1,(e.clientX-r.left)/r.width)),y=Math.max(0,Math.min(1,(e.clientY-r.top)/r.height));fetch('/touch'+q+'&x='+x+'&y='+y,{method:'POST'}).catch(()=>{});}
    img.onpointerdown=e=>{img.setPointerCapture(e.pointerId);touch(e);};
    img.onpointermove=e=>{if(e.buttons && performance.now()-lastTouch>33){lastTouch=performance.now();touch(e);}};
    document.getElementById('tap').onclick=()=>fetch('/tap'+q,{method:'POST'});loop();
    </script>
    """
}

struct ContentView: View {
    @StateObject private var session = Session()
    @Environment(\.scenePhase) private var phase
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "display").font(.system(size: 60))
            Text("Remote iOS").font(.largeTitle.bold())
            Text(session.status)
            if session.address.isEmpty {
                Button("Start sharing") { session.start() }.buttonStyle(.borderedProminent)
            } else {
                ShareLink(item: session.address) { Label("Share browser link", systemImage: "square.and.arrow.up") }
                Text(session.address).font(.caption).textSelection(.enabled)
                Button("Stop sharing", role: .destructive) { session.stop() }.buttonStyle(.bordered)
            }
            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 16).fill(Color.blue.opacity(0.15))
                    Circle().fill(Color.blue).frame(width: 24,height: 24)
                        .position(x: session.touch.x * geo.size.width, y: session.touch.y * geo.size.height)
                }
            }.frame(height: 110)
            Button("Demo taps: \(session.count)") { session.count += 1 }.buttonStyle(.bordered)
            Text("Only this app can be controlled. Use trusted Wi-Fi.").font(.footnote)
        }.padding().onChange(of: phase) { _, value in if value == .background { session.stop() } }
    }
}
