import AVFoundation
import AppKit
import UniformTypeIdentifiers
import ImageIO
import Accelerate

final class SourceAudioTrack: Identifiable {
    typealias Rendered = (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)

    let id: Int32
    let track: AVAssetTrack
    let range: CMTimeRange
    let start: Double
    let rate: Double
    let channels: Int
    let language: String?
    let name: String?
    fileprivate let cacheID: Int32?
    let speechSource: Transcripts.Source
    fileprivate var waveformJob: Task<Void, Never>?
    fileprivate var waveform: Waveform?
    fileprivate var reversedWaveform: Waveform?
    fileprivate var reverseJob: Task<Void, Never>?
    fileprivate var enhanceJob: Task<Void, Never>?
    fileprivate var enhanceProgress: Double?
    fileprivate(set) var reversedAudio: Rendered?
    fileprivate(set) var enhancedAudio: [Rendered]?

    init?(_ track: AVAssetTrack, url: URL, multiple: Bool) async {
        guard let (decodable, range, scale) = try? await track.load(.isDecodable, .timeRange, .naturalTimeScale),
              decodable, range.duration.seconds > 0, range.end.seconds.isFinite else { return nil }
        self.track = track
        self.range = range
        id = track.trackID
        cacheID = multiple ? id : nil
        start = await Self.firstSegment(of: track, in: range).seconds
        let key = ReverseAudio.cacheName(for: url, trackID: start > 0 ? id : cacheID)
        speechSource = Transcripts.Source(url: url, trackID: id, cacheName: key)
        let formats = try? await track.load(.formatDescriptions)
        let format = formats?.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        rate = format?.mSampleRate ?? Double(scale)
        channels = Int(format?.mChannelsPerFrame ?? 0)
        let codes = try? await track.load(.extendedLanguageTag, .languageCode)
        let code = codes?.0 ?? codes?.1
        language = code == "und" ? nil : code
        let metadata = try? await track.load(.metadata)
        let title = metadata?.first { $0.commonKey == .commonKeyTitle }
        name = try? await title?.load(.stringValue)
    }

    /// The track's time range can include an empty edit before its first sample.
    fileprivate static func firstSegment(of track: AVAssetTrack, in range: CMTimeRange) async -> CMTime {
        let segments = try? await track.load(.segments)
        return segments?.first { !$0.isEmpty }?.timeMapping.target.start ?? range.start
    }
}

/// Loaded AVFoundation objects for one imported file.
final class MediaRuntime: @unchecked Sendable {
    let asset: AVURLAsset
    var videoTrack: AVAssetTrack?
    var videoRange = CMTimeRange.zero
    var audioSources: [SourceAudioTrack] = []
    var audioTrack: AVAssetTrack? { audioSources.first?.track }

    func audioSource(_ id: Int32?) -> SourceAudioTrack? {
        guard let id else { return audioSources.first }
        return audioSources.first { $0.id == id }
    }

    func reverseURL(for source: SourceAudioTrack) -> URL {
        ReverseAudio.cacheURL(for: asset.url, trackID: source.cacheID)
    }

    var orientation = CGImagePropertyOrientation.up
    var naturalSize = CGSize.zero
    /// How the picture is encoded: standard, HDR or Log.
    var sourceColor = SourceColor.standard
    /// How a clip of this file is read: an Apple Log clip whose .cube look is made for Log keeps its Log image.
    func color(for clip: Clip) -> SourceColor { sourceColor.isLog && clip.grade?.keepsLog == true ? .standard : sourceColor }
    /// Transparent footage must keep its alpha and the video layers underneath it.
    var hasAlpha = false
    /// Frames for playing the picture backwards.
    lazy var reverseFrames: ReverseFrames? = videoTrack.map {
        ReverseFrames(asset: asset, track: $0, naturalSize: naturalSize, tenBit: !sourceColor.isStandard,
                      readSettings: sourceColor.readSettings)
    }
    /// HDR clips' frames kept in HDR (HLG, Rec.2020), for an HDR project playing them backwards. PQ is
    /// converted to HLG as it's read, so an HDR project has one kind of HDR.
    lazy var hdrFrames: ReverseFrames? = videoTrack.flatMap { track in
        sourceColor == .hlg || sourceColor == .pq
            ? ReverseFrames(asset: asset, track: track, naturalSize: naturalSize, tenBit: true, readSettings: SourceColor.hlgReadSettings)
            : nil
    }
    var generator: FrameGrabber?
    /// Filmstrip frames of an Apple Log file as its original Log image, for a clip whose look is made for Log.
    lazy var logGenerator: FrameGrabber = makeGenerator(maximumSize: CGSize(width: 320, height: 120),
                                                        tolerance: CMTime(value: 1, timescale: 4), keepLog: true)
    /// Two independent readers let a fast swipe request the next position
    /// while a long-GOP file is still decoding the previous one.
    lazy var viewerGenerator: FrameGrabber = makeGenerator(maximumSize: CGSize(width: 1920, height: 1920), tolerance: .zero)
    lazy var secondViewerGenerator: FrameGrabber = makeGenerator(maximumSize: CGSize(width: 1920, height: 1920), tolerance: .zero)

