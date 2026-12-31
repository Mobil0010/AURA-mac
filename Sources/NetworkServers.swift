import Foundation
import AppKit
import CoreImage
import Darwin

// MARK: - Network Helpers (Local Wi-Fi IPv4 + Constant-Time Compare + QR Code)

enum LanNetwork {
    static func localIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let sa = current.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    let name = String(cString: current.pointee.ifa_name)
                    if name == "en0" { return ip }
                    if name.hasPrefix("en") && fallback == nil { fallback = ip }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return fallback
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }

    static func configureClientSocket(_ fd: Int32, timeoutSec: Int = 10) {
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutSec, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    @discardableResult
    static func sendAll(_ fd: Int32, pointer: UnsafeRawPointer, count: Int) -> Bool {
        var sentTotal = 0
        while sentTotal < count {
            let n = send(fd, pointer.advanced(by: sentTotal), count - sentTotal, 0)
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if n == 0 { return false }
            sentTotal += n
        }
        return true
    }

    @discardableResult
    static func sendAll(_ fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { ptr -> Bool in
            guard let base = ptr.baseAddress else { return true }
            return sendAll(fd, pointer: base, count: data.count)
        }
    }

    static func recvHeaders(_ fd: Int32, maxBytes: Int = 16384) -> String? {
        var collected = Data()
        collected.reserveCapacity(1024)
        var buf = [UInt8](repeating: 0, count: 2048)
        let separator = Data([13, 10, 13, 10]) // \r\n\r\n
        while collected.count < maxBytes {
            let toRead = min(buf.count, maxBytes - collected.count)
            let n = recv(fd, &buf, toRead, 0)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            collected.append(contentsOf: buf[0..<n])
            if collected.range(of: separator) != nil { break }
        }
        guard !collected.isEmpty else { return nil }
        return String(data: collected, encoding: .utf8)
    }

    static func qrImage(for text: String, size: CGFloat = 180) -> NSImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaleX = size / output.extent.size.width
        let scaleY = size / output.extent.size.height
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

// MARK: - Opt-In Wi-Fi Browser Remote Server (port of Android RemoteServer.java)

final class RemoteControlServer: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var remoteLink: String = ""
    @Published var port: UInt16 = 0

    private var serverSocket: Int32 = -1
    private var token: String = ""
    private var runningFlag: Bool = false
    private let stateLock = NSLock()
    private let queue = DispatchQueue(label: "dev.aura.macos.remote", attributes: .concurrent)

    var statusProvider: (() -> [String: Any])?
    var artworkProvider: (() -> (data: Data, mime: String)?)?
    var commandHandler: ((String) -> Void)?

    private var isAccepting: Bool {
        stateLock.lock()
        let r = runningFlag
        stateLock.unlock()
        return r
    }

    func start() {
        guard !isRunning else { return }
        let bytes = (0..<24).map { _ in UInt8.random(in: 0...255) }
        let newToken = bytes.map { String(format: "%02x", $0) }.joined()

        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = INADDR_ANY

        let boundOK = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard boundOK == 0, listen(sock, 8) == 0 else {
            close(sock)
            return
        }

        var local = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(sock, $0, &len)
            }
        }
        let localPort = UInt16(bigEndian: local.sin_port)
        stateLock.lock()
        token = newToken
        serverSocket = sock
        runningFlag = true
        stateLock.unlock()
        port = localPort
        isRunning = true
        let host = LanNetwork.localIPv4() ?? "127.0.0.1"
        remoteLink = "http://\(host):\(localPort)/#\(newToken)"

        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let self, self.isAccepting {
                let client = accept(sock, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    break
                }
                LanNetwork.configureClientSocket(client, timeoutSec: 5)
                self.queue.async { self.handle(client: client, expectedPort: localPort, expectedToken: newToken) }
            }
        }
    }

    func stop() {
        stateLock.lock()
        runningFlag = false
        let fd = serverSocket
        serverSocket = -1
        stateLock.unlock()
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        if Thread.isMainThread {
            isRunning = false
            remoteLink = ""
            port = 0
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.isRunning = false
                self?.remoteLink = ""
                self?.port = 0
            }
        }
    }

    deinit { stop() }

    private func handle(client: Int32, expectedPort: UInt16, expectedToken: String) {
        defer { close(client) }
        guard let raw = LanNetwork.recvHeaders(client, maxBytes: 8192) else { return }

        let lines = raw.components(separatedBy: "\r\n")
        guard let first = lines.first else { return }
        let parts = first.split(separator: " ").map(String.init)
        guard parts.count == 3 else { return }
        let method = parts[0]
        let path = parts[1]

        var auth = ""
        var origin = ""
        var contentLength = 0
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if k == "authorization" { auth = v }
                else if k == "origin" { origin = v }
                else if k == "content-length" {
                    guard let cl = Int(v), cl >= 0 else {
                        reply(client, code: 400, type: "text/plain", body: "잘못된 요청")
                        return
                    }
                    contentLength = cl
                }
            }
        }

        if method == "GET" && path == "/" {
            reply(client, code: 200, type: "text/html; charset=utf-8", body: Self.remoteHTML)
            return
        }

        guard LanNetwork.constantTimeEquals(auth, "Bearer \(expectedToken)") else {
            reply(client, code: 403, type: "text/plain; charset=utf-8", body: "인증이 필요합니다")
            return
        }

        if !origin.isEmpty {
            let localIP = LanNetwork.localIPv4() ?? "127.0.0.1"
            let allowed1 = "http://\(localIP):\(expectedPort)"
            let allowed2 = "http://127.0.0.1:\(expectedPort)"
            let allowed3 = "http://localhost:\(expectedPort)"
            if origin != allowed1 && origin != allowed2 && origin != allowed3 {
                reply(client, code: 403, type: "text/plain; charset=utf-8", body: "잘못된 출처")
                return
            }
        }

        if method == "GET" && path == "/status" {
            var dict: [String: Any] = [:]
            if Thread.isMainThread {
                dict = statusProvider?() ?? [:]
            } else {
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { [weak self] in
                    dict = self?.statusProvider?() ?? [:]
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 1.5)
            }
            let json = (try? JSONSerialization.data(withJSONObject: dict)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            reply(client, code: 200, type: "application/json", body: json)
            return
        }

        if method == "GET" && path == "/artwork" {
            var art: (data: Data, mime: String)?
            if Thread.isMainThread {
                art = artworkProvider?()
            } else {
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { [weak self] in
                    art = self?.artworkProvider?()
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 1.5)
            }
            if let art, !art.data.isEmpty {
                replyData(client, code: 200, type: art.mime, bodyData: art.data)
            } else {
                reply(client, code: 404, type: "text/plain; charset=utf-8", body: "앨범아트 없음")
            }
            return
        }

        guard method == "POST" && path.hasPrefix("/command/") && contentLength == 0 else {
            reply(client, code: 400, type: "text/plain; charset=utf-8", body: "잘못된 요청")
            return
        }

        var cmd = String(path.dropFirst("/command/".count))
        if cmd.hasPrefix("seek/") {
            let msStr = String(cmd.dropFirst("seek/".count))
            guard let ms = Int64(msStr), ms >= 0, ms <= 604_800_000 else {
                reply(client, code: 400, type: "text/plain", body: "invalid seek")
                return
            }
            cmd = "seek:\(ms)"
        } else if cmd.hasPrefix("volume/") {
            let volStr = String(cmd.dropFirst("volume/".count))
            guard let pct = Int(volStr), pct >= 0, pct <= 100 else {
                reply(client, code: 400, type: "text/plain", body: "invalid volume")
                return
            }
            cmd = "volume:\(pct)"
        } else if !["play", "pause", "toggle", "next", "previous", "shuffle", "repeat"].contains(cmd) {
            reply(client, code: 404, type: "text/plain; charset=utf-8", body: "없는 명령")
            return
        }

        DispatchQueue.main.async { self.commandHandler?(cmd) }
        reply(client, code: 200, type: "application/json", body: "{}")
    }

    private func reply(_ fd: Int32, code: Int, type: String, body: String) {
        replyData(fd, code: code, type: type, bodyData: Data(body.utf8))
    }

    private func replyData(_ fd: Int32, code: Int, type: String, bodyData: Data) {
        let header = "HTTP/1.1 \(code) Response\r\nContent-Type: \(type)\r\nContent-Length: \(bodyData.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'self'; img-src 'self' blob: data:; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'\r\nConnection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(bodyData)
        _ = LanNetwork.sendAll(fd, data: full)
    }

    private static let remoteHTML = """
    <!doctype html>
    <html lang="ko">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    <meta name="theme-color" content="#0e1513">
    <title>AURA Remote</title>
    <style>
      :root{--bg:#0e1513;--card:rgba(24,35,31,.66);--border:rgba(184,230,204,.16);--mint:#9ce2b6;--mint2:#b8e6cc;--ink:#f2f7f4;--muted:rgba(242,247,244,.62);--on-mint:#12281c;--err:#ff8e84}
      *{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
      body{margin:0;min-height:100dvh;display:flex;align-items:center;justify-content:center;padding:20px;font:15px -apple-system,BlinkMacSystemFont,'SF Pro Display',system-ui,sans-serif;color:var(--ink);background:radial-gradient(circle at 18% 12%,rgba(156,226,182,.22),transparent 46%),radial-gradient(circle at 84% 88%,rgba(184,230,204,.16),transparent 48%),linear-gradient(150deg,#0b1210 0%,#121d19 52%,#0c1411 100%);overflow-x:hidden}
      .shell{width:100%;max-width:410px;background:var(--card);backdrop-filter:blur(28px) saturate(140%);-webkit-backdrop-filter:blur(28px) saturate(140%);border:1px solid var(--border);border-radius:30px;padding:24px 22px 22px;box-shadow:0 24px 60px rgba(0,0,0,.48),inset 0 1px 0 rgba(255,255,255,.12)}
      .top{display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:18px}
      .brand{display:flex;align-items:center;gap:8px;font-weight:700;letter-spacing:.06em;font-size:12px;color:var(--mint2)}
      .dot{width:8px;height:8px;border-radius:50%;background:var(--mint);box-shadow:0 0 10px var(--mint)}
      .badge{font-size:11px;font-weight:600;color:var(--mint2);background:rgba(156,226,182,.14);border:1px solid rgba(156,226,182,.26);padding:4px 10px;border-radius:999px;max-width:66%;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
      .art-wrap{position:relative;width:100%;aspect-ratio:1/1;border-radius:22px;overflow:hidden;background:linear-gradient(145deg,rgba(156,226,182,.14),rgba(18,30,26,.9));border:1px solid rgba(255,255,255,.08);box-shadow:0 18px 40px rgba(0,0,0,.44);margin-bottom:20px;display:flex;align-items:center;justify-content:center}
      .art-wrap img{width:100%;height:100%;object-fit:cover;display:none;transition:transform .45s cubic-bezier(.22,1,.36,1)}
      .art-wrap.playing img{transform:scale(1)}
      .art-wrap:not(.playing) img{transform:scale(.97)}
      .art-placeholder{display:flex;flex-direction:column;align-items:center;gap:8px;color:rgba(184,230,204,.55);font-size:13px}
      .meta{margin-bottom:16px}
      h1{margin:0 0 4px;font-size:21px;font-weight:700;line-height:1.25;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden}
      .artist{margin:0;font-size:14px;font-weight:500;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
      .album{margin:3px 0 0;font-size:12px;color:rgba(242,247,244,.42);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
      .seek-box{margin-bottom:18px}
      input[type=range]{-webkit-appearance:none;appearance:none;width:100%;height:5px;border-radius:999px;background:rgba(255,255,255,.15);outline:none;cursor:pointer}
      input[type=range]::-webkit-slider-thumb{-webkit-appearance:none;width:15px;height:15px;border-radius:50%;background:var(--mint2);box-shadow:0 2px 8px rgba(0,0,0,.4);border:0}
      input[type=range]::-moz-range-thumb{width:15px;height:15px;border-radius:50%;background:var(--mint2);border:0}
      .times{display:flex;justify-content:space-between;font-size:11px;font-variant-numeric:tabular-nums;color:var(--muted);margin-top:7px}
      .controls{display:flex;align-items:center;justify-content:space-between;gap:8px;margin-bottom:18px}
      .btn{border:0;border-radius:50%;background:rgba(255,255,255,.08);color:var(--ink);width:44px;height:44px;display:inline-flex;align-items:center;justify-content:center;cursor:pointer;transition:transform .12s ease,background .18s ease,color .18s ease}
      .btn:active{transform:scale(.9)}
      .btn.sm{width:38px;height:38px;color:var(--muted);background:rgba(255,255,255,.05)}
      .btn.sm.on{color:var(--mint2);background:rgba(156,226,182,.2)}
      .btn.main{width:64px;height:64px;background:linear-gradient(145deg,var(--mint2),var(--mint));color:var(--on-mint);box-shadow:0 10px 26px rgba(156,226,182,.32)}
      .vol{display:flex;align-items:center;gap:10px;padding:10px 14px;border-radius:16px;background:rgba(255,255,255,.05);border:1px solid rgba(255,255,255,.06)}
      .vol svg{flex:0 0 auto;color:var(--muted)}
      .vol-val{font-size:11px;font-variant-numeric:tabular-nums;color:var(--muted);min-width:32px;text-align:right}
      #error{margin:12px 0 0;min-height:16px;font-size:12px;color:var(--err);text-align:center}
      svg{width:20px;height:20px;fill:currentColor}
      .btn.main svg{width:26px;height:26px}
      .btn.sm svg{width:17px;height:17px}
    </style>
    </head>
    <body>
    <main class="shell">
      <div class="top">
        <div class="brand"><span class="dot"></span>AURA REMOTE</div>
        <div class="badge" id="badge">연결 중…</div>
      </div>
      <div class="art-wrap" id="artWrap">
        <img id="art" alt="앨범아트">
        <div class="art-placeholder" id="artPh">
          <svg viewBox="0 0 24 24" style="width:42px;height:42px"><path d="M12 3v10.55A4 4 0 1 0 14 17V7h4V3h-6z"/></svg>
          <span>AURA Audio</span>
        </div>
      </div>
      <div class="meta">
        <h1 id="title">연결 중…</h1>
        <p class="artist" id="artist">같은 Wi-Fi에서 AURA와 연결하고 있습니다</p>
        <p class="album" id="album"></p>
      </div>
      <div class="seek-box">
        <input id="seek" type="range" min="0" max="1" value="0" aria-label="재생 위치">
        <div class="times"><span id="tPos">0:00</span><span id="tDur">0:00</span></div>
      </div>
      <div class="controls">
        <button class="btn sm" id="bShuf" data-c="shuffle" aria-label="셔플"><svg viewBox="0 0 24 24"><path d="M10.59 9.17 5.41 4 4 5.41l5.17 5.17 1.42-1.41zM14.5 4l2.04 2.04L4 18.59 5.41 20 17.96 7.46 20 9.5V4h-5.5zm.33 9.41-1.41 1.41 3.13 3.13L14.5 20H20v-5.5l-2.04 2.04-3.13-3.13z"/></svg></button>
        <button class="btn" data-c="previous" aria-label="이전 곡"><svg viewBox="0 0 24 24"><path d="M6 6h2v12H6zm3.5 6 8.5 6V6z"/></svg></button>
        <button class="btn main" id="bPlay" data-c="toggle" aria-label="재생 또는 일시정지"><svg id="iPlay" viewBox="0 0 24 24"><path d="M8 5v14l11-7z"/></svg></button>
        <button class="btn" data-c="next" aria-label="다음 곡"><svg viewBox="0 0 24 24"><path d="M6 18l8.5-6L6 6v12zM16 6v12h2V6h-2z"/></svg></button>
        <button class="btn sm" id="bRep" data-c="repeat" aria-label="반복"><svg id="iRep" viewBox="0 0 24 24"><path d="M7 7h10v3l4-4-4-4v3H5v6h2V7zm10 10H7v-3l-4 4 4 4v-3h12v-6h-2v4z"/></svg></button>
      </div>
      <div class="vol">
        <svg viewBox="0 0 24 24" style="width:18px;height:18px"><path d="M3 9v6h4l5 5V4L7 9H3zm13.5 3A4.5 4.5 0 0 0 14 7.97v8.05c1.48-.73 2.5-2.25 2.5-4.02z"/></svg>
        <input id="vol" type="range" min="0" max="100" value="100" aria-label="음량">
        <span class="vol-val" id="vVal">100%</span>
      </div>
      <p id="error"></p>
    </main>
    <script>
    const token=location.hash.slice(1)||sessionStorage.getItem('auraToken')||'';
    sessionStorage.setItem('auraToken',token);
    history.replaceState(null,'',location.pathname);
    const headers={Authorization:'Bearer '+token};
    const seek=document.getElementById('seek'),vol=document.getElementById('vol'),vVal=document.getElementById('vVal');
    const art=document.getElementById('art'),artPh=document.getElementById('artPh'),artWrap=document.getElementById('artWrap');
    let draggingSeek=false,draggingVol=false,lastArtKey='',artBlobUrl='';
    function fmt(ms){const s=Math.max(0,Math.floor((ms||0)/1000));const m=Math.floor(s/60);const r=s%60;return m+':'+(r<10?'0':'')+r;}
    function paintRange(el){const min=+el.min||0,max=+el.max||1,val=+el.value||0;const p=Math.max(0,Math.min(100,((val-min)/(Math.max(1,max-min)))*100));el.style.background=`linear-gradient(90deg,#9ce2b6 ${p}%,rgba(255,255,255,.15) ${p}%)`;}
    seek.onpointerdown=()=>draggingSeek=true;
    seek.oninput=()=>{document.getElementById('tPos').textContent=fmt(seek.value);paintRange(seek);};
    seek.onchange=async()=>{try{await fetch('/command/seek/'+Math.round(Number(seek.value)),{method:'POST',headers});}finally{draggingSeek=false;setTimeout(status,180);}};
    vol.onpointerdown=()=>draggingVol=true;
    vol.oninput=()=>{vVal.textContent=vol.value+'%';paintRange(vol);};
    vol.onchange=async()=>{try{await fetch('/command/volume/'+Math.round(Number(vol.value)),{method:'POST',headers});}finally{draggingVol=false;}};
    async function loadArt(key){
      if(key===lastArtKey)return;
      lastArtKey=key;
      if(!key){art.style.display='none';artPh.style.display='flex';return;}
      try{
        const r=await fetch('/artwork',{headers});
        if(!r.ok)throw 0;
        const b=await r.blob();
        if(artBlobUrl)URL.revokeObjectURL(artBlobUrl);
        artBlobUrl=URL.createObjectURL(b);
        art.src=artBlobUrl;art.style.display='block';artPh.style.display='none';
      }catch(_){art.style.display='none';artPh.style.display='flex';}
    }
    async function status(){
      try{
        const r=await fetch('/status',{headers});
        if(!r.ok)throw Error('연결 또는 인증을 확인해 주세요.');
        const s=await r.json();
        document.getElementById('title').textContent=s.title||'재생 중인 곡이 없습니다.';
        document.getElementById('artist').textContent=s.artist||'';
        document.getElementById('album').textContent=s.album||'';
        document.getElementById('badge').textContent=s.badge||s.source||'AURA';
        artWrap.classList.toggle('playing',!!s.playing);
        document.getElementById('iPlay').innerHTML=s.playing
          ?'<path d="M6 19h4V5H6v14zm8-14v14h4V5h-4z"/>'
          :'<path d="M8 5v14l11-7z"/>';
        document.getElementById('bShuf').classList.toggle('on',!!s.shuffle);
        const rep=s.repeat||'off';
        document.getElementById('bRep').classList.toggle('on',rep!=='off');
        document.getElementById('iRep').innerHTML=rep==='one'
          ?'<path d="M7 7h10v3l4-4-4-4v3H5v6h2V7zm10 10H7v-3l-4 4 4 4v-3h12v-6h-2v4zm-4-2V9h-1l-2 1v1h1.5v4H13z"/>'
          :'<path d="M7 7h10v3l4-4-4-4v3H5v6h2V7zm10 10H7v-3l-4 4 4 4v-3h12v-6h-2v4z"/>';
        if(!draggingSeek){
          seek.max=Math.max(1,s.duration||0);
          seek.value=Math.min(seek.max,s.position||0);
          document.getElementById('tPos').textContent=fmt(s.position);
          document.getElementById('tDur').textContent=fmt(s.duration);
          paintRange(seek);
        }
        if(!draggingVol&&typeof s.volume==='number'){
          vol.value=Math.round(Math.max(0,Math.min(100,s.volume*100)));
          vVal.textContent=vol.value+'%';
          paintRange(vol);
        }
        loadArt(s.hasArt?(s.artKey||''):'');
        document.getElementById('error').textContent=s.error||'';
      }catch(e){document.getElementById('error').textContent=e.message;}
    }
    document.querySelectorAll('button[data-c]').forEach(b=>b.onclick=async()=>{
      try{
        const r=await fetch('/command/'+b.dataset.c,{method:'POST',headers});
        if(!r.ok)throw Error('명령 전송에 실패했습니다.');
        setTimeout(status,160);
      }catch(e){document.getElementById('error').textContent=e.message;}
    });
    status();setInterval(status,1200);
    </script>
    </body>
    </html>
    """
}

