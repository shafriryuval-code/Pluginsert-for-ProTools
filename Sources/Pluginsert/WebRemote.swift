import AppKit
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import SystemConfiguration

/// A tiny web server so a tablet on the same network can act as the controller:
/// it opens a page showing the pads with their names, and taps come back here.
final class WebRemote {
    typealias Response = (status: Int, contentType: String, body: Data)

    /// Called on the main queue with (method, path, query parameters).
    var handler: ((String, String, [String: String]) -> Response)?

    private let port: UInt16
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "Pluginsert.WebRemote")

    init(port: UInt16) {
        self.port = port
    }

    func start() throws {
        guard listener == nil, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: nwPort)
        // If the listener ever fails (e.g. the network changed), start it again.
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self?.stop()
                    try? self?.start()
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: HTTP

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, head: buffer[..<end.lowerBound])
            } else if isComplete || error != nil || buffer.count > 65_536 {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, head: Data) {
        let requestLine = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            connection.cancel()
            return
        }
        let method = String(parts[0])
        let components = URLComponents(string: String(parts[1]))
        let path = components?.path ?? "/"
        var query: [String: String] = [:]
        components?.queryItems?.forEach { query[$0.name] = $0.value ?? "" }
        let parameters = query

        DispatchQueue.main.async { [weak self] in
            let notFound: Response = (status: 404, contentType: "text/plain; charset=utf-8", body: Data("Not found".utf8))
            var response: Response = notFound
            if let handler = self?.handler {
                response = handler(method, path, parameters)
            }
            var header = "HTTP/1.1 \(response.status) "
            header += response.status == 200 ? "OK\r\n" : "Error\r\n"
            header += "Content-Type: \(response.contentType)\r\n"
            header += "Content-Length: \(response.body.count)\r\n"
            header += "Cache-Control: no-store\r\n"
            header += "Access-Control-Allow-Origin: *\r\n"
            header += "Connection: close\r\n\r\n"
            var out = Data(header.utf8)
            out.append(response.body)
            connection.send(content: out, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    // MARK: Helpers

    /// The Mac's IPv4 address on Ethernet or Wi-Fi.
    static func localIPAddress() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(interfaces) }
        var found: [String: String] = [:]
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                // Skip self-assigned addresses (Sidecar/USB/Thunderbolt links) — the iPad can't reach them over Wi-Fi.
                if !ip.hasPrefix("169.254.") { found[name] = ip }
            }
        }
        // Prefer ordinary home/studio network addresses.
        let isPrivate: (String) -> Bool = { ip in
            ip.hasPrefix("192.168.") || ip.hasPrefix("10.")
                || (ip.hasPrefix("172.") && (16...31).contains(Int(ip.split(separator: ".")[1]) ?? 0))
        }
        let ordered = ["en0", "en1"] + found.keys.sorted().filter { $0 != "en0" && $0 != "en1" }
        return ordered.compactMap { found[$0] }.first(where: isPrivate) ?? ordered.compactMap { found[$0] }.first
    }

    /// The Mac's Bonjour name, e.g. "Mac-mini-M1-4.local" — works even if the IP address changes.
    static func localHostName() -> String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else { return nil }
        return name + ".local"
    }

    static func qrCode(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: image)
        let result = NSImage(size: rep.size)
        result.addRepresentation(rep)
        return result
    }

    /// The Home Screen icon: "P" in the Pluginsert orange on a dark tile, as PNG.
    static func icon(purple: Bool) -> Data {
        Logo.png(180, corner: 0, inPurple: purple)   // the iPad rounds the corners itself
    }

    static func page(purple: Bool) -> String {
        purple ? page.replacingOccurrences(of: "<html lang=\"en\">", with: "<html lang=\"en\" class=\"purple\">") : page
    }

    static func randomToken() -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<10).map { _ in alphabet.randomElement()! })
    }

    // MARK: Page

    static let page = #"""
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,user-scalable=no,viewport-fit=cover">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
    <meta name="apple-mobile-web-app-title" content="Pluginsert">
    <meta name="mobile-web-app-capable" content="yes">
    <meta name="theme-color" content="#1b1c20">
    <link rel="apple-touch-icon" href="/icon.png">
    <title>Pluginsert</title>
    <style>
    :root{--bg:#1b1c20;--panel:#292b31;--panel2:#363941;--line:#33363d;--text:#ececee;--muted:#a6aab3;--accent:#2fd9c4;--accent-ink:#04211d;--bright:#2fd9c4;--logo-ink:#1b1c20;--rec:#ff4d4d;--play:#3ddc84}
    .purple{--accent:#7825e4;--accent-ink:#fff;--bright:#ad80ff;--logo-ink:#fff}
    *{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
    html,body{height:100%}
    body{margin:0;background:var(--bg);color:var(--text);
      font-family:ui-rounded,"SF Pro Rounded",-apple-system,system-ui,sans-serif;font-size:15px;
      padding:max(10px,env(safe-area-inset-top)) max(14px,env(safe-area-inset-right)) max(8px,calc(env(safe-area-inset-bottom) - 8px)) max(14px,env(safe-area-inset-left));
      user-select:none;-webkit-user-select:none;display:flex;flex-direction:column;gap:8px;overflow:hidden}
    header{display:flex;align-items:center;gap:12px}
    .logo{display:flex;align-items:center;gap:9px;font-size:22px;letter-spacing:-.02em;margin:0}
    .logo svg{width:32px;height:32px;padding:4px;border-radius:8px;background:var(--accent);fill:none;stroke:var(--logo-ink);stroke-width:24;stroke-linecap:round}
    .logo b{font-weight:800}
    .logo span{color:var(--bright)}
    /* One line that scrolls sideways; Transport stays in reach at its right end. */
    .tabs{display:flex;flex:1;min-width:0;overflow-x:auto;-webkit-overflow-scrolling:touch;scrollbar-width:none}
    .tabs::-webkit-scrollbar,#types::-webkit-scrollbar{display:none}
    .tabs button{flex:none;white-space:nowrap;background:transparent;color:var(--muted);border:0;border-bottom:3px solid transparent;padding:8px 14px 6px;font:inherit;font-weight:700}
    .tabs button.on{color:var(--text);border-bottom-color:var(--bright)}
    /* SENDS: a filled box in its own colour (chosen on the computer). */
    .tabs button.sends{display:flex;align-items:center;gap:8px;margin-right:6px;padding:7px 17px;border:1.5px solid var(--se);border-radius:10px;font-weight:800;color:var(--text);
      background:var(--panel);background:color-mix(in srgb,var(--s) 28%,transparent)}
    .tabs button.sends.on{background:var(--s);color:var(--si)}
    .tabs button.sends svg{width:15px;height:15px;fill:currentColor}
    .tabs button.tr{color:var(--bright);background:var(--bg);position:sticky;right:-1px;margin-left:auto;box-shadow:-10px 0 10px var(--bg)}
    .tabrow{display:flex;flex:none}
    .find{flex:1;min-width:0;display:flex;align-items:center;position:relative}
    .find svg{position:absolute;left:12px;width:17px;height:17px;stroke:var(--muted);pointer-events:none}
    #search{width:100%;height:42px;border-radius:9px;border:1px solid var(--line);background:var(--panel);color:var(--text);font:inherit;font-size:17px;padding:0 42px 0 38px;outline:none;
      -webkit-appearance:none;appearance:none;user-select:text;-webkit-user-select:text}
    #search::placeholder{color:var(--muted);opacity:1}
    #search.on{border-color:var(--bright)}
    #clear{position:absolute;right:0;width:42px;height:42px;border:0;background:transparent;color:var(--muted);font:inherit;font-size:18px;display:none}
    #types{display:flex;flex:none;gap:7px;overflow-x:auto;-webkit-overflow-scrolling:touch;scrollbar-width:none}
    #types button{flex:none;display:flex;align-items:center;gap:7px;height:34px;padding:0 12px;border:0;border-radius:8px;background:var(--panel);color:var(--text);font:inherit;font-size:14px;font-weight:600}
    #types i{width:10px;height:10px;border-radius:3px;background:var(--c)}
    #types button.on{background:var(--accent);color:var(--accent-ink)}
    #types button.on i{background:var(--accent-ink)}
    #status{flex:none;display:flex;align-items:center;gap:10px;min-height:22px;color:var(--muted);font-size:14px;line-height:18px}
    #msg{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    #msg.warning{color:#ffb021}#msg.error{color:#ff7b72}
    #status button{display:none;flex:none;height:44px;padding:0 20px;border:0;border-radius:9px;background:var(--panel2);color:var(--text);font:inherit;font-size:16px;font-weight:700}
    #status.ask{background:#3a2f17;color:var(--text);border-radius:9px;padding:6px 8px 6px 14px;font-size:15px}
    #status.ask #msg{white-space:normal;color:var(--text)}
    #status.ask button{display:block}
    #status #replace{background:var(--accent);color:var(--accent-ink)}
    #padsView{display:flex;gap:14px;align-items:flex-start;flex:1;min-height:0;overflow:auto}
    #pads,#dropPads{flex:1;display:grid;grid-template-columns:repeat(var(--cols,8),minmax(0,1fr));gap:8px;grid-auto-rows:var(--row,80px)}
    .pad{position:relative;min-height:0;overflow:hidden;border-radius:9px;border:0;padding:4px 8px 4px 15px;font:inherit;font-weight:700;background:var(--panel);
      display:flex;flex-direction:column;justify-content:center;align-items:flex-start;text-align:left;
      font-size:var(--font,16px);line-height:1.12;overflow-wrap:break-word;color:var(--text);transition:transform .08s}
    .pad::before{content:"";position:absolute;left:0;top:0;bottom:0;width:6px;background:var(--c)}
    .pad:active{transform:scale(.97);background:var(--panel2)}
    .pad .name{max-width:100%;display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:3;overflow:hidden}
    .pad small{font-size:11px;font-weight:600;letter-spacing:.03em;color:var(--muted)}
    .pad.empty{background:transparent;border:1px dashed var(--line)}
    .pad.empty::before{display:none}
    .pad .marks{position:absolute;top:5px;right:7px;font-size:12px;line-height:1;color:var(--bright)}
    .pad.chosen{outline:3px solid var(--bright);outline-offset:-3px}
    #pads .nothing{grid-column:1/-1;text-align:center;color:var(--muted);font-size:17px;padding:30px}
    .pad.busy{animation:pulse .7s infinite alternate}
    @keyframes pulse{to{opacity:.4}}
    #padsView{transition:transform .2s ease,opacity .2s ease}
    #padsView.swipeL{transform:translateX(-24px);opacity:.6}
    #padsView.swipeR{transform:translateX(24px);opacity:.6}
    aside{width:clamp(56px,6.5vw,80px);display:flex;flex-direction:column;gap:8px}
    aside h2{margin:0 0 2px;font-size:11px;letter-spacing:.08em;text-transform:uppercase;color:var(--muted);text-align:center}
    .slot{border:0;background:var(--panel);color:var(--text);border-radius:8px;padding:0;height:clamp(34px,var(--slot,52px),52px);font:inherit;font-weight:800;font-size:16px}
    .slot.on{background:var(--accent);border-color:var(--accent);color:var(--accent-ink)}
    footer{color:var(--muted);font-size:13px;text-align:center}
    .pad{-webkit-touch-callout:none;-webkit-user-select:none;user-select:none}
    .pad.lifted{opacity:.25}
    .pad.dropover{outline:3px solid var(--bright);outline-offset:2px}
    #pads.dragging .pad.empty,#dropPads .pad.empty{pointer-events:auto}
    /* A search result is dragged: the pads to drop it on. The results stay in the page, they hold the finger's touch. */
    #dropPads{display:none}
    #padsView.dropping #dropPads{display:grid}
    #padsView.dropping #pads{position:absolute;visibility:hidden;pointer-events:none}
    #types button.dropover,#pages button.dropover{outline:3px solid var(--bright);outline-offset:-3px}
    .ghost{position:fixed;z-index:50;pointer-events:none;transform:scale(1.08);box-shadow:0 14px 30px rgba(0,0,0,.6);opacity:.95}
    #auxPick,#padDel{position:fixed;inset:0;z-index:60;background:rgba(0,0,0,.6);display:none;align-items:center;justify-content:center}
    #auxPick .box,#padDel .box{background:var(--panel);border:1px solid var(--line);border-radius:14px;padding:20px;width:min(560px,92vw);max-height:84vh;display:flex;flex-direction:column;gap:12px}
    #auxPick h3,#padDel h3{margin:0;font-size:22px}
    #auxList{overflow:auto;display:flex;flex-direction:column;gap:8px}
    #auxList label{display:flex;align-items:center;gap:14px;background:var(--panel2);border-radius:12px;padding:12px 14px;font-weight:700;font-size:17px}
    #auxList input{width:26px;height:26px;accent-color:var(--accent)}
    #auxList small{color:var(--muted);font-weight:600;margin-left:auto}
    #auxPick .btns,#padDel .btns{display:flex;gap:10px}
    #auxPick .btns button,#padDel .btns button{flex:1;height:54px;border-radius:9px;border:1px solid var(--line);background:var(--panel2);color:var(--text);font:inherit;font-weight:800;font-size:17px}
    #padDel .btns .del{background:#d13438;color:#fff;border-color:#d13438}
    #auxPick .btns .go,#padDel .btns .go{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}
    /* Timeline */
    .timeline{display:flex;flex-direction:column;gap:8px;background:var(--panel);border:1px solid var(--line);border-radius:12px;padding:14px 18px}
    .tlTop{display:flex;align-items:baseline;gap:14px}
    #counter{font-size:clamp(30px,5vw,52px);font-weight:800;font-variant-numeric:tabular-nums;letter-spacing:.02em}
    #tlInfo{flex:1;color:var(--muted);font-weight:700;font-size:15px}
    .mini{background:var(--panel2);border:1px solid var(--line);color:var(--text);border-radius:10px;padding:8px 12px;font:inherit;font-weight:700;font-size:13px}
    .tlBar{position:relative;height:46px}
    .tlTrack{position:absolute;left:0;right:0;top:15px;height:16px;border-radius:8px;background:var(--panel2);overflow:hidden}
    #tlFill{height:100%;width:0;background:var(--accent);transition:width .3s linear}
    #tlSlider{position:absolute;inset:0;width:100%;height:46px;margin:0;background:transparent;-webkit-appearance:none;appearance:none}
    #tlSlider::-webkit-slider-runnable-track{height:46px;background:transparent}
    #tlSlider::-webkit-slider-thumb{-webkit-appearance:none;width:30px;height:46px;border-radius:10px;background:#fff;box-shadow:0 2px 8px rgba(0,0,0,.5)}
    .tlScale{display:flex;justify-content:space-between;color:var(--muted);font-size:12px;font-weight:700}
    /* Transport tab */
    /* Transport fits the screen: the button rows share the height left after the timeline and marker pads. */
    #trView{display:none;flex-direction:column;justify-content:flex-start;gap:clamp(8px,1.8vh,22px);flex:1;min-height:0;overflow:hidden}
    #trView>.timeline,#trView>#markerPads,#trView>footer{flex:none}
    #trView>.row{grid-template-rows:minmax(0,1fr);min-height:44px}
    #trView>.main{flex:1.5 1 0;max-height:150px}
    #trView>.marks{flex:1 1 0;max-height:100px}
    #trView>.tempo{flex:1.1 1 0;max-height:110px}
    #trView .row .tb,#trView .row .bpm{height:auto;min-height:0}
    #trView .timeline{padding:clamp(8px,1.4vh,14px) 18px;gap:clamp(4px,.8vh,8px)}
    #trView #counter{font-size:clamp(26px,min(5vw,6vh),52px)}
    #trView .tb{font-size:clamp(20px,min(5vw,5.5vh),54px)}
    #trView .marks .tb,#trView .tempo .tb{font-size:clamp(18px,min(3.2vw,4vh),34px)}
    #trView .tb small{font-size:clamp(10px,1.6vh,13px)}
    @media (max-height:780px){#trView footer{display:none}}
    header{flex-shrink:0;position:relative;z-index:5}
    .row{display:grid;gap:14px}
    .main{grid-template-columns:1fr 1fr 1.6fr 1fr 1fr 1fr}
    .aux{grid-template-columns:repeat(7,1fr)}
    .marks{grid-template-columns:1fr 1fr 1fr}
    #markerPads{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:10px;margin-top:-4px}
    #markerPads .mk{height:clamp(40px,6.5vh,76px);border-radius:9px;border:1px solid var(--line);background:#3a2a10;color:var(--text);
      font:700 clamp(16px,2vw,21px) -apple-system,system-ui,sans-serif;padding:4px 10px;display:flex;flex-direction:column;align-items:center;justify-content:center;
      overflow:hidden;text-overflow:ellipsis;white-space:nowrap;-webkit-tap-highlight-color:transparent}
    #markerPads .mk small{font-size:12px;color:var(--muted);font-weight:700}
    #markerPads .mk.cur{background:#a8701c;border-color:#e0a040}
    #markerPads .none{grid-column:1/-1;color:var(--muted);font-size:15px;text-align:center;padding:6px}
    .markerMenu{appearance:none;-webkit-appearance:none;text-align:center;text-align-last:center;font-size:clamp(18px,2.4vw,26px);padding:0 14px}
    #pads:not(.dragging) .pad.empty{pointer-events:none}
    #dot{width:12px;height:12px;border-radius:50%;background:#ff4d4d;box-shadow:0 0 8px currentColor;flex:none}
    #dot.ok{background:#3ddc84}
    .tempo{grid-template-columns:1.1fr 1.2fr .7fr 1.4fr .7fr 1.1fr 1fr}
    .tb.tap{touch-action:manipulation;user-select:none;-webkit-user-select:none}
    .tb.tap.hit{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}
    .tempo .tb{height:clamp(70px,11vh,100px);font-size:clamp(22px,3.2vw,34px)}
    .tb.on{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}
    .bpm{display:flex;flex-direction:column;align-items:center;justify-content:center;border-radius:12px;border:1px solid var(--line);background:var(--panel2)}
    .bpm input{width:100%;background:transparent;border:0;color:var(--text);text-align:center;font:inherit;font-size:clamp(28px,4vw,44px);font-weight:800}
    .bpm small{font-size:13px;color:var(--muted);font-weight:700}
    .newaux{flex:none;height:42px;background:var(--panel);border:0;color:var(--text);border-radius:8px;padding:0 14px;font:inherit;font-weight:700}
    .newaux:disabled{opacity:.4}
    .marks .tb,.aux .tb{height:clamp(70px,11vh,100px);font-size:clamp(22px,3.2vw,34px)}
    .tb{height:clamp(90px,17vh,150px);border-radius:12px;border:1px solid var(--line);background:var(--panel);color:var(--text);
      font:inherit;font-size:clamp(30px,5vw,54px);font-weight:800;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:4px;
      }
    .aux .tb{height:clamp(70px,11vh,100px);font-size:clamp(22px,3.2vw,34px)}
    .tb small{font-size:13px;font-weight:700;color:var(--muted);letter-spacing:.02em}
    .tb:active,.tb.held{background:var(--panel2);transform:scale(.97)}
    .tb.play{background:var(--play);border-color:var(--play);color:#032312}
    .tb.play small{color:#0b4a28}
    .tb.rec{color:var(--rec)}
    @media (max-width:700px){header{flex-wrap:wrap}.find{order:3;flex:1 0 100%}#undo{margin-left:auto}.main,.aux{grid-template-columns:repeat(3,1fr)}.tempo{grid-template-columns:repeat(4,1fr)}.marks{grid-template-columns:1fr 1fr 1fr}#markerPads{grid-template-columns:repeat(3,minmax(0,1fr))}}
    </style>
    </head>
    <body>
    <header>
      <h1 class="logo" aria-label="Pluginsert"><svg viewBox="0 0 256 256" aria-hidden="true"><path d="M232 24L182.5 73.5M24 232L73.5 182.5M88 88L168 168M108.5 91.5L129 71a24 24 0 0 1 34 0l22 22a24 24 0 0 1 0 34L164.5 147.5M91.5 108.5L71 129a24 24 0 0 0 0 34l22 22a24 24 0 0 0 34 0L147.5 164.5"/></svg><b>Plug<span>insert</span></b></h1>
      <span id="dot" class="bad" title="Connection to the Mac"></span>
      <div class="find" id="find">
        <svg viewBox="0 0 20 20" fill="none" stroke-width="2.2" stroke-linecap="round"><circle cx="8.5" cy="8.5" r="6"/><path d="M13 13l5 5"/></svg>
        <input id="search" type="text" placeholder="Search" aria-label="Search" enterkeyhint="go" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false">
        <button id="clear" aria-label="Clear">✕</button>
      </div>
      <button class="newaux" id="undo" disabled>↩ Undo</button>
      <button class="newaux" id="newAux">＋ Aux</button>
    </header>
    <div id="types"></div>
    <div class="tabrow"><nav class="tabs" id="pages"></nav></div>

    <main id="padsView">
      <div id="pads"></div>
      <div id="dropPads"></div>
      <aside><h2>Insert</h2><div id="slots" style="display:flex;flex-direction:column;gap:8px"></div></aside>
    </main>

    <div id="auxPick"><div class="box">
      <h3>Make SENDS Page</h3>
      <div id="auxList"></div>
      <div class="btns"><button id="auxNone">None</button><button id="auxAll">All</button><button id="auxCancel">Cancel</button><button class="go" id="auxGo">Make Page</button></div>
    </div></div>

    <div id="padDel"><div class="box">
      <h3 id="padDelName"></h3>
      <div class="btns" id="padMarks"><button id="padPin"></button><button id="padStar"></button></div>
      <div class="btns"><button id="padDelCancel">Cancel</button><button class="del" id="padDelGo">Delete Pad</button></div>
    </div></div>

    <section id="trView">
      <div class="timeline">
        <div class="tlTop">
          <span id="counter">—</span>
          <span id="tlInfo">Reading the session position…</span>
          <button class="mini" id="tlEnd">↻ Session length</button>
        </div>
        <div class="tlBar">
          <div class="tlTrack"><div id="tlFill"></div></div>
          <input id="tlSlider" type="range" min="1" max="64" step="1" value="1">
        </div>
        <div class="tlScale"><span id="tlStartLbl">Bar 1</span><span id="tlEndLbl">—</span></div>
      </div>
      <div class="row main">
        <button class="tb" data-key="rtz">⏮<small>Start</small></button>
        <button class="tb" data-key="rew" data-hold="1">⏪<small>Rewind</small></button>
        <button class="tb play" data-key="play">▶︎ ■<small>Play / Stop</small></button>
        <button class="tb" data-key="ff" data-hold="1">⏩<small>Forward</small></button>
        <button class="tb" data-key="end">⏭<small>End</small></button>
        <button class="tb rec" data-key="record">●<small>Record</small></button>
      </div>
      <div class="row marks">
        <button class="tb" data-key="prevMarker">◆⇤<small>Previous marker</small></button>
        <button class="tb" id="refreshMarkers">↻<small>Reload markers</small></button>
        <button class="tb" data-key="nextMarker">⇥◆<small>Next marker</small></button>
      </div>
      <div id="markerPads"><div class="none">Markers show here as pads — tap ↻</div></div>
      <div class="row tempo">
        <button class="tb" id="clickBtn">♩<small>Click on / off</small></button>
        <button class="tb tap" id="tapTempo">TAP<small id="tapInfo">tap the beat</small></button>
        <button class="tb" id="bpmDown">−</button>
        <div class="bpm"><input id="bpm" type="number" inputmode="decimal" min="20" max="999" step="1" value="120"><small>BPM</small></div>
        <button class="tb" id="bpmUp">+</button>
        <select id="meter" class="tb markerMenu">
          <option>2/4</option><option>3/4</option><option selected>4/4</option><option>5/4</option>
          <option>6/8</option><option>7/8</option><option>9/8</option><option>12/8</option>
        </select>
        <button class="tb play" id="setTempo">Set<small id="setAt">at bar 1</small></button>
      </div>
      <footer>Hold ⏪ / ⏩ to rewind or fast-forward. Tap a marker pad to jump to it. Drag the timeline to move in the session. − / + and TAP change the tempo by themselves; Set puts the meter (and a typed tempo) at the playhead.</footer>
    </section>
    <div id="status"><span id="msg">Connecting…</span><button id="replace">Replace</button><button id="keep">Keep</button></div>

    <script>
    const T = new URLSearchParams(location.search).get('t') || '';
    let mode = localStorage.getItem('mode') === 'transport' ? 'transport' : 'pads';
    let last = null;
    function url(p, args) {
      let u = '/' + p + '?t=' + encodeURIComponent(T);
      for (const k in (args || {})) u += '&' + k + '=' + encodeURIComponent(args[k]);
      return u;
    }
    // Every request has a time limit, and only one status request runs at a time, so a
    // slow moment on the Mac can't pile requests up and block pad taps.
    function timed(u, ms, opts) {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), ms);
      return fetch(u, Object.assign({signal: ctrl.signal}, opts || {})).finally(() => clearTimeout(timer));
    }
    async function act(p, args) {
      try { const r = await timed(url(p, args), 4000, {method: 'POST'}); if (r.ok) { connected(true); render(await r.json()); } }
      catch (e) { connected(false); }
    }
    function fire(p, args) { timed(url(p, args), 4000, {method: 'POST'}).then(() => connected(true)).catch(() => connected(false)); }
    let polling = false, failures = 0;
    async function poll() {
      if (polling) return;
      polling = true;
      try {
        const r = await timed(url('state'), 2500);
        if (r.ok) { failures = 0; connected(true); render(await r.json()); }
        else msg('Wrong link — open the address shown in Pluginsert');
      } catch (e) {
        failures++;
        connected(false);
        if (failures >= 3) tryOtherAddresses();
      } finally { polling = false; }
    }

    // --- Remember every address that reached the Mac (its IP and its Mac-name.local);
    //     if this one stops answering, switch to another that does.
    function bases() { try { return JSON.parse(localStorage.getItem('pi-bases') || '[]'); } catch (e) { return []; } }
    function remember(list) {
      const all = [...new Set([location.host, ...list.filter(Boolean), ...bases()])].slice(0, 6);
      try { localStorage.setItem('pi-bases', JSON.stringify(all)); } catch (e) {}
    }
    let switching = false;
    async function tryOtherAddresses() {
      if (switching) return;
      switching = true;
      for (const host of bases().filter(h => h !== location.host)) {
        try {
          const r = await timed('http://' + host + '/state?t=' + encodeURIComponent(T), 2500);
          if (r.ok) { location.replace('http://' + host + '/?t=' + encodeURIComponent(T)); return; }
        } catch (e) {}
      }
      switching = false;
    }
    function connected(ok) {
      const dot = document.getElementById('dot');
      dot.className = ok ? 'ok' : 'bad';
      if (!ok) msg('Reconnecting to Pluginsert…');
    }
    function msg(t) { document.getElementById('msg').textContent = t; }
    function el(tag, cls, text) {
      const e = document.createElement(tag);
      if (cls) e.className = cls;
      if (text != null) e.textContent = text;
      return e;
    }
    function setMode(m) {
      mode = m;
      try { localStorage.setItem('mode', m); } catch (e) {}
      const tr = m === 'transport';
      document.getElementById('padsView').style.display = tr ? 'none' : 'flex';
      document.getElementById('trView').style.display = tr ? 'flex' : 'none';
      ['newAux', 'undo', 'find'].forEach(id => { document.getElementById(id).style.display = tr ? 'none' : ''; });
      document.getElementById('types').style.display = tr ? 'none' : 'flex';
      if (tr) fire('markers', {});
      if (last) render(last);
    }
    // 8 across and 5 down like the Mac; upright the same 40 pads are 5 across and 8 down, on a phone 4 across.
    function columns() { return window.innerWidth <= 700 ? 4 : window.innerHeight > window.innerWidth ? 5 : 8; }
    // Pads are as big as the screen allows with the whole page showing (a phone scrolls).
    function fitPads(count) {
      const view = document.getElementById('padsView'), pads = document.getElementById('pads');
      if (!view.clientHeight || !pads.clientWidth) return;
      const phone = window.innerWidth <= 700, gap = 8, cols = columns(), rows = Math.max(4, Math.ceil(count / cols));
      const width = (pads.clientWidth - gap * (cols - 1)) / cols;
      const byHeight = Math.floor((view.clientHeight - gap * (rows - 1)) / rows);
      const row = phone ? Math.max(72, width / 1.35) : Math.min(width * 1.15, Math.max(46, byHeight));
      const css = document.documentElement.style;
      css.setProperty('--cols', cols);
      css.setProperty('--col', Math.floor(width) + 'px');
      css.setProperty('--row', Math.floor(row) + 'px');
      padFont = Math.max(11, Math.min(21, width / 7.4, (row - 10) / 3.7));
      padRoom = width - 25;
      css.setProperty('--font', padFont + 'px');
      css.setProperty('--slot', Math.floor((view.clientHeight - 24 - gap * 10) / 10) + 'px');
    }
    // Typing must not move the page under the keyboard.
    window.addEventListener('scroll', () => window.scrollTo(0, 0));
    window.addEventListener('resize', () => { tabSig = ''; if (last) render(last); });
    // The tabs are only redrawn when they change, so scrolling them isn't interrupted.
    let tabSig = '';
    function showTabs(sig, tabs) {
      if (sig === tabSig) return;
      tabSig = sig;
      const nav = document.getElementById('pages'), at = nav.scrollLeft;
      nav.replaceChildren(...tabs);
      nav.scrollLeft = at;
      const on = nav.querySelector('.on:not(.tr)'), tr = nav.querySelector('.tr');
      if (!on) return;
      const room = nav.clientWidth - (tr ? tr.offsetWidth : 0) - 12, left = on.offsetLeft - nav.offsetLeft;
      if (left < nav.scrollLeft) nav.scrollLeft = left - 40;
      else if (left + on.offsetWidth > nav.scrollLeft + room) nav.scrollLeft = left + on.offsetWidth - room + 40;
    }
    let seenBuild = null;
    function render(s) {
      // Pluginsert was restarted (e.g. rebuilt): load its current page instead of the old one.
      if (s.build) {
        if (seenBuild && seenBuild !== s.build) { location.reload(); return; }
        seenBuild = s.build;
      }
      last = s;
      document.documentElement.classList.toggle('purple', !!s.purple);
      renderStatus(s);
      renderMarkers(s.markers);
      renderTempo(s);
      renderTimeline(s);
      renderAuxPick(s.auxChoices);
      remember([s.ipBase, s.hostName]);
      if (mode === 'transport') {
        // Transport only: no plug-in / send pages up here, just a way back to the pads.
        const back = el('button', '', '‹ Pads');
        back.onclick = () => setMode('pads');
        showTabs('transport', [back, el('button', 'tr on', 'Transport')]);
        return;
      }
      chooseType(s);
      const tabs = shownPages(s).map(i => {
        const name = s.pages[i];
        const b = el('button', (mode === 'pads' && !filtering() && i === s.page) ? 'on' : '', name);
        b.dataset.page = i;
        if (s.sends && s.sends.page === i) {
          b.classList.add('sends');
          b.style.setProperty('--s', s.sends.color);
          b.style.setProperty('--se', s.sends.edge);
          b.style.setProperty('--si', s.sends.light ? '#111' : '#fff');
          b.innerHTML = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M9 1.6 15.4 7 9 12.4V9.3C5.300 9.300 2.800 10.500.7 14 .9 8.600 3.800 4.900 9 4.700z"/></svg>';
          b.append(name);
        }
        b.onclick = () => { if (mode !== 'pads') setMode('pads'); openPage(i); };
        return b;
      });
      const tb = el('button', 'tr' + (mode === 'transport' ? ' on' : ''), 'Transport');
      tb.onclick = () => setMode('transport');
      tabs.push(tb);
      showTabs(JSON.stringify([s.pages, s.hidden, s.page, s.sends, filtering()]), tabs);
      if (mode !== 'pads') return;
      if (drag || holdTimer) return;   // don't rebuild the pads under a finger that's dragging one
      const count = s.pads.length;
      fitPads(count);
      renderTypes(s);
      const box = document.getElementById('pads');
      if (filtering()) {
        if (!found.pads.length) box.replaceChildren(el('div', 'nothing', found.waiting ? '' : found.name ? 'No plug-in called “' + found.name + '”' : 'No plug-in pads yet. Press Scan Plug-ins on the computer.'));
        else box.replaceChildren(...found.pads.map((p, i) => {
          const b = padButton(p, s.busyKey === p.key);
          b.dataset.i = i;
          if (searchText() && i === chosen) b.classList.add('chosen');
          b.onclick = () => { if (Date.now() - lastSwipe > 400 && Date.now() - lastDrag > 400) insertFound(p); };
          return b;
        }));
      } else box.replaceChildren(...s.pads.map((p, i) => {
        const b = padButton(p, s.busyPad === i);
        b.dataset.i = i;
        if (p) b.onclick = () => { if (Date.now() - lastSwipe > 400 && Date.now() - lastDrag > 400) act('pad', {i, id: p.id}); };
        return b;
      }));
      const slot = s.question ? s.question.slot : filtering() && found.slot != null ? found.slot : s.slot;
      document.getElementById('slots').replaceChildren(...Array.from({length: s.slotCount}, (_, i) => {
        const b = el('button', 'slot' + (slot === i ? ' on' : ''), String.fromCharCode(65 + i));
        b.onclick = () => act('slot', {i});
        return b;
      }));
    }

    // A pad whose longest word is too wide gets smaller letters, so words aren't cut in two.
    let padFont = 16, padRoom = 100;
    const ruler = document.createElement('canvas').getContext('2d');
    function fontFor(name) {
      ruler.font = '700 12px ' + getComputedStyle(document.body).fontFamily;
      const widest = Math.max(1, ...name.split(' ').map(w => ruler.measureText(w).width)) / 12;
      return Math.max(9, Math.min(padFont, padRoom / widest));
    }
    function padButton(p, busy) {
      const b = el('button', 'pad' + (p ? '' : ' empty') + (busy ? ' busy' : ''));
      if (!p) return b;
      b.style.setProperty('--c', p.color);
      const size = fontFor(p.name);
      if (size < padFont) b.style.fontSize = size + 'px';
      if (p.send) b.append(el('small', '', 'SEND'));
      b.append(el('span', 'name', p.name.replace(/-/g, '‑')));   // don't break a name at its hyphen
      if (p.noPad) b.append(el('small', '', 'No pad yet'));
      if (p.pinned || p.starred) b.append(el('span', 'marks', (p.pinned ? '📌' : '') + (p.starred ? '★' : '')));
      return b;
    }

    // --- Search and the type buttons. Search belongs to this iPad; types and pages are the same here and on the Mac.
    const search = document.getElementById('search'), clearBtn = document.getElementById('clear');
    let type = null, chosen = 0, found = {pads: []}, ask = 0, askTimer = null, waitingInsert = null;
    const searchText = () => search.value.trim();
    function filtering() { return type !== null || !!searchText(); }
    // The plug-in pads are shown by type; only the other pages (SENDS, Starred, your own) have a tab.
    const shownPages = s => s.pages.map((_, i) => i).filter(i => !(s.hidden || []).includes(i));
    let opening = null, revision = null;   // opening: the type or page just tapped, until the Mac shows it
    function openPage(i) { opening = {page: i, until: Date.now() + 3000}; type = null; endSearch(); act('page', {n: i}); }
    function openType(name) {
      if (name == null) return;
      opening = {type: name, until: Date.now() + 3000}; type = name; endSearch(); act('type', {name});
    }
    // Shows what the Mac shows; pads changed on the Mac or here are read again.
    function chooseType(s) {
      if (drag || holdTimer) return;   // the pads under a finger stay
      const theirs = s.type === undefined ? null : s.type, before = type;
      const there = opening && (opening.type !== undefined ? theirs === opening.type : theirs === null && s.page === opening.page);
      if (there || (opening && Date.now() > opening.until)) opening = null;
      if (!opening) type = theirs;
      if (type !== before && !searchText()) padsView.scrollTop = 0;
      if (filtering() && (type !== before || revision !== s.revision)) setTimeout(() => look(0, true), 0);
      revision = s.revision;
    }
    function look(delay, again) {
      if (!filtering()) return;
      const n = ++ask;   // an older answer that comes late is ignored
      clearTimeout(askTimer);
      if (!again) chosen = 0;
      // Pads of another type must not stay under this one's name, however long the answer takes.
      const wanted = searchText() ? 'search' : 'type ' + type;
      found = {pads: found.wanted === wanted ? found.pads : [], waiting: true, wanted};
      askTimer = setTimeout(async () => {
        try {
          const r = await timed(url('find', searchText() ? {q: search.value} : {type}), 4000);
          const answer = await r.json();
          if (n === ask) { found = answer; found.wanted = wanted; chosen = Math.min(chosen, Math.max(0, found.pads.length - 1)); if (last) render(last); }
        } catch (e) {
          connected(false);
          if (n === ask) setTimeout(() => { if (n === ask) look(0, true); }, 1000);
        }
      }, delay);
    }
    function changed() {
      const on = !!searchText();
      search.classList.toggle('on', on);
      clearBtn.style.display = search.value ? 'block' : 'none';
      padsView.scrollTop = 0;
      if (filtering()) look(on ? 120 : 0); else { ask++; clearTimeout(askTimer); found = {pads: []}; }
      if (last) render(last);
    }
    function endSearch() { search.value = ''; search.blur(); waitingInsert = null; changed(); }
    search.addEventListener('input', () => { waitingInsert = null; changed(); });
    search.addEventListener('keydown', e => {
      if (e.isComposing) return;
      const step = {ArrowRight: 1, ArrowLeft: -1, ArrowDown: columns(), ArrowUp: -columns()}[e.key];
      if (e.key === 'Escape') { if (last && last.question) answer('keep'); else endSearch(); }
      else if (e.key === 'Enter') {
        // Not an answer to the Replace question; and the results must belong to what is typed.
        if (!found.waiting && found.pads[chosen] && !(last && last.question)) { search.blur(); insertFound(found.pads[chosen]); }
      } else if (step && found.pads.length) {
        if (found.pads[chosen + step]) chosen += step;
        if (last) render(last);
        const c = document.querySelector('.pad.chosen'); if (c) c.scrollIntoView({block: 'nearest'});
      } else return;
      e.preventDefault();
    });
    clearBtn.onclick = endSearch;
    function insertFound(p) {
      const args = {key: p.key};
      if (searchText() && found.slot != null) args.slot = found.slot;
      if (searchText() && last) waitingInsert = last.inserted;   // clear the search once it's in
      act('insertFound', args);
    }
    let typeSig = '';
    function renderTypes(s) {
      const sig = JSON.stringify([s.types, searchText() ? null : type]);
      if (sig === typeSig) return;
      typeSig = sig;
      document.getElementById('types').replaceChildren(...(s.types || []).map(t => {
        const b = el('button', !searchText() && type === t.name ? 'on' : '');
        b.style.setProperty('--c', t.color);
        b.append(el('i'), t.name);
        b.dataset.type = t.name;
        b.onclick = () => openType(t.name);
        return b;
      }));
    }

    // --- The status line, the Replace question and Undo.
    const status = document.getElementById('status'), undoBtn = document.getElementById('undo');
    function renderStatus(s) {
      status.className = s.question ? 'ask' : '';
      document.getElementById('msg').className = s.question ? '' : s.level || '';
      msg(s.question ? s.question.text : s.message || '');
      undoBtn.disabled = !s.undo;
      if (waitingInsert !== null && s.inserted > waitingInsert) { waitingInsert = null; search.value = ''; setTimeout(changed, 0); }
    }
    function answer(what) { if (last && last.question) act(what, {id: last.question.id}); }
    document.getElementById('replace').onclick = () => answer('replace');
    document.getElementById('keep').onclick = () => answer('keep');
    undoBtn.onclick = () => { if (last && last.undo) act('undo', {id: last.undo.id}); };

    // --- Markers menu.
    let markerSig = '';
    function renderMarkers(list) {
      const sig = JSON.stringify(list || []);
      if (sig === markerSig) return;
      markerSig = sig;
      const box = document.getElementById('markerPads');
      if (!list || !list.length) {
        box.replaceChildren(el('div', 'none', 'No markers found — tap ↻'));
        return;
      }
      box.replaceChildren(...list.map(m => {
        const b = el('button', 'mk', m.name || ('Marker ' + m.n));
        b.append(el('small', '', String(m.n)));
        b.addEventListener('click', () => {
          box.querySelectorAll('.mk.cur').forEach(x => x.classList.remove('cur'));
          b.classList.add('cur');
          fire('marker', {n: m.n});
        });
        return b;
      }));
    }
    document.getElementById('refreshMarkers').addEventListener('click', () => fire('markers', {}));

    // --- Click, tempo and meter.
    let tempoEdited = false, meterEdited = false;
    const bpmInput = document.getElementById('bpm'), meterSel = document.getElementById('meter');
    let holdTempoUntil = 0, nudgeTimer = null;
    function renderTempo(s) {
      const pb = playBar();
      document.getElementById('setAt').textContent = pb ? 'at bar ' + pb : 'at the playhead';
      if (Date.now() < holdTempoUntil) return;
      if (!tempoEdited && s.tempo) bpmInput.value = Math.round(s.tempo * 100) / 100;
      if (!meterEdited && s.meter) {
        if (![...meterSel.options].some(o => o.value === s.meter)) meterSel.add(new Option(s.meter));
        meterSel.value = s.meter;
      }
    }
    function nudge(d) {
      const v = Math.min(999, Math.max(20, (parseFloat(bpmInput.value) || 120) + d));
      bpmInput.value = Math.round(v * 100) / 100; tempoEdited = true;
      // − / + send the tempo by themselves once you stop pressing.
      clearTimeout(nudgeTimer);
      nudgeTimer = setTimeout(() => sendTempo(bpmInput.value), 1200);
    }
    function sendTempo(bpm) {
      fire('tempo', Object.assign({bpm: String(bpm)}, whereArgs()));
      tempoEdited = false;
      holdTempoUntil = Date.now() + 6000;   // Pro Tools needs a moment; keep showing the new value
    }
    [['bpmDown', -1], ['bpmUp', 1]].forEach(([id, d]) => {
      const b = document.getElementById(id);
      let rep = null;
      const stop = () => { clearInterval(rep); rep = null; };
      b.addEventListener('pointerdown', e => { e.preventDefault(); nudge(d); rep = setInterval(() => nudge(d), 120); });
      ['pointerup', 'pointerleave', 'pointercancel'].forEach(t => b.addEventListener(t, stop));
    });
    bpmInput.addEventListener('input', () => { tempoEdited = true; });
    meterSel.addEventListener('change', () => { meterEdited = true; });
    document.getElementById('setTempo').addEventListener('click', () => {
      const args = {};
      if (tempoEdited) args.bpm = bpmInput.value;
      if (meterEdited) args.meter = meterSel.value;
      if (!args.bpm && !args.meter) { msg('Change the tempo or meter first'); return; }
      clearTimeout(nudgeTimer);
      Object.assign(args, whereArgs());
      fire('tempo', args);
      if (args.bpm) holdTempoUntil = Date.now() + 6000;
      tempoEdited = meterEdited = false;
    });
    // Tap tempo: tap 4+ times; when the taps stop for 1.5 s the tempo goes straight to Pro Tools.
    const tapBtn = document.getElementById('tapTempo'), tapInfo = document.getElementById('tapInfo');
    let taps = [], tapTimer = null;
    tapBtn.addEventListener('pointerdown', e => {
      e.preventDefault();
      const now = performance.now();
      if (taps.length && now - taps[taps.length - 1] > 2000) taps = [];
      taps.push(now);
      if (taps.length > 9) taps.shift();
      tapBtn.classList.add('hit'); setTimeout(() => tapBtn.classList.remove('hit'), 90);
      clearTimeout(tapTimer);
      if (taps.length < 2) { tapInfo.textContent = 'keep tapping…'; return; }
      const avg = (taps[taps.length - 1] - taps[0]) / (taps.length - 1);
      const bpm = Math.min(999, Math.max(20, Math.round(60000 / avg)));
      bpmInput.value = bpm;
      if (taps.length < 4) { tapInfo.textContent = 'keep tapping…'; return; }
      tapInfo.textContent = bpm + ' — stop to send';
      tapTimer = setTimeout(() => {
        sendTempo(bpm);
        tapInfo.textContent = 'sent ' + bpm;
        taps = [];
        setTimeout(() => { if (!taps.length) tapInfo.textContent = 'tap the beat'; }, 3000);
      }, 1500);
    });
    const clickBtn = document.getElementById('clickBtn');
    clickBtn.addEventListener('click', () => { fire('key', {k: 'click'}); clickBtn.classList.toggle('on'); });

    // --- New stereo aux from the selected tracks.
    document.getElementById('newAux').addEventListener('click', () => {
      const name = prompt('New stereo aux from the selected tracks.\nName (leave empty for Pro Tools to name it):', '');
      if (name !== null) fire('aux', {name: name.trim()});
    });

    // --- Swipe left / right on the pads to change page.
    let touchStart = null, lastSwipe = 0;
    const padsView = document.getElementById('padsView');
    padsView.addEventListener('touchstart', e => {
      const t = e.touches[0]; touchStart = {x: t.clientX, y: t.clientY};
    }, {passive: true});
    padsView.addEventListener('touchend', e => {
      if (drag || Date.now() - lastDrag < 400) { touchStart = null; return; }
      if (!touchStart || !last) return;
      const t = e.changedTouches[0], dx = t.clientX - touchStart.x, dy = t.clientY - touchStart.y;
      touchStart = null;
      if (Math.abs(dx) < 70 || Math.abs(dy) > Math.abs(dx) * 0.7) return;
      if (searchText()) return;
      // The types first, then the pages.
      const names = (last.types || []).map(x => x.name), pages = shownPages(last);
      const at = type !== null ? names.indexOf(type) : names.length + pages.indexOf(last.page);
      const n = at + (dx < 0 ? 1 : -1);
      if (at < 0 || n < 0 || n >= names.length + pages.length) return;
      lastSwipe = Date.now();
      padsView.classList.add(dx < 0 ? 'swipeL' : 'swipeR');
      setTimeout(() => padsView.classList.remove('swipeL', 'swipeR'), 220);
      if (n < names.length) openType(names[n]); else openPage(pages[n - names.length]);
    }, {passive: true});

    document.addEventListener('visibilitychange', () => { if (!document.hidden) poll(); });

    // --- Timeline: Pro Tools' counter, a progress bar and a slider that moves the playhead.
    const slider = document.getElementById('tlSlider');
    let sliding = false, goingTo = null, goingUntil = 0;
    function playBar() {
      if (goingTo !== null && tlUnit === 'bars' && Date.now() < goingUntil) return goingTo;
      return (last && last.bar) || null;
    }
    // Where a tempo/meter change goes: the playhead's bar, or "here" when the bar isn't known (Min:Sec counter).
    function whereArgs() { const b = playBar(); return b ? {bar: b} : {here: 1}; }
    // The timeline follows Pro Tools' counter: bars (Bars|Beats) or seconds (Min:Sec).
    let tlUnit = 'bars';
    const tlMin = () => tlUnit === 'seconds' ? 0 : 1;
    function tlLabel(v) {
      if (tlUnit !== 'seconds') return 'Bar ' + v;
      v = Number(v);
      return Math.floor(v / 60) + ':' + String(v % 60).padStart(2, '0');
    }
    function renderTimeline(s) {
      tlUnit = s.unit || 'bars';
      const lo = tlMin();
      const end = Math.max(s.end || 0, s.pos || lo, lo + 1);
      slider.min = lo; slider.max = end;
      if (goingTo !== null && (s.pos === goingTo || Date.now() > goingUntil)) goingTo = null;
      const pos = goingTo !== null ? goingTo : (s.pos != null ? s.pos : lo);
      if (!sliding) {
        slider.value = pos;
        document.getElementById('counter').textContent = goingTo !== null ? tlLabel(goingTo) : (s.position || '—');
      }
      document.getElementById('tlFill').style.width = (100 * (pos - lo) / Math.max(1, end - lo)) + '%';
      document.getElementById('tlStartLbl').textContent = tlLabel(lo);
      document.getElementById('tlEndLbl').textContent = s.end ? tlLabel(s.end) : 'length not known yet';
      document.getElementById('tlInfo').textContent = s.pos != null
        ? tlLabel(pos) + (s.end ? ' of ' + tlLabel(s.end) : '')
        : (s.position ? 'Set Pro Tools\' main counter to Bars|Beats or Min:Sec' : 'Open the Edit window in Pro Tools');
    }
    slider.addEventListener('input', () => {
      sliding = true;
      const lo = tlMin();
      document.getElementById('counter').textContent = tlLabel(slider.value);
      document.getElementById('tlFill').style.width = (100 * (slider.value - lo) / Math.max(1, slider.max - lo)) + '%';
    });
    slider.addEventListener('change', () => {
      sliding = false;
      goingTo = Number(slider.value); goingUntil = Date.now() + 4000;
      fire('locate', tlUnit === 'seconds' ? {sec: goingTo} : {bar: goingTo});
      if (last) renderTempo(last);
    });
    document.getElementById('tlEnd').addEventListener('click', () => fire('sessionEnd', {}));

    // --- Aux track picker for the SENDS page (same list as on the Mac).
    let auxSig = '';
    function renderAuxPick(list) {
      const box = document.getElementById('auxPick');
      if (!list) { box.style.display = 'none'; auxSig = ''; return; }
      box.style.display = 'flex';
      const sig = JSON.stringify(list.map(a => a.track));
      if (sig === auxSig) return;   // keep the ticks the user is changing
      auxSig = sig;
      document.getElementById('auxList').replaceChildren(...list.map(a => {
        const row = el('label');
        const cb = el('input'); cb.type = 'checkbox'; cb.checked = a.include; cb.value = a.track;
        row.append(cb, el('span', '', a.track), el('small', '', a.input));
        return row;
      }));
    }
    const auxBoxes = () => [...document.querySelectorAll('#auxList input')];
    document.getElementById('auxAll').onclick = () => auxBoxes().forEach(b => b.checked = true);
    document.getElementById('auxNone').onclick = () => auxBoxes().forEach(b => b.checked = false);
    document.getElementById('auxCancel').onclick = () => act('auxPicked', {cancel: 1});
    document.getElementById('auxGo').onclick = () => {
      const tracks = auxBoxes().filter(b => b.checked).map(b => b.value);
      act('auxPicked', {tracks: tracks.join('\n')});
      const sends = last ? last.pages.findIndex(name => name.toLowerCase() === 'sends') : -1;
      if (tracks.length && sends >= 0) openPage(sends);   // show what was made
    };

    // --- Hold a pad and let go: pin, star or delete it.
    let delPad = null;
    const padDel = document.getElementById('padDel');
    function askDelete(p) {
      if (!p) return;
      delPad = {id: p.id};
      document.getElementById('padDelName').textContent = p.name;
      document.getElementById('padMarks').style.display = p.send ? 'none' : '';
      document.getElementById('padPin').textContent = p.pinned ? 'Unpin' : 'Pin to Top';
      document.getElementById('padStar').textContent = p.starred ? 'Remove Star' : '★ Star';
      padDel.style.display = 'flex';
    }
    function closeDelete() { delPad = null; padDel.style.display = 'none'; }
    document.getElementById('padDelCancel').onclick = closeDelete;
    document.getElementById('padDelGo').onclick = () => { const d = delPad; closeDelete(); if (d) act('deletePad', d); };
    [['padPin', 'pinPad'], ['padStar', 'starPad']].forEach(([id, a]) => {
      document.getElementById(id).onclick = () => { const d = delPad; closeDelete(); if (d) act(a, d); };
    });
    padDel.addEventListener('click', e => { if (e.target === padDel) closeDelete(); });

    // --- Hold a pad, then drag it onto another spot; pads in the way move to the right.
    let drag = null, holdTimer = null, holdStart = null, lastDrag = 0;
    const padsBox = document.getElementById('pads');
    function moveGhost(x, y) { drag.ghost.style.left = (x - drag.dx) + 'px'; drag.ghost.style.top = (y - drag.dy) + 'px'; }
    padsBox.addEventListener('touchstart', e => {
      const pad = e.target.closest('.pad');
      if (!pad || pad.classList.contains('empty') || e.touches.length > 1) return;
      const t = e.touches[0], held = (filtering() ? found.pads : last ? last.pads : [])[Number(pad.dataset.i)];   // the Mac may switch while it's held
      holdStart = {x: t.clientX, y: t.clientY};
      clearTimeout(holdTimer);
      holdTimer = setTimeout(() => {
        holdTimer = null;
        const r = pad.getBoundingClientRect();
        const ghost = pad.cloneNode(true);
        ghost.classList.add('ghost');
        ghost.style.width = r.width + 'px'; ghost.style.height = r.height + 'px';
        document.body.appendChild(ghost);
        drag = {from: Number(pad.dataset.i), held, pad, ghost, dx: holdStart.x - r.left, dy: holdStart.y - r.top, over: null};
        pad.classList.add('lifted');
        padsBox.classList.add('dragging');
        if (searchText()) {
          drag.found = held;
          search.blur();
          showDrop(type !== null ? {type} : {page: last.page});
        }
        moveGhost(holdStart.x, holdStart.y);
      }, 350);
    }, {passive: true});
    document.addEventListener('touchmove', e => {
      const t = e.touches[0];
      if (!drag) {
        if (holdTimer && holdStart && Math.hypot(t.clientX - holdStart.x, t.clientY - holdStart.y) > 10) { clearTimeout(holdTimer); holdTimer = null; }
        return;
      }
      e.preventDefault();
      if (Math.hypot(t.clientX - holdStart.x, t.clientY - holdStart.y) > 12) drag.moved = true;
      moveGhost(t.clientX, t.clientY);
      const under = document.elementFromPoint(t.clientX, t.clientY);
      const target = !under ? null : !drag.found ? under.closest('#pads .pad')
        : drag.moved ? under.closest('#dropPads .pad, #types button, #pages button[data-page]') : null;
      if (drag.found && target !== drag.over) {
        // Waiting on a type or page opens it.
        clearTimeout(drag.wait);
        const place = target && placeOf(target);
        if (place) drag.wait = setTimeout(() => { if (drag) showDrop(place); }, 450);
      }
      if (drag.over && drag.over !== target) drag.over.classList.remove('dropover');
      drag.over = (target && target !== drag.pad) ? target : null;
      if (drag.over) drag.over.classList.add('dropover');
    }, {passive: false});
    const dropBox = document.getElementById('dropPads');
    const placeOf = b => b.dataset.type !== undefined ? {type: b.dataset.type} : b.dataset.page !== undefined ? {page: Number(b.dataset.page)} : null;
    // The pads of a type or page, to drop a search result on.
    async function showDrop(place) {
      const d = drag;
      d.place = place;
      padsView.classList.add('dropping');
      padsView.scrollTop = 0;
      dropBox.replaceChildren();
      document.querySelectorAll('#types button, #pages button[data-page]').forEach(b => {
        const p = placeOf(b); b.classList.toggle('on', place.type !== undefined ? p.type === place.type : p.page === place.page);
      });
      try {
        const pads = (await (await timed(url('find', place), 4000)).json()).pads;
        if (drag !== d || d.place !== place) return;
        const all = pads.concat(Array(Math.max(place.type !== undefined ? 1 : 0, 40 - pads.length)).fill(null));
        dropBox.replaceChildren(...all.map((p, i) => {
          const b = padButton(p, false);
          if (p || place.page !== undefined) b.dataset.i = i;   // an empty spot in a type is its end
          return b;
        }));
      } catch (e) { connected(false); }
    }
    async function dropFound(d) {
      const place = placeOf(d.over) || d.place, args = Object.assign({key: d.found.key}, place);
      if (d.over.dataset.i !== undefined) args.to = d.over.dataset.i;
      await act('dropPad', args);
      if (last && last.level === 'success') { if (place.type !== undefined) openType(place.type || (last.types[0] || {}).name || null); else openPage(place.page); }
    }
    function endFoundDrag(d, e) {
      clearTimeout(d.wait);
      padsView.classList.remove('dropping');
      dropBox.replaceChildren();
      typeSig = tabSig = '';   // draw the buttons again
      if (d.over) d.over.classList.remove('dropover');
      if (e.type === 'touchend' && e.cancelable) e.preventDefault();   // not a tap on the result
      if (d.over && e.type === 'touchend') dropFound(d);
      if (last) render(last);
    }
    function moveTo(from, to, id) {
      const args = {from, to, id};
      if (type !== null) args.type = type;
      act('movePad', args);
    }
    function endDrag(e) {
      clearTimeout(holdTimer); holdTimer = null;
      if (!drag) return;
      const d = drag;
      drag = null; lastDrag = Date.now();
      d.ghost.remove();
      d.pad.classList.remove('lifted');
      padsBox.classList.remove('dragging');
      if (d.found) { endFoundDrag(d, e); return; }
      if (d.over) { d.over.classList.remove('dropover'); moveTo(d.from, Number(d.over.dataset.i), d.held && d.held.id); }
      else if (last) render(last);
      // Held without moving: the finger's own tap mustn't land on the delete question.
      if (!d.moved && e.type === 'touchend') { if (e.cancelable) e.preventDefault(); askDelete(d.held); }
    }
    document.addEventListener('touchend', endDrag, {passive: false});
    document.addEventListener('touchcancel', endDrag);

    // --- Transport buttons (⏪ ⏩ repeat while held).
    document.querySelectorAll('[data-key]').forEach(b => {
      const key = b.dataset.key;
      if (b.dataset.hold) {
        let rep = null;
        const stop = () => { clearInterval(rep); rep = null; b.classList.remove('held'); };
        b.addEventListener('pointerdown', e => {
          e.preventDefault(); b.classList.add('held'); fire('key', {k: key});
          rep = setInterval(() => fire('key', {k: key}), 110);
        });
        ['pointerup', 'pointerleave', 'pointercancel'].forEach(t => b.addEventListener(t, stop));
      } else {
        b.addEventListener('click', () => fire('key', {k: key}));
      }
    });
    document.querySelectorAll('[data-scroll]').forEach(b => {
      b.addEventListener('click', () => fire('scroll', {dx: -Number(b.dataset.scroll) * 400, dy: 0}));
    });

    setMode(mode);
    poll();
    let tick = 0;
    setInterval(() => { if (mode === 'transport' || ++tick % 2 === 0) poll(); }, 500);
    </script>
    </body>
    </html>
    """#
}