    init(asset: AVURLAsset) { self.asset = asset }

    /// A frame grabber for this file. HDR and Log frames are converted the same way as in playback,
    /// so library tiles, filmstrips and hover previews look like the timeline.
    func makeGenerator(maximumSize: CGSize, tolerance: CMTime? = nil, keepLog: Bool = false) -> FrameGrabber {
        if !sourceColor.isStandard, let track = videoTrack {
            return ColorFrameGrabber(asset: asset, track: track, naturalSize: naturalSize, orientation: orientation,
                                     color: keepLog && sourceColor.isLog ? .standard : sourceColor, maximumSize: maximumSize)
        }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = maximumSize
        if let tolerance {
            gen.requestedTimeToleranceBefore = tolerance
            gen.requestedTimeToleranceAfter = tolerance
        }
        return gen
    }
}

struct Waveform {
    let peaksPerSecond: Double
    /// Loudest of all channels, for drawing.
    let peaks: [Float]
    /// The first two channels on their own, for left and right meters (the same for mono).
    let left: [Float]
    let right: [Float]
    /// Average loudness (RMS) of each stretch, for drawing: shows the shape of dense music
    /// better than the very top of each peak.
    let rms: [Float]

    func reversed(duration: Double) -> Waveform {
        let count = Int((duration * peaksPerSecond).rounded())
        func mirror(_ values: [Float]) -> [Float] {
            Array(repeating: 0, count: max(0, count - values.count)) + values.prefix(count).reversed()
        }
        return Waveform(peaksPerSecond: peaksPerSecond, peaks: mirror(peaks), left: mirror(left),
                        right: mirror(right), rms: mirror(rms))
    }
}

struct ThumbKey: Hashable {
    let asset: UUID
    let ms: Int
    var keepLog = false
}

@MainActor
final class MediaStore: ObservableObject {
    private(set) var runtimes: [UUID: MediaRuntime] = [:]
    @Published private(set) var posters: [UUID: NSImage] = [:]
    private var thumbs: [ThumbKey: CGImage] = [:]
    private var pendingThumbs = Set<ThumbKey>()
    private var stills: [UUID: CGImage] = [:]
    /// Called when a file's enhanced sound is ready, so the timeline can be rebuilt with it.
    var onEnhanceReady: (() -> Void)?
    var onWaveformReady: ((UUID) -> Void)?
    /// Timestamped frames shared by the media viewer and timeline.
    let scrubCache = ScrubCache()
    /// Called when a file's reversed sound is ready, so the timeline can be rebuilt with it.
    var onReverseReady: (() -> Void)?

    /// Called (coalesced) when thumbnails or waveforms arrive so the timeline can redraw.
    var onVisualUpdate: (() -> Void)?
    private var visualUpdateScheduled = false