// MARK: - LAN HTTP Range Media Relay Server & UPnP/DLNA Controller

final class DlnaManager: ObservableObject {
    @Published var devices: [DlnaDevice] = []
    @Published var activeDevice: DlnaDevice?
    @Published var isSearching: Bool = false
    @Published var statusMessage: String = ""

    private var relaySocket: Int32 = -1
    private var relayPort: UInt16 = 0
    private var relaySecret: String = ""
    private var hostedFiles: [String: (url: URL, mime: String, owned: Bool)] = [:]
    private var hostedOrder: [String] = []
    private let lock = NSLock()
    private let relayQueue = DispatchQueue(label: "dev.aura.macos.dlna-relay", attributes: .concurrent)

    deinit { stopRelay() }

    private func ensureRelayStarted() throws {
        lock.lock()
        if relaySocket >= 0 {
            lock.unlock()
            return
        }
        lock.unlock()
        let secret = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else {
            throw NSError(domain: "DLNA", code: 1, userInfo: [NSLocalizedDescriptionKey: "중계 서버 소켓을 열 수 없습니다."])
        }
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = INADDR_ANY
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0, listen(sock, 8) == 0 else {
            close(sock)
            throw NSError(domain: "DLNA", code: 2, userInfo: [NSLocalizedDescriptionKey: "중계 서버 바인딩에 실패했습니다."])
        }
        var local = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &len) }
        }
        let port = UInt16(bigEndian: local.sin_port)
        lock.lock()
        if relaySocket >= 0 {
            lock.unlock()
            close(sock)
            return
        }
        relaySecret = secret
        relaySocket = sock
        relayPort = port
        lock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let self {
                self.lock.lock()
                let active = (self.relaySocket == sock)
                self.lock.unlock()
                if !active { break }
                let c = accept(sock, nil, nil)
                if c < 0 {
                    if errno == EINTR { continue }
                    break
                }
                LanNetwork.configureClientSocket(c, timeoutSec: 15)
                self.relayQueue.async { self.serveMedia(client: c) }
            }
        }
    }

    private func stopRelay() {
        lock.lock()
        let fd = relaySocket
        relaySocket = -1
        let ownedURLs = hostedFiles.values.filter { $0.owned }.map { $0.url }
        hostedFiles.removeAll()
        hostedOrder.removeAll()
        lock.unlock()
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        for u in ownedURLs { try? FileManager.default.removeItem(at: u) }
    }

    private func hostFile(url: URL, mime: String, owned: Bool) throws -> String {
        try ensureRelayStarted()
        guard let ip = LanNetwork.localIPv4() else {
            throw NSError(domain: "DLNA", code: 3, userInfo: [NSLocalizedDescriptionKey: "같은 Wi-Fi 네트워크 연결이 필요합니다."])
        }
        var evicted: [URL] = []
        lock.lock()
        let path = "/\(relaySecret)/\(UUID().uuidString)"
        let port = relayPort
        hostedFiles[path] = (url, mime, owned)
        hostedOrder.append(path)
        while hostedOrder.count > 6 {
            let oldKey = hostedOrder.removeFirst()
            if let old = hostedFiles.removeValue(forKey: oldKey), old.owned {
                evicted.append(old.url)
            }
        }
        lock.unlock()
        for u in evicted { try? FileManager.default.removeItem(at: u) }
        return "http://\(ip):\(port)\(path)"
    }

    private func serveMedia(client: Int32) {
        defer { close(client) }
        guard let raw = LanNetwork.recvHeaders(client, maxBytes: 8192) else { return }
        let lines = raw.components(separatedBy: "\r\n")
        guard let first = lines.first else { return }
        let parts = first.split(separator: " ").map(String.init)
        guard parts.count == 3 else { return }
        let method = parts[0]
        let path = parts[1]

        lock.lock()
        let entry = hostedFiles[path]
        lock.unlock()
        guard let entry, let fh = try? FileHandle(forReadingFrom: entry.url) else {
            let r = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = LanNetwork.sendAll(client, data: Data(r.utf8))
            return
        }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        var from: UInt64 = 0
        var to: UInt64 = fileSize > 0 ? fileSize - 1 : 0
        var isRange = false
        for l in lines.dropFirst() where l.lowercased().hasPrefix("range:") {
            let spec = l.dropFirst(6).trimmingCharacters(in: .whitespaces)
            if spec.hasPrefix("bytes=") {
                let bounds = spec.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                if bounds.count == 2 {
                    if let s = UInt64(bounds[0]) { from = min(s, to) }
                    if !bounds[1].isEmpty, let e = UInt64(bounds[1]) { to = min(e, fileSize - 1) }
                    isRange = true
                }
            }
        }
        let count = fileSize > 0 ? (to - from + 1) : 0
        var header = "HTTP/1.1 \(isRange ? 206 : 200) OK\r\nContent-Type: \(entry.mime)\r\nContent-Length: \(count)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n"
        if isRange { header += "Content-Range: bytes \(from)-\(to)/\(fileSize)\r\n" }
        header += "\r\n"
        guard LanNetwork.sendAll(client, data: Data(header.utf8)) else { return }
        if method == "HEAD" || count == 0 { return }

        try? fh.seek(toOffset: from)
        var rem = count
        while rem > 0 {
            let chunk = (try? fh.read(upToCount: Int(min(32768, rem)))) ?? Data()
            if chunk.isEmpty { break }
            guard LanNetwork.sendAll(client, data: chunk) else { break }
            rem -= UInt64(chunk.count)
        }
    }

    // MARK: - SSDP UPnP MediaRenderer Discovery

    func discover() {
        guard !isSearching else { return }
        isSearching = true
        statusMessage = "같은 네트워크의 UPnP/DLNA 기기를 찾고 있습니다…"

        DispatchQueue.global(qos: .userInitiated).async {
            var locations: Set<String> = []
            let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            if sock >= 0 {
                defer { close(sock) }
                var tv = timeval(tv_sec: 1, tv_usec: 0)
                setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

                let query = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
                var dest = sockaddr_in()
                dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                dest.sin_family = sa_family_t(AF_INET)
                dest.sin_port = UInt16(1900).bigEndian
                dest.sin_addr.s_addr = inet_addr("239.255.255.250")

                _ = query.withCString { ptr in
                    withUnsafePointer(to: &dest) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(sock, ptr, strlen(ptr), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }

                let deadline = Date().addingTimeInterval(2.5)
                var buf = [UInt8](repeating: 0, count: 8192)
                while Date() < deadline {
                    let r = recv(sock, &buf, buf.count, 0)
                    if r <= 0 { continue }
                    if let resp = String(bytes: buf[0..<r], encoding: .utf8) {
                        for line in resp.components(separatedBy: .newlines) {
                            if line.lowercased().hasPrefix("location:") {
                                locations.insert(line.dropFirst(9).trimmingCharacters(in: .whitespaces))
                            }
                        }
                    }
                }
            }

            var found: [DlnaDevice] = []
            for loc in locations {
                if let dev = self.parseDeviceDescription(location: loc) {
                    found.append(dev)
                }
            }

            DispatchQueue.main.async {
                self.isSearching = false
                self.devices = found
                self.statusMessage = found.isEmpty ? "검색된 UPnP/DLNA 기기가 없습니다." : "\(found.count)개 기기를 찾았습니다."
            }
        }
    }

    private func parseDeviceDescription(location: String) -> DlnaDevice? {
        guard let base = URL(string: location),
              let scheme = base.scheme, (scheme == "http" || scheme == "https") else { return nil }
        let sem = DispatchSemaphore(value: 0)
        var xmlText: String?
        URLSession.shared.dataTask(with: URLRequest(url: base, timeoutInterval: 3)) { data, _, _ in
            if let data { xmlText = String(data: data, encoding: .utf8) }
            sem.signal()
        }.resume()
        sem.wait()
        guard let xml = xmlText,
              !xml.uppercased().contains("<!DOCTYPE"),
              !xml.uppercased().contains("<!ENTITY") else { return nil }

        let name = extractTag("friendlyName", from: xml) ?? base.host ?? "DLNA 기기"
        let services = xml.components(separatedBy: "<service>")
        for s in services.dropFirst() {
            guard let type = extractTag("serviceType", from: s),
                  type.hasPrefix("urn:schemas-upnp-org:service:AVTransport:"),
                  let ctrl = extractTag("controlURL", from: s),
                  let resolved = URL(string: ctrl, relativeTo: base)?.absoluteString else { continue }
            return DlnaDevice(name: name, controlURL: resolved, serviceType: type)
        }
        return nil
    }

    private func extractTag(_ name: String, from xml: String) -> String? {
        guard let start = xml.range(of: "<\(name)>"),
              let end = xml.range(of: "</\(name)>", range: start.upperBound..<xml.endIndex) else { return nil }
        return String(xml[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cast(track: Track, to device: DlnaDevice, config: AudioConfig, replayGainDb: Double) {
        statusMessage = "\(device.name)으로 전송 준비 중…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                    .appendingPathComponent("AURA-Relay", isDirectory: true)
                DsdDecoder.pruneCache(in: cacheDir, maxBytes: 512 * 1024 * 1024)
                let fileToSend: URL
                let mime: String
                let owned: Bool
                if track.isDsd {
                    fileToSend = try DsdDecoder.preparePcmWav(source: track.url, cacheDir: cacheDir)
                    mime = "audio/wav"
                    owned = false
                } else {
                    fileToSend = try OfflineAudioRenderer.renderToWavIfNeeded(
                        sourceURL: track.url,
                        config: config,
                        replayGainDb: replayGainDb,
                        cacheDir: cacheDir
                    )
                    let rendered = (fileToSend != track.url)
                    mime = rendered ? "audio/wav" : self.mimeType(for: track.codec)
                    owned = rendered
                }
                let mediaURL = try self.hostFile(url: fileToSend, mime: mime, owned: owned)
                let escapedTitle = self.xmlEscape(track.title)
                let metadata = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\"><item id=\"0\" parentID=\"0\" restricted=\"1\"><dc:title>\(escapedTitle)</dc:title><upnp:class>object.item.audioItem.musicTrack</upnp:class><res protocolInfo=\"http-get:*:\(mime):*\">\(self.xmlEscape(mediaURL))</res></item></DIDL-Lite>"

                try self.soap(device: device, action: "SetAVTransportURI", args: [
                    ("CurrentURI", mediaURL),
                    ("CurrentURIMetaData", metadata)
                ])
                try self.soap(device: device, action: "Play", args: [("Speed", "1")])
                DispatchQueue.main.async {
                    self.activeDevice = device
                    self.statusMessage = "\(device.name)에서 재생 중입니다."
                }
            } catch {
                DispatchQueue.main.async {
                    self.statusMessage = "DLNA 전송 실패: \(error.localizedDescription)"
                }
            }
        }
    }

    func sendCommand(_ action: String) {
        guard let dev = activeDevice else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let args: [(String, String)] = (action == "Play") ? [("Speed", "1")] : []
                try self.soap(device: dev, action: action, args: args)
                if action == "Stop" {
                    DispatchQueue.main.async {
                        self.activeDevice = nil
                        self.statusMessage = "DLNA 재생을 중지했습니다."
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.statusMessage = "DLNA 제어 실패: \(error.localizedDescription)"
                }
            }
        }
    }

    private func soap(device: DlnaDevice, action: String, args: [(String, String)]) throws {
        guard let url = URL(string: device.controlURL) else { return }
        var body = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:\(action) xmlns:u=\"\(device.serviceType)\"><InstanceID>0</InstanceID>"
        for (k, v) in args { body += "<\(k)>\(xmlEscape(v))</\(k)>" }
        body += "</u:\(action)></s:Body></s:Envelope>"

        var req = URLRequest(url: url, timeoutInterval: 4)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(device.serviceType)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = Data(body.utf8)

        let sem = DispatchSemaphore(value: 0)
        var statusCode = 0
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        sem.wait()
        guard statusCode == 200 else {
            throw NSError(domain: "DLNA", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "DLNA 응답 \(statusCode)"])
        }
    }

    private func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "mp3": return "audio/mpeg"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        case "m4a", "alac", "aac": return "audio/mp4"
        default: return "application/octet-stream"
        }
    }
}
