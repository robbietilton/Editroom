import AVFoundation
import Foundation

extension SelfTest {
    static func sourceAudioChecks(_ video: MediaAsset, in dir: URL) async -> Bool {
        let url = dir.appendingPathComponent("recordings.mov")
        let media = MediaStore()
        guard let bin = FFmpeg.binary,
              await FFmpeg.run(bin, ["-y", "-i", video.url.path, "-itsoffset", "0.25", "-i", video.url.path,
                                     "-t", "2", "-map", "0:v:0", "-map", "0:a:0", "-map", "1:a:0",
                                     "-c:v", "copy", "-c:a", "pcm_s16le", "-ac:a:0", "2", "-ac:a:1", "1", url.path]),
              let asset = await media.importFile(url), let rt = media.runtimes[asset.id],
              let stamp = media.stamps[asset.id], rt.audioSources.count == 2 else {
            log("SOURCE AUDIO FAIL couldn't make or open the two-recording movie")
            return false
        }
        let ids = rt.audioSources.map(\.id)
        let streams = rt.audioSources.map(\.channels) == [2, 1] && abs(rt.audioSources[1].start - 0.25) < 0.005
        var p = Project()
        p.assets = [asset]
        let link = UUID()
        let picture = Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: asset.id, start: 0, duration: 2, linkID: link)
        var audio = Clip(trackID: p.audioTracks[0].id, kind: .audio, assetID: asset.id, start: 0, duration: 2, linkID: link)
        audio.gainDB = -6
        p.audioTracks[1].locked = true
        let busy = Clip(trackID: p.addTrack(.audio), kind: .audio, assetID: asset.id, start: 0, duration: 2)
        p.clips = [picture, audio, busy]
        let draft = MCPDraft(project: p)
        let tracks: Set<UUID> = [picture.trackID, audio.trackID]
        guard let gap = MagicEdit.replayableTimingChange(nil, "Gap", in: p, { $0.insertGap(at: 1, duration: 1, tracks: tracks) }) else { return false }
        draft.apply([gap])
        guard let tail = draft.project.clips.first(where: { $0.kind == .video && $0.start == 2 }),
              let pick = try? SourceAudioEdit(project: draft.project, video: tail, available: ids, file: stamp, selecting: [ids[1]]) else { return false }
        draft.apply([.change(tail.id, "Source audio", pick.apply)])
        let expected = draft.project
        draft.undo()
        draft.redo()
        guard draft.project == expected, draft.project.linked([tail.id]).count == 2 else {
            log("SOURCE AUDIO FAIL replaying a recording change after a split")
            return false
        }
        let legacy = media.audioSource(for: audio)?.id == ids[0] && rt.audioSource(-1) == nil
        func edit(_ choices: [Int32]) -> SourceAudioEdit? {
            try? SourceAudioEdit(project: p, video: picture, available: ids, file: stamp, selecting: choices)
        }
        let rejects = edit([]) == nil && edit([ids[1], ids[1]]) == nil && edit([-1]) == nil
        guard let single = edit([ids[1]]) else { log("SOURCE AUDIO FAIL choosing the second recording"); return false }
        single.apply(to: &p)
        let second = p.clip(audio.id)?.sourceAudioTrackID == ids[1] && p.clip(audio.id)?.gainDB == -6
        guard let both = edit(ids) else { log("SOURCE AUDIO FAIL choosing both recordings"); return false }
        both.apply(to: &p)
        let first = both.sounds[0]
        let free = p.audioTracks.count == 4 && first.trackID == p.audioTracks.last?.id && p.clip(busy.id) == busy
            && p.clip(audio.id)?.sourceAudioTrackID == ids[1] && p.clip(audio.id)?.gainDB == -6
        let captions = p.captionTargets([audio.id]) == [audio.id] && p.captionTargets([picture.id]) == [first.id, audio.id]
        p.updateTrack(first.trackID) { $0.locked = true }
        let locked = edit([ids[1]]) == nil && p.unlockedGroups([picture.id]).isEmpty
        p.updateTrack(first.trackID) { $0.locked = false }
        let right = p.split(ids: p.unlockedGroups([picture.id]), at: 1)
        let pieces = p.clips.filter { right.contains($0.id) }
        let split = right.count == 3 && Set(pieces.compactMap(\.sourceAudioTrackID)) == Set(ids)
            && pieces.allSatisfy { $0.start == 1 && $0.sourceStart == 1 && p.linked([$0.id]) == right }
        let saved = (try? JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))) == p

        func recordings(_ preview: Bool) async -> Set<Int32> {
            guard let built = CompositionBuilder.build(project: p, media: media, renderSize: CGSize(width: 16, height: 16),
                                                       includeVideo: false, keepAllTracks: preview),
                  let tracks = try? await built.composition.loadTracks(withMediaType: .audio) else { return [] }
            var result = Set<Int32>()
            for track in tracks {
                guard let segments = try? await track.load(.segments) else { continue }
                for case let s as AVCompositionTrackSegment in segments where !s.isEmpty { result.insert(s.sourceTrackID) }
            }
            return result
        }
        p.updateTrack(busy.trackID) { $0.muted = true }
        p.updateTrack(first.trackID) { $0.muted = true }
        let preview = await recordings(true) == Set(ids)
        let mix = await recordings(false)
        guard let index = p.index(of: audio.id) else { return false }
        p.clips[index].gainDB = -60
        let muted = mix == [ids[1]] && p.audibleAudioClips.map(\.start) == [1]
        let passed = streams && legacy && rejects && second && free && captions && locked && split && saved && preview && muted
        log("SOURCE AUDIO \(passed ? "OK" : "FAIL") streams=\(streams) legacy=\(legacy) rejects=\(rejects) second=\(second) free=\(free) captions=\(captions) locked=\(locked) split=\(split) saved=\(saved) preview=\(preview) muted=\(muted)")
        return sourceAudioEditingChecks(asset, sources: ids, stamp: stamp) && passed
    }

    private static func sourceAudioEditingChecks(_ asset: MediaAsset, sources: [Int32], stamp: MediaFileStamp) -> Bool {
        var p = Project()
        let picture = Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: asset.id, start: 0, duration: 4, linkID: UUID())
        p.clips = [picture]
        guard let both = try? SourceAudioEdit(project: p, video: picture, available: sources, file: stamp, selecting: sources) else { return false }
        both.apply(to: &p)
        let a = both.sounds[0], b = both.sounds[1]
        let copyLink = UUID()
        let copies = p.clips.map { var c = $0; c.id = UUID(); c.linkID = copyLink; c.start += 1; return c }
        var q = p
        let paste = !q.insertClips(copies) && q == p
        q.audioTracks[1].locked = true
        let pinned = q
        let tracks: Set<UUID> = [picture.trackID, a.trackID]
        let locked = !q.rippleRemove(from: 1, to: 4, tracks: tracks)
            && !q.freezeFrame(picture, at: 1, duration: 2, id: UUID()) && q == pinned
        let ptr = MagicPointers(playhead: 1, selected: [], range: nil)
        func splitPlan(_ project: Project) -> MagicPlan? {
            LocalPointed.plan(request: "split at playhead", recipe: LocalRecipe(), pointers: ptr, project: project)?.plan
        }
        guard let plan = splitPlan(pinned) else { return false }
        let fresh = MagicPlan(base: Project(), tasks: [])
        let local = plan.localPreview(in: pinned) == nil && splitPlan(p)?.localPreview(in: p)?.clips.count == 6
            && fresh.localPreview(in: p) == nil

        q = p
        var extra = Clip(trackID: q.addTrack(.audio), kind: .audio, start: 0, duration: 4)
        q.clips.append(extra)
        extra.trackID = a.trackID
        let moving = Set(q.clips.map(\.id))
        let collision = !q.canPlace([picture, a, b, extra], replacing: moving)
            && !q.canPlace([extra, picture, a, b], replacing: moving)

        q = p
        let ids = p.clips.map(\.id)
        for i in q.clips.indices { q.clips[i].start = 4; q.clips[i].sourceStart = 4; q.clips[i].duration = 2 }
        q.clips.append(Clip(trackID: a.trackID, kind: .audio, start: 2, duration: 2))
        let beforeTrim = q
        let trim = !MagicEdit.hasRecordingSpace([.trimHead(ids, from: 4, to: 0), .trimTail(ids, from: 6, to: 2)], in: q)
            && !q.rippleTrim(beforeTrim.clips[0], ids: Set(ids), start: 0, end: 2) && q == beforeTrim

        let right = p.split(ids: Set(ids), at: 2)
        let copied = copiedLevelsMatch(in: p, right: right)
        guard let video = p.clip(picture.id),
              let single = try? SourceAudioEdit(project: p, video: video, available: sources, file: stamp, selecting: [sources[0]]) else { return false }
        single.apply(to: &p)
        let left = p.linked([picture.id])
        func aligned(_ at: Double) -> Bool {
            let pieces = q.clips.filter { right.contains($0.id) }
            return pieces.count == 3 && pieces.allSatisfy { $0.start == at && $0.sourceStart == 2 && $0.duration == 2 }
        }
        q = p
        let ripple = q.rippleRemove(from: 1, to: 2, tracks: tracks) && aligned(1)
        q = p
        let delete = q.remove(ids: left, ripple: true) && aligned(0)
        q = p
        let speed = q.setSpeed(ids: left, speed: 0.5) && aligned(4)
        q = p
        q.clips.append(Clip(trackID: b.trackID, kind: .audio, start: 0, duration: 2))
        let busy = q
        let blocked = !q.remove(ids: left, ripple: true) && q == busy
        guard let gap = MagicEdit.replayableTimingChange(nil, "Gap", in: p, { $0.insertGap(at: 1, duration: 1, tracks: tracks) }) else { return false }
        q = p
        gap.apply(&q, 1)
        var replay = p
        gap.apply(&replay, 1)
        let stable = q == replay && aligned(3)
        let passed = copied && paste && locked && local && collision && trim && ripple && delete && speed && blocked && stable
        log("SOURCE AUDIO EDITS \(passed ? "OK" : "FAIL") copy=\(copied) paste=\(paste) locked=\(locked) local=\(local) collision=\(collision) trim=\(trim) ripple=\(ripple) delete=\(delete) speed=\(speed) blocked=\(blocked) replay=\(stable)")
        return passed
    }

    private static func copiedLevelsMatch(in project: Project, right: Set<UUID>) -> Bool {
        var p = project
        let left = p.clips.filter { !right.contains($0.id) }
        let tracks = left.compactMap(\.sourceAudioTrackID)
        guard tracks.count == 2, let video = left.first(where: { $0.kind == .video }) else { return false }
        let levels: [Int32: Double] = [tracks[0]: -6, tracks[1]: 3]
        for i in p.clips.indices where !right.contains(p.clips[i].id) {
            if let id = p.clips[i].sourceAudioTrackID { p.clips[i].gainDB = levels[id] ?? 0 }
        }
        let model = EditorModel()
        model.load(p, url: nil)
        func matches() -> Bool {
            let sounds = model.project.clips.filter { right.contains($0.id) && $0.kind == .audio }
            return sounds.count == 2 && sounds.allSatisfy { $0.sourceAudioTrackID.flatMap { levels[$0] } == $0.gainDB }
        }
        model.selection = Set(left.map(\.id))
        model.copyProperties()
        model.selection = right
        model.pasteProperties()
        guard matches() else { return false }
        model.undo()
        model.copySection(.playback, from: video, sounds: p.clips.filter { $0.kind == .audio && !right.contains($0.id) })
        model.selection = right
        model.pasteSection(.playback)
        return matches()
    }
}
