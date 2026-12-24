import Foundation
import Combine
import RGCxrClient

// Loaded only on demand by the iOS UTS adapter. All session state lives on main.
@objc(ZWRokidSession)
public final class RokidSession: NSObject {
    private static let shared = RokidSession()
    private var client: RGCxrClient { CxrClient.shared }
    private var subscriptions = Set<AnyCancellable>()
    private var listener: NSObject?
    private var pending: [String: NSObject] = [:]
    private var running = false
    private var initialized = false
    private var connected = false
    private var sn = ""
    private var recording = false
    private var pcm = Data()
    private var sequence = 0
    private let recordType = "agent"

    @objc(run:reply:)
    public static func run(_ request: NSArray, reply: NSObject) {
        guard let args = request as? [String], args.count == 2 else { return }
        if Thread.isMainThread { shared.execute(args[0], args[1], reply) }
        else { DispatchQueue.main.async { shared.execute(args[0], args[1], reply) } }
    }

    private func send(_ target: NSObject?, _ kind: String, _ data: [String: Any] = [:]) {
        guard let target, let bytes = try? JSONSerialization.data(withJSONObject: data),
              let json = String(data: bytes, encoding: .utf8) else { return }
        _ = target.perform(NSSelectorFromString("deliver:"), with: [kind, json] as NSArray)
    }

    private func finish(_ key: String, _ id: NSObject, _ error: String? = nil) {
        guard pending[key] === id else { return }
        pending[key] = nil
        if let error { send(id, error) } else { send(id, "ok", state()) }
    }

    private func state() -> [String: Any] {
        let auth = client.auth.isAuthenticated()
        return ["ready": running && auth && !sn.isEmpty, "hasToken": auth,
                "cxrConnected": connected && auth, "sceneReady": running,
                "glassBtConnected": running && !sn.isEmpty, "sn": sn,
                "deviceName": client.auth.currentDeviceName ?? "", "streamStarted": recording]
    }

    private func subscribe() {
        guard subscriptions.isEmpty else { return }
        if !initialized {
            _ = CxrClient.initialize(mode: .customView, options: .init(appDisplayName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String))
            initialized = true
        }
        var config = client.auth.config
        config.callbackScheme = "mlsrokid"
        client.auth.config = config
        client.auth.statePublisher.receive(on: DispatchQueue.main).sink { [weak self] value in
            guard let self else { return }
            switch value {
            case .expired, .notAuthenticated:
                if self.connected { self.closed() }
                self.connected = false
            default: break
            }
        }.store(in: &subscriptions)
        client.customViewRunningEventPublisher.receive(on: DispatchQueue.main).sink { [weak self] value in
            guard let self else { return }
            if value.isRunning && self.connected {
                self.running = true
                self.readDevice()
            } else if self.running { self.closed() }
        }.store(in: &subscriptions)
        client.deviceInfoEventPublisher.receive(on: DispatchQueue.main).sink { [weak self] info in
            self?.device(info)
        }.store(in: &subscriptions)
        client.audioEventPublisher.receive(on: DispatchQueue.main).sink { [weak self] event in
            guard let self, self.recording, self.running else { return }
            switch event {
            case .started: self.started()
            case .stream(let packet):
                self.started()
                self.pcm.append(packet.data)
                while self.pcm.count >= 6400 { self.flush(6400, final: false) }
            @unknown default: break
            }
        }.store(in: &subscriptions)
    }

    private func readDevice() {
        guard let id = pending["open"], running else { return }
        _ = client.getDeviceInfo { info in
            DispatchQueue.main.async {
                guard self.pending["open"] === id, let info else { return }
                self.device(info)
            }
        }
    }

