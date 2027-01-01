import SwiftUI
import WebKit
import Combine

// MARK: 会话 —— 一次「切到视频」到「切回唱片」之间的全部状态

@MainActor
final class VideoSession: ObservableObject {
    enum Phase: Equatable {
        case finding, loading, live
        case failed(String, retry: Bool)
    }

    @Published private(set) var track: Track?
    @Published private(set) var phase: Phase = .finding
    @Published private(set) var link: VideoLink?
    @Published private(set) var web: VideoWebPlayer?
    @Published private(set) var candidates: [VideoCandidate] = []
    @Published private(set) var searching = false
    @Published var pickerOpen = false
    /// 视频进度单独一个对象，理由同 PlaybackClock
    let clock = PlaybackClock()

    private static weak var current: VideoSession?

    private let player = PlayerController.shared
    private var work: Task<Void, Never>?
    private var watchers: Set<AnyCancellable> = []
    private var resumeOnLeave = false
    private var ended = false
    private var yieldUntil = Date.distantPast
    /// 视频从音乐的哪一秒接着放；连播到下一首时从头
    private var startAt: Double = 0
    /// 连播时放不了的视频自动跳过，连着几首都不行就停下
    private var advance: Task<Void, Never>?
    private var prefetch: Task<Void, Never>?
    private var following = false
    private var misses = 0
    /// 这个视频实际看了多久；只点开扫一眼的不存
    private var watched: Double = 0

    var isActive: Bool { track != nil }
    /// 视频时间轴就是这首歌的时间轴
    var inSync: Bool { phase == .live && link?.isOrigin == true }

    func enter(_ t: Track) {
        guard track != t else { return }
        leave(resume: false)
        track = t
        Self.current = self
        resumeOnLeave = player.isPlaying
        startAt = player.progress
        following = false
        misses = 0
        player.videoOnStage = true
        if player.isPlaying { player.toggle() }
        watch()
        find()
    }

    /// 切到另一首歌（上一首 / 下一首 / 自动连播）：留在视频里放那一首。
    /// 播放器不重建，全屏看的时候才不会被弹出来
    private func follow(_ t: Track) {
        stopWork()
        web?.pause()
        track = t
        link = nil
        candidates = []
        searching = false
        pickerOpen = false
        startAt = 0
        clock.progress = 0
        resumeOnLeave = true
        following = true
        yieldUntil = .distantPast
        find()
    }

    private func stopWork() {
        work?.cancel()
        work = nil
        advance?.cancel()
        advance = nil
        prefetch?.cancel()
        prefetch = nil
    }

    /// resume：切回唱片时把进视频前在播的音乐接着放
    func leave(resume: Bool) {
        guard let t = track else { return }
        let position = inSync && !ended ? clock.progress : 0
        stopWork()
        player.videoOnStage = false
        watchers = []
        Self.current = nil
        closePlayer()
        track = nil
        link = nil
        phase = .finding
        candidates = []
        searching = false
        pickerOpen = false

        guard resume, resumeOnLeave, !player.isPlaying, player.current == t else { return }
        if position > 0 { player.seek(toSeconds: position) }
        player.toggle()
    }

    func retry() {
        advance?.cancel()
        if let link { start(link) } else { find() }
    }

    func openPicker() {
        pickerOpen = true
        advance?.cancel()
        guard candidates.isEmpty, !searching, let t = track else { return }
        searching = true
        Task {
            let found = await VideoFinder.search(t)
            guard track == t else { return }
            candidates = found
            searching = false
        }
    }

    func choose(_ id: String) {
        guard let t = track else { return }
        pickerOpen = false
        stopWork()
        following = false
        let origin = link?.originID
        let picked = VideoLink(videoID: id, isOrigin: id == origin, originID: origin)
        if !t.isPreview { VideoStore.shared.set(picked, for: t.id) }
        start(picked)
    }

    func openInBrowser() {
        guard let t = track else { return }
        advance?.cancel()
        web?.pause()
        let url = link.flatMap { YouTubeLink.watchURL($0.videoID) }
            ?? YouTubeLink.searchURL(VideoFinder.query(for: t))
        if let url { NSWorkspace.shared.open(url) }
    }

    // MARK: 找视频

    private func find() {
        guard let t = track else { return }
        phase = .finding
        work?.cancel()
        work = Task {
            let found = await resolve(t)
            guard !Task.isCancelled else { return }
            if let found {
                start(found)
            } else if AcquireService.ytdlp == nil {
                closePlayer()
                phase = .failed("找不到 yt-dlp，没法搜视频", retry: false)
            } else {
                // yt-dlp 断网和搜不到都是空结果，分不出来
                fail(candidates.isEmpty ? "没搜到视频，也可能是网络不通" : "没找到合适的视频",
                     retry: candidates.isEmpty)
            }
        }
    }