    private func notifyVisual() {
        guard !visualUpdateScheduled else { return }
        visualUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.visualUpdateScheduled = false
                self?.onVisualUpdate?()
            }
        }
    }

    // MARK: Import

    /// Probes a file and returns a library asset, converting through ffmpeg when AVFoundation can't read it.
    /// Pass `replacing` to point an existing library item at a new file: it keeps its identity and
    /// name, so every clip made from it follows. The new file must be the same kind of media.
    func importFile(_ url: URL, replacing old: MediaAsset? = nil) async -> MediaAsset? {
        let name = old?.name ?? url.deletingPathExtension().lastPathComponent
        let id = old?.id ?? UUID()
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()), type.conforms(to: .image) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
            var w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            var h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            if let o = props[kCGImagePropertyOrientation] as? UInt32, o >= 5 { swap(&w, &h) }
            guard w > 0, h > 0 else { return nil }
            if let old, old.kind != .image { return nil }
            let asset = MediaAsset(id: id, path: url.path, name: name, kind: .image, duration: 0, width: w, height: h, fps: 0, hasAudio: false)
            forget(id)
            loadStill(asset)
            return asset
        }

        var playable: String?
        var probed = await Self.probe(url)
        if probed == nil, let converted = await FFmpeg.makePlayable(url) {
            probed = await Self.probe(converted)
            playable = converted.path
        }
        guard let (rt, info) = probed else { return nil }
        if let old, old.kind != (rt.videoTrack != nil ? .video : .audio) { return nil }
        forget(id)
        let asset = MediaAsset(id: id, path: url.path, playablePath: playable, name: name,
                               kind: rt.videoTrack != nil ? .video : .audio,
                               duration: info.duration, width: info.width, height: info.height,
                               fps: info.fps, hasAudio: rt.audioTrack != nil)
        adopt(rt, for: asset)
        return asset
    }

    /// Re-attaches runtimes for assets coming from a saved project. When a converted copy has gone
    /// but its original is still there, the original is converted again; the new copies' paths are
    /// returned by asset id so the project can be updated.
    /// Files a project just opened is still loading: not drawn as missing until they turn out to be.
    private(set) var opening = Set<UUID>()

    /// A project's files about to load (marked before its first frame is drawn).
    func expect(_ assets: [MediaAsset]) {
        for a in assets where isOffline(a) { opening.insert(a.id) }
    }

    /// Whether to show a file as missing: not loaded, and not still loading.
    func looksOffline(_ asset: MediaAsset) -> Bool {
        isOffline(asset) && !opening.contains(asset.id)
    }

    /// Done loading a file, found or not: it's shown as it is.
    private func opened(_ id: UUID) {
        guard opening.remove(id) != nil else { return }
        notifyVisual()
    }

    func restore(_ assets: [MediaAsset]) async -> [UUID: String] {
        var reconverted: [UUID: String] = [:]
        expect(assets)
        var pending: [MediaAsset] = []
        for a in assets where runtimes[a.id] == nil {
            if a.kind == .image { loadStill(a) } else { pending.append(a) }
        }
        guard !pending.isEmpty else { return reconverted }
        // Probe media concurrently (bounded to 4 in flight) so large projects open much faster without thrashing disk.
        let concurrency = 4
        await withTaskGroup(of: (MediaAsset, MediaRuntime?, String?).self) { group in
            var next = 0
            func enqueue(_ a: MediaAsset) {
                group.addTask {
                    var asset = a
                    var converted: String?
                    if let playable = asset.playablePath, FileManager.default.fileExists(atPath: asset.path) {
                        let original = URL(fileURLWithPath: asset.path)
                        let current = playable == FFmpeg.cacheURL(for: original).path
                        let valid = current ? await FFmpeg.soundPlays(asset.url) : false
                        if !valid, let again = await FFmpeg.makePlayable(original) {
                            asset.playablePath = again.path
                            converted = again.path
                        }
                    }
                    guard FileManager.default.fileExists(atPath: asset.url.path),
                          let (rt, _) = await Self.probe(asset.url) else { return (asset, nil, converted) }
                    return (asset, rt, converted)
                }
            }
            while next < min(concurrency, pending.count) {
                enqueue(pending[next])
                next += 1
            }
            for await (asset, rt, converted) in group {
                if let converted { reconverted[asset.id] = converted }
                if let rt { adopt(rt, for: asset) }
                opened(asset.id)
                if next < pending.count {
                    enqueue(pending[next])
                    next += 1
                }
            }
        }
        return reconverted
    }

    func isOffline(_ asset: MediaAsset) -> Bool {
        asset.kind == .image ? stills[asset.id] == nil : runtimes[asset.id] == nil
    }

    private var tagURLs: [UUID: URL] = [:]

    // MARK: Files changed on disk

    private(set) var stamps: [UUID: MediaFileStamp] = [:]

    /// Items whose file is different now from when it was opened (saved over, re-exported), with how
    /// it is now. A file that's gone is offline instead, not changed.
    func changedOnDisk(_ assets: [MediaAsset]) -> [UUID: MediaFileStamp] {
        var changed: [UUID: MediaFileStamp] = [:]
        for a in assets {
            guard let was = stamps[a.id], let now = MediaFileStamp(a.path), now != was else { continue }
            changed[a.id] = now
        }
        return changed
    }

    /// Opens an item's file again, as it is on disk now: its picture, sound, length and everything made
    /// from it (thumbnails, waveform, scrub frames, what's seen and said in it) come from the new file.
    /// Returns the item as the new file describes it, keeping its identity and name.
    func reload(_ asset: MediaAsset) async -> MediaAsset? {
        let original = URL(fileURLWithPath: asset.path)
        for url in Set([original, asset.url]) {
            SceneTagStore.shared.forget(url)
            Transcripts.shared.forget(url)
            AnalysisWarmer.shared.forget(url)
        }
        // A converted copy is made again from the new original (named for it, so it's a new copy).
        guard let fresh = await importFile(original, replacing: asset) else { return nil }
        notifyVisual()
        return fresh
    }

    /// What a library item shows ("pool", "beach"), once it's been seen.
    func sceneTags(_ id: UUID) -> SceneTags? { tagURLs[id].flatMap { SceneTagStore.shared.tags(for: $0) } }

    func speechSource(_ id: UUID?, trackID: Int32? = nil) -> Transcripts.Source? {
        guard let id else { return nil }
        return runtimes[id]?.audioSource(trackID)?.speechSource
    }

    func speechSource(for clip: Clip) -> Transcripts.Source? {
        audioSource(for: clip)?.speechSource
    }

    func transcript(_ clip: Clip) -> Transcript? {
        speechSource(for: clip).flatMap { Transcripts.shared.transcript(for: $0) }
    }

    func audioSource(for clip: Clip) -> SourceAudioTrack? {
        guard let id = clip.assetID else { return nil }
        if let choice = clip.sourceAudio, stamps[id] != choice.file { return nil }
        return runtimes[id]?.audioSource(clip.sourceAudioTrackID)
    }

    func audioSourceIndex(for clip: Clip) -> Int? {
        guard let id = clip.assetID, let source = audioSource(for: clip) else { return nil }
        return runtimes[id]?.audioSources.firstIndex { $0 === source }
    }

    func hashAudio(_ clip: Clip, into h: inout Hasher) {
        var clip = clip
        clip.eq = nil
        h.combine(clip)
        guard let source = audioSource(for: clip) else { return }
        h.combine(ObjectIdentifier(source))
        if clip.playsBackwards { h.combine(source.reversedAudio != nil) }
        if clip.voiceIsolation?.on == true { h.combine(source.enhancedAudio != nil) }
    }

    /// What's said in a library item, if it's been heard yet.
    func transcript(_ id: UUID) -> Transcript? { speechSource(id).flatMap { Transcripts.shared.transcript(for: $0) } }

    func forget(_ id: UUID) {
        for source in runtimes[id]?.audioSources ?? [] {
            source.reverseJob?.cancel()
            source.enhanceJob?.cancel()
        }
        runtimes[id] = nil
        posters[id] = nil
        stills[id] = nil
        thumbs = thumbs.filter { $0.key.asset != id }
        pendingThumbs = pendingThumbs.filter { $0.asset != id }
        stamps[id] = nil
        scrubCache.forget(id)
    }

    private func adopt(_ rt: MediaRuntime, for asset: MediaAsset) {
        runtimes[asset.id] = rt
        stamps[asset.id] = MediaFileStamp(asset.path)
        if rt.videoTrack != nil {
            // Within a quarter second of each tile's time: with no tolerance AVFoundation hands back the
            // nearest keyframe, and in a file with few of them every tile showed the same picture.
            let gen = rt.makeGenerator(maximumSize: CGSize(width: 320, height: 120), tolerance: CMTime(value: 1, timescale: 4))
            rt.generator = gen
            makePoster(asset, rt)
            tagURLs[asset.id] = rt.asset.url
            if rt.sourceColor.isStandard { scrubCache.register(asset.id, url: rt.asset.url, duration: asset.duration) }
            // The background work (all of it reading the file) waits a moment, so the poster and the
            // timeline's frames, which someone is looking at, come first.
            later {
                // What it shows, for Media search and Magic: once, in the background.
                SceneTagStore.shared.make(rt.asset.url, isVideo: true, duration: asset.duration)
                // Its best moments, as Magic scores them: ready before Magic needs them.
                AnalysisWarmer.shared.warm(asset.url, kind: asset.kind, song: false)
            }
        }
        if let source = rt.audioSources.first {
            makeWaveform(asset.id, rt, source)
            // A song (sound only, 8 seconds or more): its tempo and beats, ready for Magic.
            if rt.videoTrack == nil, asset.duration >= 8 { AnalysisWarmer.shared.warm(asset.url, kind: asset.kind, song: true) }
            // What's said in it, for Magic and Media search: made once, in the background.
            if let source = speechSource(asset.id) { later { Transcripts.shared.make(source) } }
        }
    }

    /// Background work on a newly opened file, a few seconds on.
    private func later(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { work() } }
    }

    struct ProbeInfo {
        var duration = 0.0, width = 0, height = 0, fps = 0.0
    }

    nonisolated static func probe(_ url: URL) async -> (MediaRuntime, ProbeInfo)? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let (tracks, playable) = try? await asset.load(.tracks, .isPlayable), playable else { return nil }
        let rt = MediaRuntime(asset: asset)
        var info = ProbeInfo()
        let multiple = tracks.filter { $0.mediaType == .audio }.count > 1
        for t in tracks {
            if t.mediaType == .video, rt.videoTrack == nil {
                guard let (decodable, size, tf, rate, range) = try? await t.load(.isDecodable, .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange),
                      decodable, size.width > 0, range.duration.seconds > 0 else { continue }
                rt.videoTrack = t
                rt.videoRange = range
                rt.naturalSize = size
                let rect = CGRect(origin: .zero, size: size).applying(tf)
                info.width = Int(abs(rect.width).rounded())
                info.height = Int(abs(rect.height).rounded())
                info.fps = Double(rate)
                rt.orientation = orientation(for: tf)
                rt.sourceColor = SourceColor.of(t)
                rt.hasAlpha = t.hasMediaCharacteristic(.containsAlphaChannel)
            } else if t.mediaType == .audio, let source = await SourceAudioTrack(t, url: url, multiple: multiple) {
                rt.audioSources.append(source)
            }
        }
        guard rt.videoTrack != nil || rt.audioTrack != nil else { return nil }
        // A file whose video stream can't be decoded should go through conversion rather than import as audio.
        if rt.videoTrack == nil, tracks.contains(where: { $0.mediaType == .video }) { return nil }
        info.duration = rt.videoTrack != nil ? rt.videoRange.end.seconds : (rt.audioSources.first?.range.end.seconds ?? 0)
        guard info.duration.isFinite, info.duration > 0 else { return nil }
        return (rt, info)
    }

    nonisolated static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        if abs(t.a) < 0.5 {
            return t.b > 0 ? .right : .left
        }
        return t.a < 0 ? .down : .up
    }

    // MARK: Posters & stills

    /// The Media tile's picture. A frame that doesn't come (the file busy, a slow drive) is asked for
    /// again a few times, a little later each time, rather than leaving the tile blank.
    private func makePoster(_ asset: MediaAsset, _ rt: MediaRuntime, attempt: Int = 0) {
        let gen = rt.makeGenerator(maximumSize: CGSize(width: 480, height: 480))
        let t = CMTime(seconds: min(1, asset.duration * 0.1), preferredTimescale: 600)
        let id = asset.id
        gen.generateCGImageAsynchronously(for: t) { [weak self] cg, _, _ in
            Task { @MainActor in
                guard let self, self.runtimes[id] === rt else { return }
                if let cg {
                    self.posters[id] = NSImage(cgImage: cg, size: .zero)
                } else if attempt < 5 {
                    try? await Task.sleep(nanoseconds: UInt64(0.5 * pow(2, Double(attempt)) * 1e9))
                    self.makePoster(asset, rt, attempt: attempt + 1)
                }
            }
        }
    }

    private func loadStill(_ asset: MediaAsset) {
        let url = asset.url
        let id = asset.id
        stamps[id] = MediaFileStamp(asset.path)
        tagURLs[id] = url
        SceneTagStore.shared.make(url, isVideo: false, duration: 0)
        AnalysisWarmer.shared.warm(url, kind: .image, song: false)
        Task.detached(priority: .userInitiated) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3840,
            ]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                await MainActor.run { [weak self] in self?.opened(id) }
                return
            }
            await MainActor.run { [weak self] in
                self?.stills[id] = cg
                self?.posters[id] = NSImage(cgImage: cg, size: .zero)
                self?.onStillLoaded?()
                self?.opening.remove(id)
                self?.notifyVisual()
            }
        }
    }

    var onStillLoaded: (() -> Void)?

    func still(_ id: UUID?) -> CGImage? {
        guard let id else { return nil }
        return stills[id]
    }

    // MARK: Timeline thumbnails

    /// Returns a cached filmstrip thumbnail, kicking off generation when missing.
    func thumbnail(asset id: UUID, time: Double, keepLog: Bool = false) -> CGImage? {
        let key = ThumbKey(asset: id, ms: Int((time * 1000).rounded()), keepLog: keepLog)
        if let img = thumbs[key] { return img }
        guard !pendingThumbs.contains(key), let rt = runtimes[id], let gen = keepLog ? rt.logGenerator : rt.generator else { return nil }
        pendingThumbs.insert(key)
        gen.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 600)) { [weak self] cg, _, _ in
            Task { @MainActor in
                // (Not from a file that has since been opened again.)
                guard let self, self.runtimes[id] === rt else { return }
                self.pendingThumbs.remove(key)
                guard let cg else { return }
                if self.thumbs.count > 1500 { self.thumbs.removeAll() }
                self.thumbs[key] = cg
                self.notifyVisual()
            }
        }
        return nil
    }

    /// A timeline thumbnail only if it's already made (asks for nothing).
    func cachedThumbnail(asset id: UUID, time: Double, keepLog: Bool = false) -> CGImage? {
        thumbs[ThumbKey(asset: id, ms: Int((time * 1000).rounded()), keepLog: keepLog)]
    }

    /// Always finish a request, including when the file changes or a decode is cancelled.
    /// Otherwise the hover queue would never request the next position.
    func viewerFrame(asset id: UUID, time: Double, secondReader: Bool = false, completion: @escaping @MainActor (CGImage?) -> Void) {
        guard let rt = runtimes[id], rt.videoTrack != nil else { return completion(nil) }
        let gen = secondReader ? rt.secondViewerGenerator : rt.viewerGenerator
        gen.cancelAllCGImageGeneration()
        let range = rt.videoRange
        let t = max(range.start.seconds, min(time, range.end.seconds - 1 / Double(CompositionBuilder.timescale)))
        gen.generateCGImageAsynchronously(for: CompositionBuilder.time(t)) { [weak self, weak rt] cg, _, _ in
            Task { @MainActor in
                guard let rt, self?.runtimes[id] === rt, let cg else { return completion(nil) }
                // Match playback's Rec.709 tag rather than CoreMedia's lighter interpretation.
                let shown = (cg.colorSpace?.name as String?) == "kCGColorSpaceCoreMedia709" ? (cg.copy(colorSpace: Self.rec709) ?? cg) : cg
                completion(shown)
            }
        }
    }

    nonisolated static let rec709 = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    // MARK: Reversed sound

    @discardableResult
    func prepareReversedAudio(_ id: UUID, trackID: Int32? = nil) -> Task<Void, Never>? {
        guard let rt = runtimes[id], let source = rt.audioSource(trackID), source.reversedAudio == nil else { return nil }
        if let job = source.reverseJob { return job }
        let asset = rt.asset, track = source.track
        let out = rt.reverseURL(for: source)
        let job = Task { [weak self] in
            let ready: Bool = await Task.detached(priority: .userInitiated) {
                if FileManager.default.fileExists(atPath: out.path) { return true }
                do { try ReverseAudio.render(asset: asset, track: track, to: out); return true } catch { return false }
            }.value
            let file = AVURLAsset(url: out, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            var loaded: (AVAssetTrack, CMTimeRange)?
            if ready, let t = try? await file.loadTracks(withMediaType: .audio).first, let r = try? await t.load(.timeRange) { loaded = (t, r) }
            guard let self, self.runtimes[id] === rt else { return }
            source.reverseJob = nil
            if let (t, r) = loaded {
                source.reversedAudio = (file, t, r)
                self.onReverseReady?()
            }
        }
        source.reverseJob = job
        return job
    }

    // MARK: Enhanced sound

    func enhanceProgress(for clip: Clip) -> Double? { audioSource(for: clip)?.enhanceProgress }

    @discardableResult
    func prepareEnhancedAudio(_ id: UUID, trackID: Int32? = nil) -> Task<Void, Never>? {
        guard let rt = runtimes[id], let source = rt.audioSource(trackID), source.enhancedAudio == nil else { return nil }
        if let job = source.enhanceJob { return job }
        let asset = rt.asset, track = source.track
        let stems = AudioEnhancer.stems(for: asset.url, trackID: source.cacheID)
        if !AudioEnhancer.ready(stems) {
            objectWillChange.send()
            source.enhanceProgress = 0
        }
        let job = Task { [weak self] in
            let ready: Bool = await Task.detached(priority: .userInitiated) {
                if AudioEnhancer.ready(stems) { return true }
                do {
                    var last = 0.0
                    try AudioEnhancer.render(asset: asset, track: track, to: stems) { p in
                        guard p - last >= 0.01 || p >= 1 else { return }
                        last = p
                        Task { @MainActor [weak self] in
                            guard source.enhanceProgress != nil else { return }
                            self?.objectWillChange.send()
                            source.enhanceProgress = p
                        }
                    }
                    return true
                } catch { return false }
            }.value
            // Each file kept with its track: a track whose file has been let go can't be read.
            var loaded: [SourceAudioTrack.Rendered] = []
            if ready {
                for url in [stems.voice, stems.rest] {
                    let file = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                    if let t = try? await file.loadTracks(withMediaType: .audio).first, let r = try? await t.load(.timeRange) { loaded.append((file, t, r)) }
                }
            }
            guard let self, self.runtimes[id] === rt else { return }
            self.objectWillChange.send()
            source.enhanceJob = nil
            source.enhanceProgress = nil
            if loaded.count == 2 {
                source.enhancedAudio = loaded
                self.onEnhanceReady?()
            }
        }
        source.enhanceJob = job
        return job
    }

    func pendingAudio(_ project: Project) -> [@MainActor () async -> Void] {
        var jobs: [@MainActor () async -> Void] = []
        let controls = project.duckingSources
        for c in project.audibleAudioClips {
            guard let id = c.assetID, let source = audioSource(for: c) else { continue }
            if controls.contains(c.trackID), source.waveform == nil {
                jobs.append { [self] in
                    _ = waveform(c)
                    await source.waveformJob?.value
                }
            }
            if c.playsBackwards {
                if source.reversedAudio == nil {
                    jobs.append { [self] in await prepareReversedAudio(id, trackID: source.id)?.value }
                }
            } else if c.voiceIsolation?.on == true, source.enhancedAudio == nil {
                jobs.append { [self] in await prepareEnhancedAudio(id, trackID: source.id)?.value }
            }
        }
        return jobs
    }

    // MARK: Waveforms

    /// The waveform the way a clip plays it: mirrored for a reversed clip.
    func waveform(_ c: Clip) -> Waveform? {
        guard let id = c.assetID, let rt = runtimes[id], let source = audioSource(for: c) else { return nil }
        guard let wf = source.waveform else {
            makeWaveform(id, rt, source)
            return nil
        }
        guard c.playsBackwards else { return wf }
        if let r = source.reversedWaveform { return r }
        let r = wf.reversed(duration: rt.videoTrack != nil ? rt.videoRange.end.seconds : source.range.end.seconds)
        source.reversedWaveform = r
        return r
    }

    private func makeWaveform(_ id: UUID, _ rt: MediaRuntime, _ source: SourceAudioTrack) {
        guard source.waveformJob == nil else { return }
        let asset = rt.asset, track = source.track
        let cache = WaveformReader.cacheURL(for: asset.url, trackID: source.cacheID)
        source.waveformJob = Task.detached(priority: .userInitiated) {
            var wf = WaveformReader.load(cache)
            if wf == nil {
                wf = await BlockingWork.run { WaveformReader.read(asset: asset, track: track) }
                if let wf { WaveformReader.save(wf, to: cache) }
            }
            await MainActor.run { [weak self, wf] in
                // (Not from a file that has since been opened again.)
                guard let self, self.runtimes[id] === rt else { return }
                source.waveform = wf
                if wf != nil { self.onWaveformReady?(id) }
                self.notifyVisual()
            }
        }
    }
}

