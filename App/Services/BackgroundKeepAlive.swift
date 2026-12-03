// Lock-screen silent audio background keep-alive adapted from CarWithin.
import AVFoundation
import Foundation

/// 手机锁屏放兜里持续推流保活服务：
/// 使用循环 8kHz 单声道静音 WAV + `.playback` & `.mixWithOthers`（绝不打断音乐或蓝牙耳机通话），
/// 并内置中断恢复监听与 2 秒看门狗自动重启。
final class BackgroundKeepAlive {
    private var player: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []
    private var watchdog: Timer?
    private var restarts = 0
    private(set) var isRunning = false
    var onLog: ((String) -> Void)?

    @discardableResult
    func start() -> Bool {
        if !Thread.isMainThread {
            return DispatchQueue.main.sync { startOnMain() }
        }
        return startOnMain()
    }

    private func startOnMain() -> Bool {
        guard !isRunning else { return true }
        guard startSilentPlayback(reason: nil) else { return false }
        isRunning = true
        restarts = 0

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self?.revive(reason: "音频中断结束")
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                self?.player = nil
                self?.revive(reason: "系统媒体服务重置")
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isRunning, self.player?.isPlaying != true else { return }
                self.revive(reason: "音频路由变更")
            }
        ]

        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, self.isRunning, self.player?.isPlaying != true else { return }
            self.revive(reason: "静音保活中断")
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
        onLog?("锁屏后台保活已开启（不打断音乐/耳机）")
        return true
    }

    func stop() {
        if Thread.isMainThread {
            stopOnMain()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.stopOnMain()
            }
        }
    }

    private func stopOnMain() {
        guard isRunning else { return }
        isRunning = false
        watchdog?.invalidate()
        watchdog = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        onLog?("锁屏后台保活已关闭")
    }

    private func revive(reason: String) {
        guard isRunning else { return }
        restarts += 1
        let ok = startSilentPlayback(reason: reason)
        if restarts <= 3 || restarts % 10 == 0 {
            onLog?(ok ? "锁屏保活已自动恢复（\(reason)）" : "锁屏保活恢复失败（\(reason)）")
        }
    }

    private func startSilentPlayback(reason: String?) -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let p = try player ?? AVAudioPlayer(data: Self.silentWAV)
            p.numberOfLoops = -1
            p.volume = 0.0
            self.player = p
            guard p.play() else {
                self.player = nil
                return false
            }
            return true
        } catch {
            if reason == nil {
                onLog?("锁屏保活启动失败：\(error.localizedDescription)")
            }
            return false
        }
    }

    private static let silentWAV: Data = {
        let rate: UInt32 = 8_000
        let dataBytes = rate * 2
        var wav = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes)
        wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        wav.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        wav.append(Data(count: Int(dataBytes)))
        return wav
    }()

    deinit { stop() }
}