    private func resolve(_ t: Track) async -> VideoLink? {
        if t.isPreview {
            return YouTubeLink.validID(t.id.deletingPathExtension().lastPathComponent)
                .map { VideoLink(videoID: $0, isOrigin: true, originID: $0) }
        }
        if let saved = await VideoStore.shared.link(for: t.id) { return saved }
        if let id = await VideoFinder.embeddedID(in: t.id) {
            let found = VideoLink(videoID: id, isOrigin: true, originID: id)
            VideoStore.shared.set(found, for: t.id)
            return found
        }
        guard !Task.isCancelled else { return nil }
        let list = await VideoFinder.search(t)
        guard !Task.isCancelled else { return nil }
        if t == track { candidates = list }
        guard let best = VideoFinder.pick(from: list, for: t) else { return nil }
        let found = VideoLink(videoID: best.id, isOrigin: false)
        VideoStore.shared.set(found, for: t.id)
        return found
    }

    // MARK: 播放器

    private func start(_ l: VideoLink) {
        link = l
        phase = .loading
        watched = 0
        var file = VideoCache.shared.file(for: l.videoID)
        // 本地和在线是两种页面，互换要重开播放器。正全屏看在线视频时继续在线放，免得弹出全屏
        if let web, !web.isLocal, web.view.fullscreenState != .notInFullscreen { file = nil }
        if let web, web.load(videoID: l.videoID, start: l.isOrigin ? startAt : 0, file: file) {
            ended = false
            clock.progress = 0
            return
        }
        closePlayer()
        let w = VideoWebPlayer(videoID: l.videoID,
                               start: l.isOrigin ? startAt : 0,
                               file: file,
                               volume: player.volume)
        w.onEvent = { [weak self, weak w] event in
            guard let self, let w, self.web === w else { return }
            self.handle(event)
        }
        web = w
    }

    private func closePlayer() {
        web?.tearDown()
        web = nil
        ended = false
        clock.progress = 0
    }

    private func handle(_ event: VideoWebPlayer.Event) {
        switch event {
        case .ready:
            if phase == .loading { phase = .live }
        case .playing:
            if phase == .loading { phase = .live }
            guard phase == .live else { return }
            ended = false
            misses = 0
            prepareNext()
            guard player.isPlaying else { return }
            if Date() < yieldUntil {
                web?.pause()
            } else {
                player.toggle()
                resumeOnLeave = true
            }
        case .ended:
            // 刚换片时，上一个视频的结束事件可能晚到
            guard phase == .live, !ended else { return }
            ended = true
            // 音乐在放说明用户已经把声音切回音乐了，由音乐自己接下一首
            if !player.isPlaying, !pickerOpen { player.skip(1) }
        case .time(let t):
            guard phase == .live else { return }
            let step = t - clock.progress
            clock.progress = t
            guard let web, !web.isLocal, let id = link?.videoID, step > 0, step < 2 else { return }
            watched += step
            if watched >= 30 { VideoCache.shared.store(id) }
        case .blocked:
            // 本地那份坏了：删掉，改回在线放
            if let web, web.isLocal, let link {
                VideoCache.shared.remove(link.videoID)
                closePlayer()
                start(link)
                return
            }
            fail("这个视频不能在这里播放", retry: false)
        case .unreachable:
            fail("连不上 YouTube，检查一下网络", retry: true)
        }
    }