// MARK: - Waveform extraction

enum WaveformReader {
    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Editroom/Waveforms", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cacheURL(for source: URL, trackID: Int32? = nil) -> URL {
        folder.appendingPathComponent(ReverseAudio.cacheName(for: source, trackID: trackID) + ".wave")
    }

    // MARK: Cache file: "ERWF", version, peaks per second, count, then peaks, left, right, rms as Float32.

    private static let magic: UInt32 = 0x4657_5245 // "ERWF"
    private static let version: UInt32 = 2

    static func save(_ wf: Waveform, to url: URL) {
        var d = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(magic); put(version); put(wf.peaksPerSecond); put(UInt32(wf.peaks.count))
        for arr in [wf.peaks, wf.left, wf.right, wf.rms] {
            guard arr.count == wf.peaks.count else { return }
            arr.withUnsafeBytes { d.append(contentsOf: $0) }
        }
        try? d.write(to: url, options: .atomic)
    }

    static func load(_ url: URL) -> Waveform? {
        guard let d = try? Data(contentsOf: url), d.count >= 20 else { return nil }
        return d.withUnsafeBytes { raw -> Waveform? in
            guard raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == magic,
                  raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == version else { return nil }
            let pps = raw.loadUnaligned(fromByteOffset: 8, as: Double.self)
            let n = Int(raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self))
            guard n > 0, d.count == 20 + n * 4 * 4 else { return nil }
            func array(_ k: Int) -> [Float] {
                [Float](unsafeUninitializedCapacity: n) { buf, count in
                    _ = memcpy(buf.baseAddress!, raw.baseAddress! + 20 + k * n * 4, n * 4)
                    count = n
                }
            }
            return Waveform(peaksPerSecond: pps, peaks: array(0), left: array(1), right: array(2), rms: array(3))
        }
    }

    // MARK: Reading

    /// Decodes the sound once and sums it into short stretches. The sums use Accelerate's vector
    /// routines, so they run at full speed whatever the build settings.
    static func read(asset: AVAsset, track: AVAssetTrack, peaksPerSecond: Double = 200) -> Waveform? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        let stall = StallGuard(reader)
        defer { stall.stop() }

        var peaks: [Float] = [], left: [Float] = [], right: [Float] = [], rms: [Float] = []
        // The stretch being filled, which can run across decoded buffers.
        var peak: Float = 0, l: Float = 0, r: Float = 0, squares: Float = 0, fill = 0.0
        var samples = [Float]()
        var loudest = [Float]()

        while let sample = output.copyNextSampleBuffer() {
            stall.tick()
            guard let block = CMSampleBufferGetDataBuffer(sample),
                  let fmt = CMSampleBufferGetFormatDescription(sample),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee else { continue }
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            let framesPerBucket = asbd.mSampleRate / peaksPerSecond
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            let frames = count / channels
            guard frames > 0 else { continue }
            if peaks.isEmpty, fill == 0 {
                let start = sample.presentationTimeStamp.seconds
                if start.isFinite, start > 0 {
                    let silence = [Float](repeating: 0, count: Int((start * peaksPerSecond).rounded()))
                    peaks = silence; left = silence; right = silence; rms = silence
                }
            }
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            if loudest.count < frames { loudest = [Float](repeating: 0, count: frames) }
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: raw.baseAddress!)
            }
            samples.withUnsafeBufferPointer { s in
                loudest.withUnsafeMutableBufferPointer { m in
                    let src = s.baseAddress!, dst = m.baseAddress!
                    // Loudest channel of each frame.
                    vDSP_vabs(src, vDSP_Stride(channels), dst, 1, vDSP_Length(frames))
                    for ch in 1..<channels {
                        vDSP_vmaxmg(src + ch, vDSP_Stride(channels), dst, 1, dst, 1, vDSP_Length(frames))
                    }
                    let rightChannel = min(1, channels - 1)
                    var pos = 0
                    while pos < frames {
                        let need = max(1, Int((framesPerBucket - fill).rounded(.up)))
                        let take = min(need, frames - pos)
                        let n = vDSP_Length(take)
                        var v: Float = 0
                        vDSP_maxv(dst + pos, 1, &v, n); peak = max(peak, v)
                        vDSP_svesq(dst + pos, 1, &v, n); squares += v
                        vDSP_maxmgv(src + pos * channels, vDSP_Stride(channels), &v, n); l = max(l, v)
                        vDSP_maxmgv(src + pos * channels + rightChannel, vDSP_Stride(channels), &v, n); r = max(r, v)
                        fill += Double(take)
                        pos += take
                        if fill >= framesPerBucket - 1e-6 {
                            peaks.append(peak)
                            rms.append((squares / Float(max(1, fill))).squareRoot())
                            left.append(l)
                            right.append(r)
                            peak = 0; l = 0; r = 0; squares = 0
                            fill -= framesPerBucket
                        }
                    }
                }
            }
        }
        // A read cut short (its file moved mid-read) isn't kept: it's made again next time.
        guard !peaks.isEmpty, reader.status == .completed else { return nil }
        return Waveform(peaksPerSecond: peaksPerSecond, peaks: peaks, left: left, right: right, rms: rms)
    }
}

