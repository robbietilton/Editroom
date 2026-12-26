import Foundation

struct SourceAudioEdit {
    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    let sounds: [Clip]
    let newTracks: [Track]
    private let removed: Set<UUID>

    init(project: Project, video: Clip, available: [Int32], file: MediaFileStamp?, selecting ids: [Int32]) throws {
        guard video.kind == .video, video.playsSource, video.reversedFrom == nil, let link = video.linkID else {
            throw Problem("Choose a video with linked sound.")
        }
        guard let file else { throw Problem("Locate the original video before choosing a recording.") }
        guard let first = available.first, !ids.isEmpty, Set(ids).count == ids.count,
              ids.allSatisfy(available.contains) else {
            throw Problem("Choose one or more different audio tracks from this video.")
        }
        var old = project.clips.filter { $0.linkID == link && $0.id != video.id }
        guard !project.isLocked(video.trackID), !old.contains(where: { project.isLocked($0.trackID) }) else {
            throw Problem("Unlock the video and all its linked audio tracks first.")
        }
        guard old.allSatisfy({ $0.kind == .audio && $0.assetID == video.assetID && $0.reversedFrom == nil
            && abs($0.start - video.start) < 1e-6 && abs($0.duration - video.duration) < 1e-6
            && abs($0.sourceStart - video.sourceStart) < 1e-6 && $0.speed == video.speed
            && $0.ramp == video.ramp && $0.playsBackwards == video.playsBackwards }) else {
            throw Problem("The linked sound no longer lines up with this video. Restore the matching edit first.")
        }

        var layout = project
        var result: [Clip] = []
        for id in ids {
            var sound: Clip
            if let i = old.firstIndex(where: { ($0.sourceAudioTrackID ?? first) == id })
                ?? old.firstIndex(where: { !ids.contains($0.sourceAudioTrackID ?? first) }) {
                sound = old.remove(at: i)
            } else {
                let track = layout.freeTrack(.audio, start: video.start, duration: video.duration) ?? layout.addTrack(.audio)
                sound = Clip(trackID: track, kind: .audio, assetID: video.assetID, start: video.start, duration: video.duration,
                             sourceStart: video.sourceStart, speed: video.speed, linkID: link)
                sound.reversed = video.reversed
                sound.ramp = video.ramp
                layout.clips.append(sound)
            }
            sound.sourceAudio = SourceAudioSelection(id: id, file: file, isFirst: id == first)
            result.append(sound)
        }
        sounds = result
        removed = Set(old.map(\.id))
        newTracks = Array(layout.audioTracks.dropFirst(project.audioTracks.count))
    }

    func apply(to project: inout Project) {
        project.audioTracks += newTracks
        project.clips.removeAll { removed.contains($0.id) }
        for sound in sounds {
            if let i = project.index(of: sound.id) { project.clips[i] = sound }
            else { project.clips.append(sound) }
        }
    }
}

extension Project {
    var hasLinkedRecordings: Bool {
        clips.contains { $0.sourceAudioTrackID != nil && $0.linkID != nil }
    }

    func recordingLinks(_ clips: [Clip]) -> Set<UUID> {
        Set(clips.compactMap { $0.sourceAudioTrackID == nil ? nil : $0.linkID })
    }

    func overlaps(_ clip: Clip) -> Bool {
        clips.contains { $0.trackID == clip.trackID && $0.start < clip.end - 1e-6 && $0.end > clip.start + 1e-6 }
    }

    func canPlace(_ incoming: [Clip], replacing ids: Set<UUID> = []) -> Bool {
        let links = recordingLinks(clips).union(recordingLinks(incoming))
        guard !links.isEmpty else { return true }
        var lanes = Dictionary(grouping: clips.filter { !ids.contains($0.id) }, by: \.trackID)
        for c in incoming {
            let needsSpace = c.linkID.map(links.contains) == true
            guard !isLocked(c.trackID), !lanes[c.trackID, default: []].contains(where: { other in
                other.start < c.end - 1e-6 && other.end > c.start + 1e-6
                    && (needsSpace || other.linkID.map(links.contains) == true)
            }) else { return false }
            let needsNewTrack = ids.isEmpty && track(c.trackID) == nil
            if !needsNewTrack { lanes[c.trackID, default: []].append(c) }
        }
        return true
    }