    private func fail(_ message: String, retry: Bool) {
        closePlayer()
        phase = .failed(message, retry: retry)
        // 网络不通时跳到下一首也一样放不了，留在原地等用户重试
        guard following, !retry, misses < 3 else { return }
        misses += 1
        advance = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.player.skip(1)
        }
    }

    /// 没有来源地址的歌要搜几秒，趁这首在放先把下一首的视频找好
    private func prepareNext() {
        guard prefetch == nil, let next = player.neighbor(1)?.track, next != track else { return }
        prefetch = Task { [weak self] in _ = await self?.resolve(next) }
    }

    // MARK: 和音乐、窗口、键盘的配合

    private func watch() {
        player.$isPlaying.dropFirst().sink { [weak self] playing in
            guard let self, playing else { return }
            // 用户主动放音乐：视频让位。让位后可能还有一个在途的「开始播放」事件，不能反过来压住音乐
            self.yieldUntil = Date().addingTimeInterval(1)
            self.resumeOnLeave = false
            self.web?.pause()
        }.store(in: &watchers)
        player.$current.dropFirst().sink { [weak self] t in
            guard let self, t != self.track else { return }
            if let t { self.follow(t) } else { self.leave(resume: false) }
        }.store(in: &watchers)
        player.$volume.dropFirst().sink { [weak self] v in
            self?.web?.setVolume(v)
        }.store(in: &watchers)
        // 点红灯只是隐藏主窗，视图不会消失，视频得自己停
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
            .sink { [weak self] note in
                guard let web = self?.web, let w = note.object as? NSWindow,
                      w === web.view.window, web.view.fullscreenState == .notInFullscreen,
                      !w.isVisible, !w.isMiniaturized else { return }
                web.pause()
            }.store(in: &watchers)
    }

    /// 视频在台上时 Esc / 空格先归视频用，返回 true 表示已处理。
    /// 由 RootView 的全局按键监听最先调用：本地监听按安装顺序执行，这里自己装一个轮不到
    static func handleKey(_ event: NSEvent) -> Bool {
        current?.consume(event) ?? false
    }

    private func consume(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            if let web, web.view.fullscreenState != .notInFullscreen {
                web.exitFullscreen()
                return true
            }
            if pickerOpen {
                pickerOpen = false
                return true
            }
            return false
        }
        if event.keyCode == 49, phase == .live, !player.isPlaying,
           !(NSApp.keyWindow?.firstResponder is NSTextView) {
            web?.togglePlay()
            return true
        }
        return false
    }
}

// MARK: 内嵌播放器（官方 IFrame Player API）

@MainActor
final class VideoWebPlayer: NSObject {
    enum Event {
        case ready, playing, ended
        case time(Double)
        case blocked, unreachable
    }

    let view: WKWebView
    let isLocal: Bool
    var onEvent: ((Event) -> Void)?

    // 播放器要求页面有 https 来源，否则报 153；填 youtube.com 自己会报 152。
    // .localhost 是保留域名，不指向任何真实网站
    private static let base = URL(string: "https://app.localhost/")!
    private var pageLoaded = false
    /// 本地页面载入后要放的文件
    private var pending: (name: String, start: Int)?
    // 就绪前网页里还没有播放器可用，这段时间的暂停 / 音量先记着
    private var ready = false
    private var playWhenReady = true
    private var volume: Float
    private var timeout: Task<Void, Never>?

    init(videoID: String, start: Double, file: URL?, volume: Float) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.isElementFullscreenEnabled = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        view = WKWebView(frame: .zero, configuration: config)
        self.volume = volume
        isLocal = file != nil
        super.init()
        view.underPageBackgroundColor = .black
        view.navigationDelegate = self
        view.uiDelegate = self
        config.userContentController.add(WeakHandler(self), name: "punk")