    private func device(_ info: RGCxrDeviceInfo) {
        guard running, connected, let value = info.sn?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return }
        if !sn.isEmpty && sn != value {
            closed()
            send(listener, "customViewError", ["message":"眼镜已切换，请重新连接"])
            return
        }
        sn = value
        if let id = pending["open"] {
            finish("open", id)
            send(listener, "customViewOpened", state())
        }
        send(listener, "glassDeviceInfo", state())
    }

    private func started() {
        guard let id = pending["start"] else { return }
        finish("start", id)
        send(listener, "audioStateChanged", state())
    }

    private func flush(_ count: Int, final: Bool) {
        guard count > 0 else { return }
        let data = pcm.prefix(count)
        pcm.removeFirst(count)
        sequence += 1
        send(listener, "audioChunk", ["base64":data.base64EncodedString(), "sequence":sequence,
                                      "bytes":count, "final":final])
    }

    private func stop() {
        if let id = pending["start"] { finish("start", id, "眼镜录音已取消") }
        guard recording else { return }
        recording = false
        _ = client.stopRecord(recordType)
        flush(pcm.count, final: true)
        send(listener, "audioStateChanged", state())
    }

    private func closed() {
        stop()
        running = false
        sn = ""
        if let id = pending["open"] { finish("open", id, "眼镜场景已关闭") }
        send(listener, "customViewClosed", state())
    }

    private func execute(_ op: String, _ input: String, _ id: NSObject) {
        if op == "listen" { listener = id; return }
        if op == "detach" { listener = nil; return }
        if op == "url" {
            if pending["auth"] != nil, let url = URL(string: input) { _ = client.handleOpenURL(url) }
            return
        }
        subscribe()
        guard pending[op] == nil else { send(id, "眼镜操作正在进行"); return }
        pending[op] = id
        DispatchQueue.main.asyncAfter(deadline: .now() + (op == "auth" ? 75 : 10)) { [weak id] in
            guard let id, self.pending[op] === id else { return }
            self.finish(op, id, op == "open" ? "眼镜未运行或未返回设备 SN，请检查连接" : "Rokid 操作超时，请重试")
            if op == "start" { self.stop() }
        }
        switch op {
        case "init": finish(op, id)
        case "auth":
            guard client.isRokidAppInstalled() else { finish(op,id,"请先安装并登录 Rokid AI"); return }
            if client.auth.isAuthenticated(), let token = client.auth.currentToken, !token.isEmpty {
                pending[op] = nil
                send(id,"ok",["token":token])
                return
            }
            client.auth.authenticate(scopes: [.deviceManage, .microphone], bundleId: Bundle.main.bundleIdentifier,
                                     appName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) { result in
                DispatchQueue.main.async {
                    guard self.pending[op] === id else { return }
                    switch result {
                    case .success(let auth):
                        self.pending[op] = nil
                        self.send(id,"ok",["token":auth.token])
                    case .failure(let error): self.finish(op,id,error.localizedDescription)
                    }
                }
            }
        case "connect":
            connected = !input.isEmpty && client.auth.isAuthenticated() && client.auth.currentToken == input
            finish(op,id,connected ? nil : "眼镜授权已过期，请重新授权")
        case "open":
            guard connected && client.auth.isAuthenticated() else { finish(op,id,"请先授权眼镜"); return }
            if running { readDevice(); return }
            if let error = client.openCustomView(input, callback: { ok, code in
                DispatchQueue.main.async {
                    guard self.pending[op] === id else { return }
                    if !ok { self.finish(op,id,"眼镜场景打开失败 (\(code ?? -1))") }
                    else if self.running { self.readDevice() }
                }
            }) { finish(op,id,"眼镜场景不可用 \(error)") }
        case "update":
            guard running else { finish(op,id,"眼镜场景未运行"); return }
            if let error = client.updateCustomView(input, callback: { ok in
                DispatchQueue.main.async { self.finish(op,id,ok ? nil : "提词更新失败") }
            }) { finish(op,id,"提词更新失败 \(error)") }
        case "start":
            guard running, connected, !sn.isEmpty, client.auth.isAuthenticated(), listener != nil else {
                finish(op,id,"请先连接眼镜并打开场景"); return
            }
            if recording { finish(op,id); return }
            sequence = 0
            recording = true
            if let error = client.startRecord(recordType, codec: .pcm, mode: .antClose) {
                recording = false
                finish(op,id,"眼镜录音失败 \(error)")
            }
        case "stop": stop(); finish(op,id)
        case "close":
            stop()
            guard running else { finish(op,id); return }
            if let error = client.closeCustomView(callback: { ok in
                DispatchQueue.main.async {
                    guard self.pending[op] === id else { return }
                    if ok && self.running { self.closed() }
                    self.finish(op,id,ok ? nil : "眼镜场景关闭失败")
                }
            }) { finish(op,id,"眼镜场景关闭失败 \(error)") }
        case "release":
            stop()
            if running { _ = client.closeCustomView(callback: nil) }
            closed()
            connected = false
            subscriptions.removeAll()
            listener = nil
            for (key, other) in pending where key != op { finish(key,other,"眼镜会话已结束") }
            finish(op,id)
        default: finish(op,id,"未知眼镜操作")
        }
    }
}