    @discardableResult
    mutating func insertClips(_ incoming: [Clip]) -> Bool {
        guard canPlace(incoming) else { return false }
        for var c in incoming {
            if c.sourceAudioTrackID != nil, track(c.trackID) == nil || isLocked(c.trackID) || overlaps(c) {
                c.trackID = freeTrack(.audio, start: c.start, duration: c.duration) ?? addTrack(.audio)
            }
            clips.append(c)
        }
        materializeTokens()
        resolveOverlaps(keeping: Set(incoming.map(\.id)))
        return true
    }

    mutating func editRecordingTimes(moveLinkedClips: Bool = true, _ edit: (inout Project) -> Void) -> Bool {
        let links = recordingLinks(clips)
        guard !links.isEmpty else { edit(&self); return true }
        var next = self
        edit(&next)
        let indices = Dictionary(next.clips.indices.map { (next.clips[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        let linked = clips.filter { $0.linkID.map(links.contains) == true }
        var changed: [UUID: Clip] = [:]
        for group in Dictionary(grouping: linked, by: \.linkID).values {
            let remaining = group.compactMap { indices[$0.id] }
            guard remaining.count == group.count, let first = remaining.first else {
                guard remaining.isEmpty, !group.contains(where: { isLocked($0.trackID) }) else { return false }
                continue
            }
            let pairs = zip(group, remaining)
            guard pairs.contains(where: { $0 != next.clips[$1] }) else { continue }
            let moved = pairs.first { abs($0.start - next.clips[$1].start) > 1e-6 }
            let reference = next.clips[moved?.1 ?? first]
            for (old, i) in pairs {
                var c = next.clips[i]
                guard abs(c.duration - reference.duration) < 1e-6, abs(c.sourceStart - reference.sourceStart) < 1e-6,
                      c.speed == reference.speed, c.ramp == reference.ramp else { return false }
                if abs(c.start - reference.start) > 1e-6 {
                    guard moveLinkedClips, c.start == old.start else { return false }
                    c.start = reference.start
                }
                if c != old {
                    guard !isLocked(c.trackID) else { return false }
                    changed[c.id] = c
                    next.clips[i] = c
                }
            }
        }
        guard changed.isEmpty || next.fits(changed) else { return false }
        self = next
        return true
    }

    mutating func freezeFrame(_ clip: Clip, at t: Double, duration: Double, id: UUID) -> Bool {
        let group = unlockedGroups([clip.id])
        guard group.contains(clip.id) else { return false }
        var source = clip.sourceTime(at: t)
        if clip.playsBackwards, let length = asset(clip.assetID)?.duration { source = max(0, length - source - 0.001) }
        var frame = Clip(id: id, trackID: clip.trackID, kind: .video, assetID: clip.assetID, start: t, duration: duration, sourceStart: source)
        frame.freeze = true
        frame.grade = clip.grade
        frame.transform = clip.transform
        let tracks = Set(clips.filter { group.contains($0.id) }.map(\.trackID))
        let before = self
        var shifting = Set<UUID>()
        guard editRecordingTimes({ p in
            p.split(ids: group, at: t)
            let later = Set(p.clips.filter { tracks.contains($0.trackID) && $0.start >= t - 1e-6 }.map(\.id))
            shifting = p.unlocked(p.linked(later))
            for i in p.clips.indices where shifting.contains(p.clips[i].id) { p.clips[i].start += duration }
            p.clips.append(frame)
        }) else { return false }
        let placed = shifting.union([id])
        if hasLinkedRecordings, !canPlace(clips.filter { placed.contains($0.id) }, replacing: placed) {
            self = before
            return false
        }
        resolveOverlaps(keeping: placed)
        return true
    }

    func unlockedGroups(_ ids: Set<UUID>) -> Set<UUID> {
        let group = linked(unlocked(ids))
        let open = unlocked(group)
        guard open != group else { return group }
        let pinned = linked(group.subtracting(open))
        let recordings = Set(clips.filter { pinned.contains($0.id) && $0.sourceAudioTrackID != nil }.map(\.id))
        return open.subtracting(linked(recordings))
    }
}