        guard let id = YouTubeLink.validID(videoID) else {
            Task { onEvent?(.blocked) }
            return
        }
        if let file {
            let dir = file.deletingLastPathComponent()
            let page = dir.appendingPathComponent("player.html")
            try? Self.localPage.write(to: page, atomically: true, encoding: .utf8)
            pending = (file.lastPathComponent, Self.whole(start))
            view.loadFileURL(page, allowingReadAccessTo: dir)
        } else {
            view.loadHTMLString(Self.page(id: id, start: Self.whole(start)), baseURL: Self.base)
        }
        armTimeout()
    }

    private static func whole(_ s: Double) -> Int { s.isFinite ? Int(max(0, s)) : 0 }

    private func armTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            self?.onEvent?(.unreachable)
        }
    }

    /// 在同一个播放器里换片；还没就绪时返回 false，由调用方重建
    func load(videoID: String, start: Double, file: URL?) -> Bool {
        guard ready, isLocal == (file != nil), let id = YouTubeLink.validID(videoID) else { return false }
        playWhenReady = true
        armTimeout()
        if isLocal {
            run("punkLoad('\(id).mp4', \(Self.whole(start)))")
        } else {
            run("last = -1; pl.loadVideoById({videoId: '\(id)', startSeconds: \(Self.whole(start))})")
        }
        return true
    }

    func pause() {
        playWhenReady = false
        run("pl.pauseVideo()")
    }

    func togglePlay() { run("punkToggle()") }

    func setVolume(_ v: Float) {
        volume = v
        run("pl.setVolume(\(Int(min(max(v, 0), 1) * 100)))")
    }

    func exitFullscreen() { view.closeAllMediaPresentations(completionHandler: nil) }

    /// 只松开引用的话，网页进程可能晚一步才退，声音会拖尾
    func tearDown() {
        timeout?.cancel()
        onEvent = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.closeAllMediaPresentations(completionHandler: nil)
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
        view.removeFromSuperview()
    }

    private func run(_ js: String) {
        guard ready else { return }
        view.evaluateJavaScript(js, completionHandler: nil)
    }

    fileprivate func receive(_ body: Any) {
        guard let m = body as? [String: Any], let kind = m["k"] as? String else { return }
        switch kind {
        case "page":
            guard let p = pending else { return }
            pending = nil
            view.evaluateJavaScript("punkLoad('\(p.name)', \(p.start)); 0", completionHandler: nil)
        case "ready":
            timeout?.cancel()
            ready = true
            setVolume(volume)
            if playWhenReady { run("pl.playVideo()") }
            onEvent?(.ready)
        case "state":
            switch m["v"] as? Int {
            case 1:
                timeout?.cancel()
                onEvent?(.playing)
            case 0: onEvent?(.ended)
            default: break
            }
        case "time":
            if let t = m["v"] as? Double, t.isFinite { onEvent?(.time(t)) }
        case "error":
            timeout?.cancel()
            onEvent?(.blocked)
        case "offline":
            timeout?.cancel()
            onEvent?(.unreachable)
        default: break
        }
    }

    /// 和在线页面暴露同一套 pl 接口，外面不用区分
    private static let localPage = """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <style>html,body,video{margin:0;width:100%;height:100%;background:#000;overflow:hidden;border:0}</style>
        </head><body><video controls playsinline></video><script>
        var v = document.querySelector('video'), ready = false, last = -1, from = 0;
        var pl = {
          playVideo: function () { v.play().catch(function () {}); },
          pauseVideo: function () { v.pause(); },
          setVolume: function (n) { v.volume = n / 100; },
          getPlayerState: function () { return v.ended ? 0 : v.paused ? 2 : 1; },
          getCurrentTime: function () { return v.currentTime; },
          getDuration: function () { return v.duration; },
          seekTo: function (t) { v.currentTime = t; }
        };
        function say(k, x) { webkit.messageHandlers.punk.postMessage({k: k, v: x}); }
        function punkToggle() { if (v.paused) pl.playVideo(); else v.pause(); }
        function punkLoad(name, start) { last = -1; from = start; v.src = name; }
        v.onloadedmetadata = function () {
          if (from > 0 && from < v.duration) v.currentTime = from;
          if (ready) pl.playVideo(); else { ready = true; say('ready', 0); }
        };
        v.onplaying = function () { say('state', 1); };
        v.onended = function () { say('state', 0); };
        v.onerror = function () { say('error', 0); };
        setInterval(function () {
          if (!ready || v.currentTime === last) return;
          last = v.currentTime; say('time', last);
        }, 250);
        say('page', 0);
        </script></body></html>
        """

    private static func page(id: String, start: Int) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,#p{margin:0;width:100%;height:100%;background:#000;overflow:hidden;border:0}</style>
        </head><body><div id="p"></div><script>
        var pl, ready = false, last = -1;
        function say(k, v) { webkit.messageHandlers.punk.postMessage({k: k, v: v}); }
        function punkToggle() {
          var s = pl.getPlayerState();
          if (s === 1 || s === 3) pl.pauseVideo(); else pl.playVideo();
        }
        function onYouTubeIframeAPIReady() {
          pl = new YT.Player('p', {
            width: '100%', height: '100%', videoId: '\(id)',
            playerVars: {start: \(start), playsinline: 1, rel: 0, hl: 'zh-CN', origin: location.origin},
            events: {
              onReady: function () { ready = true; say('ready', 0); },
              onStateChange: function (e) { say('state', e.data); },
              onError: function (e) { say('error', e.data); }
            }
          });
        }
        setInterval(function () {
          if (!ready) return;
          var t = pl.getCurrentTime();
          if (t !== last) { last = t; say('time', t); }
        }, 250);
        </script><script src="https://www.youtube.com/iframe_api" onerror="say('offline', 0)"></script>
        </body></html>
        """
    }
}

extension VideoWebPlayer: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = action.targetFrame else {
            openOutside(action.request.url)
            return decisionHandler(.cancel)
        }
        guard target.isMainFrame else { return decisionHandler(.allow) }
        // 主页面只加载一次，之后任何跳转（点链接、右键重新加载）都不在 app 里走
        if !pageLoaded {
            pageLoaded = true
            return decisionHandler(.allow)
        }
        if action.navigationType == .linkActivated { openOutside(action.request.url) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        openOutside(action.request.url)
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        timeout?.cancel()
        onEvent?(.unreachable)
    }

    private func openOutside(_ url: URL?) {
        guard let url, url.scheme == "https" || url.scheme == "http" else { return }
        pause()
        NSWorkspace.shared.open(url)
    }
}

/// WKUserContentController 强引用处理者，直接传 self 会互相拽住释放不掉
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var owner: VideoWebPlayer?
    init(_ owner: VideoWebPlayer) { self.owner = owner }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        // 播放器 iframe 里的第三方脚本也能发消息，只认自己的页面
        guard message.frameInfo.isMainFrame else { return }
        owner?.receive(message.body)
    }
}

private struct VideoSurface: NSViewRepresentable {
    let web: VideoWebPlayer

    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 16
        box.layer?.masksToBounds = true
        web.view.frame = box.bounds
        web.view.autoresizingMask = [.width, .height]
        box.addSubview(web.view)
        return box
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: 界面

/// 「唱片 / 视频」切换
struct StageSwitch: View {
    let video: Bool
    let showDisc: () -> Void
    let showVideo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            chip("唱片", active: !video, action: showDisc)
            chip("视频", active: video, action: showVideo)
        }
    }

    private func chip(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundColor(active ? .white : .punkText.opacity(0.6))
                .padding(.horizontal, 13).padding(.vertical, 6)
                .background(
                    Capsule().fill(active ? Color.punkTeal : Color.white.opacity(0.06))
                        .overlay(Capsule().stroke(
                            active ? Color.punkTeal : Color.white.opacity(0.08), lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
    }
}

struct VideoStage: View {
    @ObservedObject var session: VideoSession

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Color.punkSurface)
                if let web = session.web {
                    VideoSurface(web: web).id(ObjectIdentifier(web))
                }
                overlay
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .shadow(color: .black.opacity(0.45), radius: 28, y: 16)

            HStack(spacing: 8) {
                if case .failed(_, retry: true) = session.phase {
                    StageButton(label: "重试", action: session.retry)
                }
                StageButton(label: "换一个", action: session.openPicker)
                    .popover(isPresented: $session.pickerOpen, arrowEdge: .bottom) {
                        VideoPicker(session: session)
                    }
                StageButton(label: "在浏览器打开", action: session.openInBrowser)
            }
        }
    }

    @ViewBuilder private var overlay: some View {
        switch session.phase {
        case .finding, .loading:
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Color.punkSurface)
                ProgressView().controlSize(.small)
            }
        case .failed(let message, _):
            Text(message)
                .font(.system(size: 13))
                .foregroundColor(.punkText.opacity(0.55))
                .padding(.horizontal, 24)
        case .live:
            EmptyView()
        }
    }
}

private struct StageButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundColor(.punkText.opacity(0.6))
                .padding(.horizontal, 13).padding(.vertical, 6)
                .background(
                    Capsule().fill(Color.white.opacity(0.06))
                        .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
    }
}

private struct VideoPicker: View {
    @ObservedObject var session: VideoSession

    /// 来源视频不在搜索结果里时补在最前面，否则换掉之后就回不去了
    private var rows: [VideoCandidate] {
        guard let origin = session.link?.originID, let track = session.track,
              !session.candidates.contains(where: { $0.id == origin }) else { return session.candidates }
        return [VideoCandidate(id: origin, title: track.displayTitle, channel: "原始来源",
                               durationString: "", seconds: 0)] + session.candidates
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows) { c in
                row(c, active: c.id == session.link?.videoID)
            }
            if session.searching {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            } else if session.candidates.isEmpty {
                Text("没搜到其他视频")
                    .font(.system(size: 12))
                    .foregroundColor(.punkText.opacity(0.4))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
        }
        .padding(8)
        .frame(width: 340)
        .background(Color.punkSurface)
    }

    private func row(_ c: VideoCandidate, active: Bool) -> some View {
        Button { session.choose(c.id) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title.simplifiedCN)
                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                        .foregroundColor(.punkText)
                        .lineLimit(1)
                    Text(c.channel.simplifiedCN)
                        .font(.system(size: 11))
                        .foregroundColor(.punkText.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(c.durationString)
                    .font(.system(size: 11))
                    .foregroundColor(.punkText.opacity(0.4))
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(active ? Color.punkTeal.opacity(0.35) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