// MARK: - ffmpeg fallback

enum FFmpeg {
    /// Editroom's own (a small LGPL build in the app, Contents/MacOS/ffmpeg); one installed on the
    /// Mac only if that's missing.
    static var binary: String? {
        ([Bundle.main.url(forAuxiliaryExecutable: "ffmpeg")?.path].compactMap { $0}
            + ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var cacheDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Editroom/Converted", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cacheURL(for url: URL) -> URL {
        cacheDir.appendingPathComponent(ReverseAudio.cacheName(for: url) + "-tracks.mov")
    }

    /// Rewraps (or, failing that, transcodes) a file into something AVFoundation decodes.
    static func makePlayable(_ url: URL) async -> URL? {
        guard let bin = binary else { return nil }
        if CommandLine.arguments.contains("--import-test") {
            FileHandle.standardError.write("IMPORT converting with \(bin)\n".data(using: .utf8)!)
        }
        let out = cacheURL(for: url)
        if FileManager.default.fileExists(atPath: out.path), await MediaStore.probe(out) != nil, await soundPlays(out) { return out }
        let tmp = cacheDir.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let input = ["-y", "-i", url.path, "-map", "0:v:0?"]
        let aac = ["-c:a", "aac", "-b:a", "256k"]
        let tags = [["-tag:v", "hvc1"], []]
        let copy = tags.map { ["-c", "copy"] + $0 }
        let convertSound = tags.map { ["-c:v", "copy"] + $0 + aac }
        let transcode = ["-c:v", "h264_videotoolbox", "-q:v", "70", "-pix_fmt", "yuv420p"] + aac
        var attempts: [[String]] = []
        for audio in ["0:a?", "0:a:0?"] {
            attempts += (copy + convertSound + [transcode]).map { ["-map", audio] + $0 }
        }
        attempts += copy.map { ["-an"] + $0 }
        for option in attempts {
            guard await run(bin, input + option + [tmp.path]), await MediaStore.probe(tmp) != nil,
                  await soundPlays(tmp) else { continue }
            do {
                if FileManager.default.fileExists(atPath: out.path) {
                    _ = try FileManager.default.replaceItemAt(out, withItemAt: tmp)
                } else {
                    try FileManager.default.moveItem(at: tmp, to: out)
                }
                return out
            } catch { return nil }
        }
        return nil
    }

    /// Whether macOS can decode the file's sound (true when it has none).
    static func soundPlays(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return false }
        for track in tracks {
            guard let (decodable, range) = try? await track.load(.isDecodable, .timeRange), decodable,
                  let reader = try? AVAssetReader(asset: asset) else { return false }
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            guard reader.canAdd(out) else { return false }
            reader.add(out)
            let start = await SourceAudioTrack.firstSegment(of: track, in: range)
            reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: 1, preferredTimescale: 600))
            guard reader.startReading() else { return false }
            defer { reader.cancelReading() }
            guard out.copyNextSampleBuffer() != nil, reader.status != .failed else { return false }
        }
        return true
    }

    static func run(_ bin: String, _ args: [String]) async -> Bool {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-hide_banner", "-loglevel", "error", "-nostdin"] + args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { cont.resume(returning: $0.terminationStatus == 0) }
            do { try p.run() } catch { cont.resume(returning: false) }
        }
    }
}
