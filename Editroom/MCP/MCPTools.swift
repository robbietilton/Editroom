import AppKit
import CoreMedia
import Foundation

struct MCPToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The tools agents get. Reading is instant; every change to the cut is played by the agent's own
/// cursor (dragging from the library, trimming edges, working the grade panel) and is one undo step.
@MainActor
enum MCPTools {
    static let instructions = """
    Editroom is a video editor. Times are in seconds. Video tracks are V1, V2, … (V1 is the bottom; \
    higher tracks cover lower ones) and audio tracks are A1, A2, …. Moving, trimming or deleting a video \
    includes its linked sound. Only the first recording is used unless you choose source_audio_track_ids \
    from list_media. Keep free space for the picture and every chosen recording. A locked or occupied \
    track that would separate them blocks the edit. Otherwise placing, moving or trimming a clip, \
    title or solid over another on the same track overwrites what's underneath, as on the timeline. Start with \
    get_project and list_media; analyze_media finds a clip's best moments or a song's beats; \
    look_at_media shows you a clip or photo, and get_frame shows you the cut; search_media finds shots by what they \
    show or what's said. After looking at a clip, save what you saw with note_media; list_media gives those notes \
    back next time, so trust a clip's notes and look again only for an exact frame. Each edit is shown to the person with your own cursor and can be undone with history. \
    new_project, open_project and save_project (with a path) start, open and save projects, each in its own tab; the \
    other tools always work on the tab in front, and are refused if the person has changed tabs since your last call. auto_edit builds a whole cut on its own, and export delivers it to a file (vertical, square or portrait too, at a \
    loudness target).
    """

    static func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    // MARK: Definitions

    private static func tool(_ name: String, _ title: String, _ description: String, _ props: [String: Any] = [:],
                             required: [String] = [], readOnly: Bool = false) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false],
        ]
    }
    /// What an export with a loudness target came out at, measured from the file.
    static func loudnessJSON(_ r: LoudnessMeter.Result, target: Double?) -> [String: Any] {
        var d: [String: Any] = ["loudness_lufs": NSDecimalNumber(string: String(format: "%.1f", r.lufs)),
                                "true_peak_dbtp": NSDecimalNumber(string: String(format: "%.1f", r.truePeakDB))]
        if let target, abs(r.lufs - target) > 1 {
            d["note"] = String(format: "The target was %.0f LUFS; the sound is too quiet or too short to reach it.", target)
        }
        return d
    }

    private static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    private static let sourceAudioIDs: [String: Any] = [
        "type": "array", "items": ["type": "integer"], "minItems": 1, "uniqueItems": true,
        "description": "One or more source_audio_tracks ids from list_media for this video. Each gets a separate linked audio track. Choose several only to mix them."
    ]

    static var definitions: [[String: Any]] {
        [
            tool("get_project", "Get project", "The sequence (size, frame rate, length), tracks, and every clip with its id, track, times, source, grade, sound and transition.", readOnly: true),
            tool("list_media", "List media", "Everything in the library: id, name, kind (video, audio, image), folder, length, size, frame rate, playable source_audio_tracks, what it shows, speech and notes. If source_audio_loading is true, check again after the file opens.", readOnly: true),
            tool("import_media", "Import media", "Adds files to the library. A folder brings in everything in it (and in folders inside it) and stays linked: files added to it later come in too, and list_media gives each item's folder.", ["paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths of files or folders."]], required: ["paths"]),
            tool("download_media", "Download media", "Downloads one music or sound file you found online and adds it to the library, ready for add_clip. Give the direct link to the audio file (an .mp3, .m4a or .wav), not a web page. Only for music that's free to use; say where you found it and what its licence allows, which is noted beside the file.",
                 ["url": str("https link to the audio file itself."), "name": str("What to call it, like the track and artist."),
                  "source_page": str("The page you found it on."), "licence": str("What the licence says, for example \"Pixabay Content License: free to use, no attribution required\".")],
                 required: ["url", "source_page", "licence"]),
            tool("analyze_media", "Analyze media", "For a video or photo: its best moments, scored for focus, exposure, color, faces and steadiness. For music: tempo, beats and where bars start. Done on this Mac; cached.",
                 ["asset_id": str("A library item's id."), "moment_length": num("Length of moments to look for, in seconds (default 2).")], required: ["asset_id"], readOnly: true),
            tool("get_transcript", "Get transcript", "What's said in a video or sound file, heard on this Mac: its sentences and pauses with their times in the file (and each word's time if you ask). Use it for anything with people talking: to cut pauses, retakes and filler, keep sentences whole, find a moment by what's said, or put pictures over the talking. Made in the background after import; cached.",
                 ["asset_id": str("A library item's id."), "source_audio_track_id": ["type": "integer", "description": "Recording id from list_media. Defaults to the first playable recording."],
                  "words": ["type": "boolean", "description": "Also every word with its start and end (default false)."]], required: ["asset_id"], readOnly: true),
            tool("look_at_media", "Look at media", "Shows you a library item: a photo, or frames from across a video in a grid, each marked with its time in the file. Use it to see what's in each shot before choosing.",
                 ["asset_id": str("A library item's id."), "frames": ["type": "integer", "description": "How many frames from across a video (default 6, at most 12)."],
                  "times": ["type": "array", "items": ["type": "number"], "description": "Or exactly which times in the file to show, in seconds (at most 12)."]],
                 required: ["asset_id"], readOnly: true),
            tool("note_media", "Note what's in media", "Saves what you saw in a library item after looking at it, for later edits: what happens and where (times in the file), the people, the place, the light, how steady, and its best and weakest moments. Two or three short lines. list_media hands it back as \"notes\", so it needn't be looked at again. Replaces any note it had; kept on this Mac, never in the project.",
                 ["asset_id": str("A library item's id."), "notes": str("What's in it, with times, like \"0-3s girl in a high chair eating noodles; 3-8s close-up, laughing at the camera, best moment 5s; bright kitchen, handheld but steady.\"")],
                 required: ["asset_id", "notes"]),
            tool("get_frame", "Get frame", "A picture of the cut at a time (default: the playhead), 640 pixels on its longer side.", ["time": num("Seconds.")], readOnly: true),
            tool("add_clip", "Add clip", "Drags a library item onto the timeline. A video brings its first recording on a free audio track. Leave room on the video track for a multi-recording video or an explicit selection. Other placements list any clips they overwrite.",
                 ["asset_id": str("A library item's id."), "start": num("Where on the timeline (default: the end of the track)."),
                  "track": str("V1, V2… for video and photos; A1, A2… for audio (default V1 or A1)."),
                  "source_audio_track_ids": sourceAudioIDs,
                  "source_start": num("Where in the file to start (default 0)."), "duration": num("How long (default: the rest of the file; 5 for a photo).")],
                 required: ["asset_id"]),
            tool("set_source_audio_tracks", "Choose source audio", "Sets the complete list of recordings for a linked video. Keeps the levels and effects of recordings that stay and removes the other linked audio clips. Adds tracks if needed.",
                 ["clip_id": str("The video or one of its linked audio clips."), "source_audio_track_ids": sourceAudioIDs],
                 required: ["clip_id", "source_audio_track_ids"]),
            tool("add_title", "Add title", "Adds a text title, typed in. What's underneath on that track is overwritten; the result lists any clips that were.", ["text": str("The words."), "start": num("Default 0."), "duration": num("Default 3."), "track": str("A video track (default: one that's free there, above V1).")], required: ["text"]),
            tool("move_clip", "Move clip", "Moves a clip and its linked clips in time, and optionally to another track of the same kind. Selected source recordings need free space. Other moves list any clips they overwrite.", ["clip_id": str("A clip's id."), "start": num("New start."), "track": str("Optional new track.")], required: ["clip_id", "start"]),
            tool("trim_clip", "Trim clip", "Moves a clip's start and/or end edge on the timeline (and its linked clip's). The source moves with the start edge. An edge pulled out over another clip overwrites it; the result lists any clips that were. With ripple, every track moves instead of being overwritten: a longer clip pushes everything after it later, a shorter one closes the gap, and all tracks stay in sync.", ["clip_id": str("A clip's id."), "start": num("New start edge."), "end": num("New end edge."), "ripple": ["type": "boolean", "description": "Move everything after the clip on every unlocked track by as much (default false). Pulling start earlier keeps the clip where it starts and adds the time after it. Clips already playing at that point, like music, aren't cut when it gets longer."]], required: ["clip_id"]),
            tool("set_speed", "Set speed", "Speeds a clip (and its linked sound) up or slows it down, keeping the same part of the file: 4 plays four times as fast and a quarter as long (a timelapse), 0.5 is slow motion. Clips after it on the track move to stay butted up.",
                 ["clip_id": str("A clip's id."), "speed": num("0.05...100; 1 is normal.")], required: ["clip_id", "speed"]),
            tool("set_speed_ramp", "Set speed ramp", "A speed ramp on a clip (and its linked sound): it plays at `around` speed, eases into `speed` for the part of the file from `from` to `to`, then eases back. For a slow-motion moment (speed 0.25, around 1), fast-normal-fast B-roll (speed 1, around 4), or ramping into a cut (`to` left out, `speed` 4: it eases up toward the clip's end). Times are seconds in the file, like source_start. The clip's length changes; clips after it on the track move to stay butted up. remove: true takes a clip's ramp away.",
                 ["clip_id": str("A clip's id."), "speed": num("The speed from `from` to `to`, 0.05...100 (1 is normal)."),
                  "from": num("Seconds in the file where it reaches `speed` (default: the clip's start, so no ease in)."),
                  "to": num("Seconds in the file where it starts easing back (default: the clip's end, so no ease out)."),
                  "ease": num("Seconds of the file each ease takes (default 0.4)."),
                  "around": num("The speed before and after (default 1)."),
                  "remove": ["type": "boolean", "description": "Take the clip's ramp away (its speed stays)."]],
                 required: ["clip_id"]),
            tool("set_captions", "Set captions", "Captions from what's said: a caption track above the video shows the words of each captioned clip in short phrases, timed to the speech, and follows every trim and move of those clips. Give clip_ids to caption those clips' speech (a video's sound is its linked audio clip); with none, every clip of people talking is captioned (sound from video files and voiceover tracks, not music). Also sets the look every caption shares (font, size, colors, shadow, where they sit, words appearing as they're said), and with edit fixes captions: a misheard word, a name spelled right, or a caption taken out. remove: true takes captions off clip_ids, or removes the caption track with none. Returns the captions.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "Clips whose speech to caption (or un-caption with remove)."],
                  "remove": ["type": "boolean", "description": "Take captions off instead."],
                  "size": num("Text size, 28...400, in points for a frame 1080 pixels on its shorter side (default 64)."),
                  "position": num("Where they sit, 0.1 (top) to 0.95 (bottom) of the frame (default 0.78)."),
                  "highlight": ["type": "boolean", "description": "Light up each word as it's said (default true)."],
                  "font": str("A font family on this Mac, or \"system\" (the default)."),
                  "bold": ["type": "boolean", "description": "Bold (default true)."],
                  "tracking": num("Space between letters, as a percentage of the size, -50...100 (default 0)."),
                  "color": str("The words' color, hex (default #FFFFFF)."),
                  "highlight_color": str("The color of the word being said, hex."),
                  "outline": ["type": "boolean", "description": "A dark edge around the letters (default true)."],
                  "outline_color": str("Hex (default #000000)."),
                  "shadow": ["type": "boolean", "description": "A drop shadow, on or off (default off)."],
                  "shadow_color": str("Hex (default #000000; turns the shadow on)."),
                  "shadow_opacity": num("0...1 (default 0.6; turns the shadow on)."),
                  "shadow_blur": num("Softness, 0...60 in the size's points (default 14; turns the shadow on)."),
                  "shadow_distance": num("How far it falls, 0...60 in the size's points (default 5; turns the shadow on)."),
                  "shadow_angle": num("Which way it falls, degrees clockwise from straight up: 90 right, 180 down (default 180; turns the shadow on)."),
                  "align": str("left, center (default) or right."),
                  "x": num("Where they sit across the frame, 0 (left) to 1 (right): the middle of centered captions, the edge of left or right ones (default 0.5, or 0.07 for left and 0.93 for right)."),
                  "reveal": ["type": "boolean", "description": "Each word appears as it's said, instead of the whole caption at once (default false)."],
                  "hidden": ["type": "boolean", "description": "Hide or show the caption track (hidden captions aren't exported)."],
                  "edit": ["type": "array", "description": "Captions to change, each found by a timeline time inside it (as set_captions or get_project return them): the words it should say, or \"\" to take it out. The caption keeps its time.",
                           "items": ["type": "object", "properties": ["at": ["type": "number", "description": "Timeline seconds inside the caption."],
                                                                     "text": ["type": "string", "description": "What it should say."]],
                                     "required": ["at", "text"]]]]),
            tool("split_clip", "Split clip", "Cuts a clip and all its linked clips in two with the blade. Returns the new right-hand pieces.", ["clip_id": str("A clip's id."), "at": num("Timeline time inside the clip.")], required: ["clip_id", "at"]),
            tool("delete_clips", "Delete clips", "Deletes clips and anything linked to them. With ripple, the gap closes on those clips' own tracks only; to take a stretch out of the whole film, on every track at once, use remove_range.", ["clip_ids": ["type": "array", "items": ["type": "string"]], "ripple": ["type": "boolean", "description": "Close the gap left behind on the clips' own tracks (default false)."]], required: ["clip_ids"]),
            tool("remove_range", "Remove a stretch of time", "Takes the time from start to end out of the sequence and closes the gap on every track (or only the tracks given), so everything after it moves up together and stays in sync, as Ripple Trim does. Clips crossing start or end are cut there. Locked tracks are left alone.",
                 ["start": num("Where the stretch starts, in seconds."), "end": num("Where it ends."),
                  "tracks": ["type": "array", "items": ["type": "string"], "description": "Only these tracks (V1, A1…). Default: every track."]], required: ["start", "end"]),
            tool("insert_gap", "Insert a gap", "Opens empty time at a point on every track (or only the tracks given), the reverse of remove_range: everything after it moves later together and stays in sync. Clips crossing the point are cut there; the result lists them. To make one clip longer, use trim_clip with ripple.",
                 ["at": num("Where the gap starts, in seconds."), "duration": num("How long it is, in seconds."),
                  "tracks": ["type": "array", "items": ["type": "string"], "description": "Only these tracks (V1, A1…). Default: every track."]], required: ["at", "duration"]),
            tool("set_grade", "Color", "The Color effect (look, exposure, contrast, saturation, temperature, wheels) for video and photo clips; titles and solids have their own color. Leave out what shouldn't change.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"]], "look": str("A look from list_looks, a .cube file path, or \"none\"."),
                  "look_intensity": num("0...1."), "exposure": num("Stops, -2...2."), "contrast": num("-50...50."), "saturation": num("-100...100."),
                  "temperature": num("-50...50, negative is cooler."), "tint": num("-50...50, positive is toward magenta."),
                  "shadows_level": num("Brightness of the darks, -100...100: lift (positive) or crush them, the rest barely moves."),
                  "midtones_level": num("Brightness of the middle tones, -100...100, like gamma."),
                  "highlights_level": num("Brightness of the brights, -100...100: pull them down (negative) or push them up."),
                  "enabled": ["type": "boolean", "description": "false switches the grade off without losing it (not shown or exported); true switches it back on."],
                  "look_expects": str("For Apple Log footage with a .cube look: \"log\" (the default once a .cube is set) gives the look the original Log image, \"rec709\" one already converted, for a LUT made for normal video.")], required: ["clip_ids"]),
            tool("list_looks", "List looks", "The built-in looks for set_grade.", readOnly: true),
            tool("set_audio", "Set level and fades", "Use a linked audio clip's id to adjust just that recording. Fades affect sound on audio clips and the picture on video, photos, titles and solids.", ["clip_id": str("A clip's id."), "gain_db": num("Sound level in dB, -60...12. Set -60 to mute this clip."), "fade_in": num("Seconds."), "fade_out": num("Seconds.")], required: ["clip_id"]),
            tool("set_transition", "Set transition", "A transition into a clip from the clip that ends where it starts on the same track.", ["clip_id": str("The later clip's id."), "kind": ["type": "string", "enum": ["dissolve", "dipToBlack", "wipe", "none"]], "duration": num("Seconds (default 0.5).")], required: ["clip_id", "kind"]),
            tool("add_track", "Add track", "Adds an empty track on top of the others of its kind.", ["kind": ["type": "string", "enum": ["video", "audio"]]], required: ["kind"]),
            tool("set_sequence", "Set sequence", "The frame size, frame rate and dynamic range of the cut.", ["width": ["type": "integer"], "height": ["type": "integer"], "fps": num("23.976, 24, 25, 29.97, 30, 50, 59.94, 60, 100, 119.88 or 120."),
                 "hdr": ["type": "boolean", "description": "true: HDR (HLG): HDR footage keeps its highlights in the viewer and the export (10-bit HEVC); false: SDR (Rec.709)."]]),
            tool("playback", "Playback", "Play, pause or move the playhead.", ["action": ["type": "string", "enum": ["play", "pause", "seek"]], "time": num("For seek.")], required: ["action"]),
            tool("history", "Undo or redo", "Undoes or redoes the last change (each tool call is one change).", ["action": ["type": "string", "enum": ["undo", "redo"]]], required: ["action"]),
            tool("auto_edit", "Auto edit", "Builds a whole cut from the library on its own: best moments, cut to the beat of a song if there is one, titled. Replaces what's on the timeline (one undo brings it back)."),
            tool("new_project", "New project", "Starts an empty project, in a tab of its own (or the tab in front, if that's empty). What was open stays open in its tab. Every tool then works on the new one. Give a path to save it there straight away.",
                 ["path": str("Where to save it, like ~/Movies/My Film.room. The folder has to exist, and there can't be a file there already. Without one it's Untitled until it's saved.")]),
            tool("open_project", "Open project", "Opens an Editroom project file (.room) in a tab, or brings its tab to the front if it's open already, and answers once it's ready to edit. What was open stays open in its tab. Every tool then works on this one. Says which of its media can't be found.",
                 ["path": str("The project file's path.")], required: ["path"]),
            tool("save_project", "Save project", "Saves the project to its file. With a path, saves it there and carries on in that file, as Save As does; a project that's never been saved needs one.",
                 ["path": str("Where to save it, like ~/Movies/My Film.room (default: the file it's in). The folder has to exist."),
                  "overwrite": ["type": "boolean", "description": "Replace another project already at that path. Only if the person asked for it (default false)."]]),
        ] + moreDefinitions
    }

    // MARK: Calls

    static func call(_ name: String, _ args: [String: Any], model: EditorModel, client: MCPServer.Client?,
                     draft: MCPDraft? = nil) async throws -> [[String: Any]] {
        let who = client?.name ?? "Agent"
        draft?.called(name)
        /// The project as it is now: the Magic draft's while there is one.
        func now() -> Project { draft?.project ?? model.project }
        func notInMagic() throws {
            if draft != nil { throw MCPToolError("\(name) isn't available while making a Magic edit.") }
        }
        func text(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }
        func json(_ v: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return text(String(data: d, encoding: .utf8) ?? "{}")
        }
        let p = now()
        func overwrote(_ edits: [MagicEdit]) -> [[String: Any]] { Self.overwrote(edits, in: p) }

        switch name {
        case "get_project":
            return json(projectJSON(p, media: model.media, title: model.title, playhead: draft?.playhead ?? model.playhead)
                .merging(["path": model.openPath ?? NSNull()]) { $1 })

        case "list_media":
            // Labels most of the library shares ("structure", "people" in a vlog) don't tell clips apart: left out.
            let tagged = p.assets.compactMap { model.media.sceneTags($0.id) }
            var counts: [String: Int] = [:]
            for t in tagged { for name in Set(t.tags.map(\.name)) { counts[name, default: 0] += 1 } }
            let common = tagged.count >= 4 ? Set(counts.filter { Double($0.value) >= Double(tagged.count) * 0.6 }.keys) : []
            let tree = MediaTree(p)
            return json(p.assets.map { a in
                var d = assetJSON(a, media: model.media, common: common)
                // The folder it's in, for media brought in as a folder ("B-roll / Drone").
                if let at = tree.folder(of: a) { d["folder"] = tree.label(at) }
                return d
            })

        case "list_looks":
            return json(BuiltInLook.all.map(\.name))

        case "import_media":
            try notInMagic()
            let paths = args["paths"] as? [String] ?? []
            let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let missing = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
            guard missing.isEmpty else { throw MCPToolError("No file at " + missing.map(\.path).joined(separator: ", ")) }
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles(urls, offerMatch: false) { cont.resume(returning: $0) }
            }
            return json(["imported": assets.map(assetJSON), "failed": urls.count - assets.count])

        case "download_media":
            guard let link = args["url"] as? String, let url = URL(string: link.trimmingCharacters(in: .whitespaces)) else {
                throw MCPToolError("url is needed: the https link to the audio file.")
            }
            let folder = MediaDownload.folder(for: model.fileURL)
            let file: URL
            do {
                file = try await MediaDownload.fetch(url, name: args["name"] as? String, sourcePage: args["source_page"] as? String,
                                                     licence: args["licence"] as? String, into: folder)
            } catch let e as MediaDownload.Failure {
                throw MCPToolError(e.message)
            }
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([file], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard let asset = assets.first else { throw MCPToolError("Downloaded it, but couldn't add it to the library.") }
            draft?.addAsset(asset)
            var out = assetJSON(asset)
            out["saved_to"] = file.path
            return json(["added": out, "note": "In the library now; add it with add_clip."])

        case "analyze_media":
            let asset = try assetArg(args, p)
            if asset.kind == .audio {
                guard let m = await MediaAnalyzer.music(asset.url) else { throw MCPToolError("Couldn't read the sound in \(asset.name).") }
                let bars = m.beats.indices.filter(m.isBarStart).map { round3(m.beats[$0]) }
                return json(["bpm": round3(m.bpm), "beat_length": round3(m.period), "beat_count": m.beats.count,
                             "first_beat": round3(m.beats.first ?? 0), "bar_starts": Array(bars.prefix(80))])
            }
            guard let a = await MediaAnalyzer.clip(asset.url, kind: asset.kind) else { throw MCPToolError("Couldn't look at \(asset.name).") }
            let length = (args["moment_length"] as? Double) ?? 2
            let score = AutoPlanner.scorer(a.samples)
            let moments = AutoPlanner.moments(a, limit: asset.duration, length: length, score: score)
            let mean = a.samples.map(\.luma).reduce(0, +) / Double(max(1, a.samples.count))
            var out: [String: Any] = [
                "duration": round3(min(a.duration, asset.duration)),
                "best_moments": moments.map { ["start": round3($0.start), "end": round3($0.end), "score": round3($0.score), "faces": $0.faces] },
                "average_brightness": round3(mean),
                "has_faces": a.samples.contains { $0.faces > 0 },
            ]
            if let created = a.created { out["filmed"] = ISO8601DateFormatter().string(from: created) }
            if a.samples.contains(where: { $0.utility == true }) { out["looks_like_a_screenshot_or_document"] = true }
            return json(out)

        case "get_transcript":
            let asset = try assetArg(args, p)
            let trackID = try args["source_audio_track_id"].map(sourceAudioID)
            guard let source = model.media.speechSource(asset.id, trackID: trackID) else {
                if trackID != nil { throw MCPToolError("That source recording isn't available. Check list_media.") }
                return json(["asset_id": asset.id.uuidString, "status": "no_sound", "note": "\(asset.name) has no sound."])
            }
            guard Transcripts.available else {
                return json(["asset_id": asset.id.uuidString, "status": "unavailable", "note": "Hearing speech needs macOS 26 on this Mac."])
            }
            guard let t = await Transcripts.shared.ready(source) else {
                if Transcripts.shared.state(for: source) == .unsupported, let language = Transcripts.shared.unsupportedLanguage {
                    return json(["asset_id": asset.id.uuidString, "status": "unsupported_language",
                                 "note": "\(language) speech can't be transcribed on this Mac (Apple's on-device speech recognition doesn't have it). The person can choose the speech language in Editroom's Settings › General."])
                }
                return json(["asset_id": asset.id.uuidString, "status": "failed", "note": "Couldn't hear what's said in \(asset.name)."])
            }
            var result = transcriptJSON(t, asset: asset, words: args["words"] as? Bool ?? false)
            result["source_audio_track_id"] = source.trackID
            return json(result)

        case "look_at_media":
            let asset = try assetArg(args, p)
            guard asset.kind != .audio else { throw MCPToolError("\(asset.name) is sound only; analyze_media finds its beats.") }
            let frames = (args["frames"] as? Int) ?? 6
            let times = (args["times"] as? [Any])?.compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
            guard let sheet = await ContactSheet.make(asset, frames: frames, around: times) else { throw MCPToolError("Couldn't look at \(asset.name).") }
            let note = asset.kind == .image ? "\(asset.name), a photo." :
                "\(asset.name), \(round3(asset.duration))s long. Frames at " + sheet.times.map { String(format: "%.1fs", $0) }.joined(separator: ", ") + ", left to right, top to bottom."
            let saved = MediaNotes.note(for: asset.path).map { " Its saved notes: \($0.text) Update them with note_media if you see more." }
                ?? " Save what you see with note_media."
            return [["type": "image", "data": sheet.jpeg.base64EncodedString(), "mimeType": "image/jpeg"], ["type": "text", "text": note + saved]]

        case "note_media":
            let asset = try assetArg(args, p)
            guard let text = (args["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw MCPToolError("Give notes: what's in it, with times.")
            }
            MediaNotes.save(text, for: asset.path, by: client?.name)
            return [["type": "text", "text": "Saved. list_media will show it with \(asset.name)."]]

        case "get_frame":
            guard !p.clips.isEmpty else { throw MCPToolError("The timeline is empty.") }
            let t = (args["time"] as? Double) ?? draft?.playhead ?? model.playhead
            guard let img = await model.snapshot(of: p, at: t), let tiff = img.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw MCPToolError("Couldn't render a frame at \(t)s.")
            }
            return [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
                    ["type": "text", "text": "Frame at \(round3(t))s."]]

        case "add_clip":
            let asset = try assetArg(args, p)
            let audioOnly = asset.kind == .audio
            let track = try trackArg(args["track"] as? String ?? (audioOnly ? "A1" : "V1"), p, kind: audioOnly ? .audio : .video)
            let start = max(0, (args["start"] as? Double) ?? (p.clips.filter { $0.trackID == track }.map(\.end).max() ?? 0))
            let source = max(0, (args["source_start"] as? Double) ?? 0)
            guard asset.kind == .image || source < asset.duration - 0.05 else { throw MCPToolError("source_start is past the end of \(asset.name) (\(round3(asset.duration))s).") }
            let rest = asset.kind == .image ? 5 : asset.duration - source
            let length = max(1 / p.fps, min((args["duration"] as? Double) ?? rest, asset.kind == .image ? 3600 : rest))
            var edits: [MagicEdit] = []
            let audioTrack = audioOnly ? track : p.freeTrack(.audio, start: p.snapFrame(start), duration: p.snapFrame(length)) ?? UUID()
            var clips = model.makeClips(.asset(asset.id), at: p.snapFrame(start), videoTrack: audioOnly ? (p.videoTracks.first?.id ?? track) : track,
                                        audioTrack: audioTrack)
            for i in clips.indices {
                clips[i].sourceStart = asset.kind == .image ? 0 : source
                clips[i].duration = p.snapFrame(length)
            }
            guard let first = clips.first else { throw MCPToolError("Couldn't make a clip from \(asset.name).") }
            if asset.kind == .video, (model.media.runtimes[asset.id]?.audioSources.count ?? 0) > 1, p.overlaps(first) {
                throw MCPToolError("That video track is occupied. Choose another track or start time.")
            }
            if args["source_audio_track_ids"] != nil {
                let edit = try sourceAudioEdit(args, video: first, project: p, media: model.media)
                edits += edit.newTracks.map { addTrackEdit(.audio, id: $0.id) }
                clips = [first] + edit.sounds
            } else if asset.kind == .video, asset.hasAudio, p.track(audioTrack) == nil {
                edits.append(addTrackEdit(.audio, id: audioTrack))
            }
            edits.append(.place(clips, asset: asset.id))
            try await perform(edits, model, who, draft)
            var out: [String: Any] = ["added": clips.map { clipJSON($0, now(), media: model.media) }]
            if asset.kind == .video, !asset.hasAudio { out["note"] = "\(asset.name) has no sound, so no audio clip was added." }
            return json(out) + overwrote(edits)

        case "set_source_audio_tracks":
            let clip = try clipArg(args, p)
            guard let link = clip.linkID, let video = p.clips.first(where: { $0.linkID == link && $0.kind == .video }) else {
                throw MCPToolError("Choose a video with linked sound.")
            }
            let edit = try sourceAudioEdit(args, video: video, project: p, media: model.media)
            try await perform([.change(video.id, "Source audio", edit.apply)], model, who, draft)
            return json(clipsJSON([video.id] + edit.sounds.map(\.id), now()))

        case "add_title":
            let words = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { throw MCPToolError("The title needs some text.") }
            let start = max(0, (args["start"] as? Double) ?? 0)
            let length = max(1 / p.fps, (args["duration"] as? Double) ?? 3)
            let track: UUID
            var edits: [MagicEdit] = []
            if let name = args["track"] as? String {
                track = try trackArg(name, p, kind: .video)
            } else {
                // Above the picture: the first video track (not V1) that's free there.
                let free = p.videoTracks.dropFirst().first { t in !t.locked && !p.clips.contains { $0.trackID == t.id && $0.start < start + length && $0.end > start } }
                if let t = free?.id {
                    track = t
                } else if draft != nil {
                    // None free: a new one on top, in the same step as the title.
                    track = UUID()
                    edits.append(addTrackEdit(.video, id: track))
                } else {
                    model.addTrack(.video)
                    track = model.project.videoTracks.last!.id
                }
            }
            var clip = Clip(trackID: track, kind: .text, start: p.snapFrame(start), duration: p.snapFrame(length))
            clip.text.string = ""
            edits += [.place([clip], asset: nil), .type(clip.id, words)]
            try await perform(edits, model, who, draft)
            return json(["added": ["id": clip.id.uuidString, "track": trackName(track, now()), "start": round3(clip.start), "end": round3(clip.end)]]) + overwrote(edits)

        case "move_clip":
            let c = try clipArg(args, p)
            let start = max(0, try numArg(args, "start"))
            var tracks: [UUID: UUID] = [:]
            if let name = args["track"] as? String {
                tracks[c.id] = try trackArg(name, p, kind: c.kind.trackKind)
            }
            let ids = Array(try linkedGroup(c, p))
            let edits = [MagicEdit.move(ids, from: c.start, to: p.snapFrame(start), tracks: tracks)]
            try await perform(edits, model, who, draft)
            return json(clipsJSON(ids, now())) + overwrote(edits)

        case "trim_clip":
            let c = try clipArg(args, p)
            let ids = Array(try linkedGroup(c, p))
            var edits: [MagicEdit] = []
            var newStart = c.start, newEnd = c.end
            if let s = args["start"] as? Double {
                // Not before the start of the file.
                let earliest = c.playsSource ? c.start - c.timelineSpan(from: 0, to: c.sourceStart) : 0
                newStart = p.snapFrame(max(max(0, earliest), s))
            }
            if let e = args["end"] as? Double {
                var latest = Double.infinity
                if c.playsSource, let limit = p.sourceLimit(c) { latest = c.start + c.timelineSpan(from: c.sourceStart, to: limit) }
                newEnd = p.snapFrame(min(latest, e))
            }
            guard newEnd - newStart >= 1 / p.fps else { throw MCPToolError("That would leave the clip with no length.") }
            if args["ripple"] as? Bool == true, newStart != c.start || newEnd != c.end {
                guard ids.contains(c.id) else { throw MCPToolError("That clip's track is locked.") }
                let edit = try checkedTimingChange(c.id, "Ripple Trim", in: p) { $0.rippleTrim(c, ids: Set(ids), start: newStart, end: newEnd) }
                try await perform([edit], model, who, draft)
                return json(clipsJSON(ids, now()))
            }
            if newStart != c.start { edits.append(.trimHead(ids, from: c.start, to: newStart)) }
            if newEnd != c.end { edits.append(.trimTail(ids, from: c.end, to: newEnd)) }
            guard !edits.isEmpty else { return json(clipsJSON(ids, p)) }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(ids, now())) + overwrote(edits)

        case "set_speed":
            let c = try clipArg(args, p)
            guard c.playsSource else { throw MCPToolError("Only video and sound clips have a speed.") }
            let speed = try numArg(args, "speed").clamped(to: 0.05...100)
            let ids = try linkedGroup(c, p)
            let label = speed >= 1 ? String(format: "Speed ×%g", speed) : String(format: "Slow ×%g", speed)
            let edit = try checkedTimingChange(c.id, label, in: p) { $0.setSpeed(ids: ids, speed: speed) }
            try await perform([edit], model, who, draft)
            return json(clipsJSON(Array(ids), now()))

        case "set_captions":
            let given = Set((args["clip_ids"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
            if !(args["clip_ids"] as? [String] ?? []).isEmpty, given.isEmpty { throw MCPToolError("clip_ids aren't clip ids from get_project.") }
            if args["remove"] as? Bool == true {
                let targets = p.captionTargets(given)
                try await perform([.change(targets.first, given.isEmpty ? "No captions" : "Remove captions") { proj in
                    if given.isEmpty { proj.removeCaptionTrack() } else { proj.removeCaptions(targets) }
                }], model, who, draft)
                return json(["captions": captionsJSON(draft?.project ?? model.project, model)])
            }
            guard Transcripts.available else { throw MCPToolError("Captions need speech recognition, which needs macOS 26 on this Mac.") }
            let targets = p.unlocked(given.isEmpty ? (p.captions == nil ? p.defaultCaptionTargets : []) : p.captionTargets(given))
            if !given.isEmpty, targets.isEmpty { throw MCPToolError("Those clips have no sound to caption.") }
            if p.captions == nil, targets.isEmpty { throw MCPToolError("There's no one talking to caption: give clip_ids of clips with speech.") }
            if args["edit"] != nil, p.captions == nil, targets.isEmpty { throw MCPToolError("There are no captions to edit.") }
            // What's said in them, heard first, so the captions are there when this returns.
            for c in p.clips where targets.contains(c.id) {
                if let source = model.media.speechSource(for: c) { _ = await Transcripts.shared.ready(source) }
            }
            // Captions to fix, found on the captions as they'll be once these clips are captioned and look as asked.
            let restyle = try captionStyleChange(args)
            var after = p
            after.addCaptions(targets)
            if after.captions != nil { restyle(&after.captions!.style) }
            let shown = CaptionLayout.blocks(after) { model.media.transcript($0) }
            var fixes: [(CaptionBlock, String)] = []
            for e in args["edit"] as? [[String: Any]] ?? [] {
                guard let at = double(e["at"]), let text = e["text"] as? String else {
                    throw MCPToolError("Each edit needs at (timeline seconds) and text.")
                }
                let near = shown.first { at >= $0.start && at < $0.end }
                    ?? shown.min { abs(($0.start + $0.end) / 2 - at) < abs(($1.start + $1.end) / 2 - at) }.flatMap { b in
                        at >= b.start - 0.5 && at < b.end + 0.5 ? b : nil
                    }
                guard let b = near else { throw MCPToolError("No caption at \(String(format: "%.2f", at))s.") }
                fixes.append((b, text))
            }
            let hidden = args["hidden"] as? Bool
            try await perform([.change(targets.first, "Captions") { proj in
                proj.addCaptions(targets)
                if proj.captions != nil { restyle(&proj.captions!.style) }
                if let hidden { proj.captions?.hidden = hidden }
                for (b, text) in fixes { proj.setCaptionText(b, to: text) }
            }], model, who, draft)
            return json(["captions": captionsJSON(draft?.project ?? model.project, model)])

        case "set_speed_ramp":
            let c = try clipArg(args, p)
            guard c.playsSource else { throw MCPToolError("Only video and sound clips have a speed.") }
            let ids = try linkedGroup(c, p)
            func number(_ k: String) -> Double? { (args[k] as? Double) ?? (args[k] as? Int).map(Double.init) }
            if args["remove"] as? Bool == true {
                let edit = try checkedTimingChange(c.id, "No ramp", in: p) { $0.retime(ids: ids) { $0.ramp = nil } }
                try await perform([edit], model, who, draft)
                return json(clipsJSON(Array(ids), now()))
            }
            guard let speed = number("speed")?.clamped(to: 0.05...100) else { throw MCPToolError("speed is needed (or remove: true).") }
            let s0 = c.sourceStart, L = max(1e-6, c.sourceLength), s1 = s0 + L
            let ease = max(0.04, number("ease") ?? 0.4)
            let around = (number("around") ?? 1).clamped(to: 0.05...100)
            let from = number("from").map { min(max($0, s0), s1) }
            let to = number("to").map { min(max($0, from ?? s0), s1) }
            guard from != nil || to != nil else { throw MCPToolError("Give from and/or to (seconds in the file); for one speed throughout, use set_speed.") }
            let f = { (s: Double) in min(1, max(0, (s - s0) / L)) }
            var points = (0.0, 0.0, 1.0, 1.0)
            if let from, from > s0 + 1e-3 { points.0 = f(from - ease); points.1 = f(from) }
            if let to, to < s1 - 1e-3 { points.2 = f(to); points.3 = f(to + ease) }
            if points.1 - points.0 < 0.001, points.3 - points.2 < 0.001 { throw MCPToolError("That ramp would sit outside the clip: from and to should be inside its part of the file (\(String(format: "%.2f", s0))–\(String(format: "%.2f", s1))s).") }
            let label = speed < around ? "Slow-mo ramp" : "Speed ramp"
            let edit = try checkedTimingChange(c.id, label, in: p) {
                $0.setRamp(ids: ids, speed: speed, points: points, start: around, end: around)
            }
            try await perform([edit], model, who, draft)
            return json(clipsJSON(Array(ids), now()))

        case "split_clip":
            let c = try clipArg(args, p)
            let at = p.snapFrame(try numArg(args, "at"))
            guard at > c.start + 0.5 / p.fps, at < c.end - 0.5 / p.fps else { throw MCPToolError("\(round3(at))s isn't inside the clip (\(round3(c.start))–\(round3(c.end))).") }
            let ids = Array(try linkedGroup(c, p))
            var pieces: [UUID: UUID] = [:]
            for id in ids { pieces[id] = UUID() }
            try await perform([.blade(ids, at: at, pieces: pieces, link: UUID())], model, who, draft)
            return json(["left": clipsJSON(ids, now()), "right": clipsJSON(ids.compactMap { pieces[$0] }, now())])

        case "delete_clips":
            let raw = args["clip_ids"] as? [String] ?? []
            let ids = try raw.map { s -> UUID in
                guard let id = UUID(uuidString: s), p.clip(id) != nil else { throw MCPToolError("No clip with id \(s).") }
                return id
            }
            let all = Array(p.unlockedGroups(Set(ids)))
            guard !all.isEmpty else { throw MCPToolError("Nothing to delete (locked tracks?).") }
            let ripple = args["ripple"] as? Bool ?? false
            if p.hasLinkedRecordings {
                let omitted = p.linked(Set(ids)).subtracting(all)
                guard !p.clips.contains(where: { omitted.contains($0.id) && $0.linkID != nil && $0.sourceAudioTrackID != nil }) else { throw timingConflict }
                var proposed = p
                guard !ripple || proposed.remove(ids: Set(all), ripple: true) else { throw timingConflict }
            }
            try await perform([.remove(all, ripple: ripple)], model, who, draft)
            return text("Deleted \(all.count) clip\(all.count == 1 ? "" : "s").")

        case "remove_range":
            let a = p.snapFrame(try numArg(args, "start")), b = p.snapFrame(try numArg(args, "end"))
            guard a >= 0, b > a + 0.5 / p.fps else { throw MCPToolError("end has to be after start (and start 0 or more).") }
            let tracks = try rippleTracks(args, p)
            let edit = try checkedTimingChange(nil, "Ripple Delete", in: p) { $0.rippleRemove(from: a, to: b, tracks: tracks) }
            try await perform([edit], model, who, draft)
            return text("Took \(round3(b - a))s out (\(round3(a))–\(round3(b))s) on \(tracks.count) track\(tracks.count == 1 ? "" : "s"); everything after it moved up.")

        case "insert_gap":
            let at = p.snapFrame(try numArg(args, "at")), gap = p.snapFrame(try numArg(args, "duration"))
            guard at >= 0, gap > 0.5 / p.fps else { throw MCPToolError("at has to be 0 or more, and duration at least a frame.") }
            let tracks = try rippleTracks(args, p)
            let cut = p.clips.filter { tracks.contains($0.trackID) && $0.start < at - 0.5 / p.fps && $0.end > at + 0.5 / p.fps }
            let edit = try checkedTimingChange(nil, "Insert Gap", in: p) { $0.insertGap(at: at, duration: gap, tracks: tracks) }
            try await perform([edit], model, who, draft)
            return json(["gap": ["start": round3(at), "end": round3(at + gap)], "tracks": tracks.count,
                         "cut": cut.map { ["id": $0.id.uuidString, "name": p.name(of: $0), "track": trackName($0.trackID, p)] }] as [String: Any])

        case "set_grade":
            let raw = args["clip_ids"] as? [String] ?? (args["clip_id"] as? String).map { [$0] } ?? []
            var edits: [MagicEdit] = []
            for s in raw {
                guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s).") }
                guard c.kind != .audio else { throw MCPToolError("\(p.name(of: c)) is sound; it has no color.") }
                guard c.kind == .video || c.kind == .image else {
                    throw MCPToolError("\(p.name(of: c)) is a \(c.kind == .text ? "title: its color, outline and shadow are set with set_title_style" : "solid: its color is set with set_solid_color"), not graded.")
                }
                if let look = args["look"] as? String {
                    if look.lowercased() == "none" {
                        edits.append(.change(id, "No look") { proj in
                            if let i = proj.index(of: id) { var g = proj.clips[i].grade ?? ColorGrade(); g.look = nil; proj.clips[i].grade = g.isNeutral ? nil : g }
                        })
                    } else {
                        let path = (look as NSString).expandingTildeInPath
                        if BuiltInLook.named(look) == nil, path.lowercased().hasSuffix(".cube") {
                            guard FileManager.default.fileExists(atPath: path) else { throw MCPToolError("No file at \(path).") }
                            guard GradeBaker.cubeFile(path) != nil else {
                                throw MCPToolError("\((path as NSString).lastPathComponent) isn't a 3D .cube LUT Editroom can read (it needs a LUT_3D_SIZE line and that many³ rows of three numbers).")
                            }
                        }
                        guard BuiltInLook.named(look) != nil || (path.lowercased().hasSuffix(".cube") && GradeBaker.cubeFile(path) != nil) else {
                            throw MCPToolError("No look called \(look). list_looks has the built-in ones.")
                        }
                        edits.append(.look(id, name: BuiltInLook.named(look) != nil ? look : path))
                    }
                }
                for key in MagicGradeKey.allCases {
                    let field = key == .exposure ? "exposure" : key == .contrast ? "contrast" : "saturation"
                    if let v = args[field] as? Double { edits.append(.grade(id, key, to: v.clamped(to: key.range))) }
                }
                let intensity = args["look_intensity"] as? Double, temp = args["temperature"] as? Double, tint = args["tint"] as? Double
                let lows = args["shadows_level"] as? Double, mids = args["midtones_level"] as? Double, highs = args["highlights_level"] as? Double
                let enabled = args["enabled"] as? Bool
                let expects = try (args["look_expects"] as? String).map { v -> Bool in
                    guard v == "log" || v == "rec709" else { throw MCPToolError("look_expects is log or rec709.") }
                    return v == "log"
                }
                if intensity != nil || temp != nil || tint != nil || lows != nil || mids != nil || highs != nil || enabled != nil || expects != nil {
                    edits.append(.change(id, "Color") { proj in
                        guard let i = proj.index(of: id) else { return }
                        var g = proj.clips[i].grade ?? ColorGrade()
                        if let intensity { g.lookIntensity = intensity.clamped(to: 0...1) }
                        if let temp { g.temperature = temp.clamped(to: -50...50) }
                        if let tint { g.tint = tint.clamped(to: -50...50) }
                        if let lows { g.shadowsLevel = lows.clamped(to: -100...100) }
                        if let mids { g.midtonesLevel = mids.clamped(to: -100...100) }
                        if let highs { g.highlightsLevel = highs.clamped(to: -100...100) }
                        if let enabled { g.off = !enabled }
                        if let expects { g.lookIsLog = expects ? true : nil }
                        proj.clips[i].grade = g.isNeutral ? nil : g
                    })
                }
            }
            guard !edits.isEmpty else { throw MCPToolError("Nothing to change: give clip_ids and at least one setting.") }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(raw.compactMap(UUID.init(uuidString:)), now()))

        case "set_audio":
            let c = try clipArg(args, p)
            var edits: [MagicEdit] = []
            if let g = args["gain_db"] as? Double { edits.append(.gain(c.id, from: c.gainDB, to: g.clamped(to: -60...12))) }
            if let f = args["fade_in"] as? Double { edits.append(.fadeIn(c.id, to: max(0, min(f, c.duration)))) }
            if let f = args["fade_out"] as? Double { edits.append(.fadeOut(c.id, to: max(0, min(f, c.duration)))) }
            guard !edits.isEmpty else { throw MCPToolError("Give gain_db, fade_in or fade_out.") }
            try await perform(edits, model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_transition":
            let c = try clipArg(args, p)
            let kindName = args["kind"] as? String ?? "dissolve"
            if kindName == "none" {
                try await perform([.change(c.id, "No transition") { proj in if let i = proj.index(of: c.id) { proj.clips[i].transitionIn = nil } }], model, who, draft)
            } else {
                guard let kind = TransitionKind(rawValue: kindName) else { throw MCPToolError("kind is dissolve, dipToBlack, wipe or none.") }
                guard p.clips.contains(where: { $0.trackID == c.trackID && $0.id != c.id && abs($0.end - c.start) < 1e-3 }) else {
                    throw MCPToolError("Nothing ends where this clip starts on its track, so there's nothing to transition from.")
                }
                let t = Transition(kind: kind, duration: max(0.04, (args["duration"] as? Double) ?? 0.5))
                try await perform([.transition(c.id, t)], model, who, draft)
            }
            return json(clipsJSON([c.id], now()))

        case "add_track":
            let kind: TrackKind = (args["kind"] as? String) == "audio" ? .audio : .video
            if let draft { draft.apply([addTrackEdit(kind, id: UUID())]) } else { model.addTrack(kind) }
            let tracks = now().tracks(kind)
            return text("Added \(kind == .video ? "V" : "A")\(tracks.count).")

        case "set_sequence":
            var size: (Int, Int)?
            if let w = args["width"] as? Int, let h = args["height"] as? Int {
                guard w >= 16, h >= 16, w <= 8192, h <= 8192 else { throw MCPToolError("Width and height are 16…8192.") }
                size = (w, h)
            }
            let fps = (args["fps"] as? Double).map(EditorModel.standardFPS)
            let hdr = args["hdr"] as? Bool
            if let draft {
                draft.apply([.change(nil, "Sequence") { proj in
                    if let size { proj.width = size.0; proj.height = size.1 }
                    if let fps { proj.fps = fps }
                    if let hdr { proj.hdr = hdr ? true : nil }
                    proj.settingsLocked = true
                }])
            } else {
                if let size { model.setSequence(width: size.0, height: size.1) }
                if let fps { model.setFPS(fps) }
                if let hdr { model.setHDR(hdr) }
            }
            let q = now()
            return json(["width": q.width, "height": q.height, "fps": q.fps, "hdr": q.isHDR])

        case "playback":
            if let draft {
                // Nothing plays during a Magic edit; seeking moves get_frame's default time.
                if args["action"] as? String == "seek" { draft.playhead = max(0, try numArg(args, "time")) }
                return text("Playhead at \(String(format: "%.3f", draft.playhead))s. Playback is off while making a Magic edit; use get_frame to see the cut.")
            }
            switch args["action"] as? String {
            case "play": model.play()
            case "pause": model.pause()
            case "seek": model.seek(to: max(0, try numArg(args, "time")))
            default: throw MCPToolError("action is play, pause or seek.")
            }
            return text("Playhead at \(String(format: "%.3f", model.playhead))s, \(model.isPlaying ? "playing" : "paused").")

        case "history":
            if let draft {
                switch args["action"] as? String {
                case "undo":
                    guard draft.canUndo else { throw MCPToolError("Nothing to undo.") }
                    draft.undo()
                case "redo":
                    guard draft.canRedo else { throw MCPToolError("Nothing to redo.") }
                    draft.redo()
                default: throw MCPToolError("action is undo or redo.")
                }
                return text("Done. \(draft.project.clips.count) clips on the timeline.")
            }
            switch args["action"] as? String {
            case "undo":
                guard model.canUndo else { throw MCPToolError("Nothing to undo.") }
                model.undo()
            case "redo":
                guard model.canRedo else { throw MCPToolError("Nothing to redo.") }
                model.redo()
            default: throw MCPToolError("action is undo or redo.")
            }
            return text("Done. \(model.project.clips.count) clips on the timeline.")

        case "auto_edit":
            try notInMagic()
            while MagicShow.isRunning || MagicState.shared.busy { try? await Task.sleep(nanoseconds: 50_000_000) }
            MagicShow.start(model: model, fromMouse: false)
            try? await Task.sleep(nanoseconds: 100_000_000)
            while MagicShow.isRunning || MagicState.shared.busy { try? await Task.sleep(nanoseconds: 100_000_000) }
            return json(projectJSON(model.project, media: model.media, title: model.title, playhead: model.playhead))

        case "save_project":
            try notInMagic()
            guard !model.needsRestore else { throw MCPToolError("Editroom is still opening this project. Try again in a moment.") }
            guard args["path"] != nil || model.fileURL != nil else {
                throw MCPToolError("This project has never been saved. Give a path to save it to, or ask the person to save it (File > Save).")
            }
            let url = try args["path"].map { try saveTarget($0, for: model, overwrite: args["overwrite"] as? Bool ?? false) } ?? model.fileURL!
            try save(model, to: url)
            return json(["saved": true, "name": model.title, "path": model.openPath ?? url.path])

        case "new_project":
            try notInMagic()
            // Checked before anything opens, so a wrong path leaves no empty tab behind.
            let url = try args["path"].map { try saveTarget($0, for: nil, overwrite: false) }
            try await Workspace.shared.readyToSwitch()
            let tab = try Workspace.shared.emptyTab()
            if let url { try save(tab, to: url) }
            return json(openedJSON(tab))

        case "open_project":
            try notInMagic()
            let url = try pathArg(args["path"])
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &folder), !folder.boolValue else { throw MCPToolError("There's no file at \(url.path).") }
            guard EditorModel.isProjectFile(url) else { throw MCPToolError("\(url.lastPathComponent) isn't an Editroom project (.room). To add media, use import_media.") }
            try await Workspace.shared.readyToSwitch()
            let tab: EditorModel
            let already = Workspace.shared.tab(holding: url)
            if let already {
                Workspace.shared.select(already)
                guard Workspace.shared.active === already else { throw MCPToolError("Couldn't bring \(url.lastPathComponent)'s tab to the front.") }
                tab = already
            } else {
                // Read once first: one that can't be opened leaves no empty tab behind.
                guard let data = try? Data(contentsOf: url), (try? JSONDecoder().decode(SavedDocument.self, from: data)) != nil else {
                    throw MCPToolError("Couldn't open \(url.lastPathComponent): it can't be read, or it isn't an Editroom project.")
                }
                tab = try Workspace.shared.emptyTab()
                // Missing media is reported in the answer rather than in a dialog the agent can't see.
                do { try tab.openFile(url, offerLocate: false) } catch { throw MCPToolError("Couldn't open \(url.lastPathComponent).") }
            }
            let ready = await tab.finishedLoading(within: 60)
            var out = openedJSON(tab)
            if already != nil { out["was_open"] = true }
            if !ready { out["note"] = "Its media is still loading. Wait a little before editing." }
            return json(out)

        default:
            if let out = try await callMore(name, args, model: model, who: who, draft: draft) { return out }
            throw MCPToolError("No tool called \(name).")
        }
    }

    // MARK: Projects

    /// A file's path as an agent gives it: whole, or from the home folder with ~.
    private static func pathArg(_ value: Any?) throws -> URL {
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { throw MCPToolError("path is needed.") }
        let path = (raw as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { throw MCPToolError("Give the whole path, starting with / or ~.") }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// Where to save a project: always a .room file, in a folder that exists, and never over another file unless
    /// that's asked for. `model` is the project being saved (nil: a new one).
    private static func saveTarget(_ value: Any, for model: EditorModel?, overwrite: Bool) throws -> URL {
        var url = try pathArg(value)
        let fm = FileManager.default
        var folder: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue { throw MCPToolError("\(url.path) is a folder. Add a file name, like \(url.path)/My Film.room.") }
        if let model, let own = model.fileURL, Workspace.sameFile(own, url) { return own }
        if url.pathExtension.lowercased() != "room" { url = url.appendingPathExtension("room") }
        let parent = url.deletingLastPathComponent()
        guard fm.fileExists(atPath: parent.path, isDirectory: &folder), folder.boolValue else { throw MCPToolError("There's no folder at \(parent.path).") }
        if let model, let own = model.fileURL, Workspace.sameFile(own, url) { return own }
        if Workspace.shared.tabs.contains(where: { $0 !== model && $0.openPath.map { Workspace.sameFile(URL(fileURLWithPath: $0), url) } == true }) {
            throw MCPToolError("\(url.lastPathComponent) is open in another tab. Save under another name.")
        }
        if fm.fileExists(atPath: url.path, isDirectory: &folder) {
            guard !folder.boolValue else { throw MCPToolError("\(url.path) is a folder.") }
            guard overwrite else {
                throw MCPToolError(model == nil ? "There's already a file at \(url.path). Choose another name, or use open_project to open it."
                    : "There's already a file at \(url.path). Choose another name, or set overwrite if the person wants it replaced.")
            }
        }
        return url
    }

    private static func save(_ model: EditorModel, to url: URL) throws {
        do { try model.save(as: url) } catch { throw MCPToolError("Couldn't save to \(url.path): \(error.localizedDescription)") }
    }

    /// The project now in front, in short.
    private static func openedJSON(_ model: EditorModel) -> [String: Any] {
        let p = model.project
        var d: [String: Any] = ["name": model.title, "path": model.openPath ?? NSNull(), "clips": p.clips.count, "media": p.assets.count,
                                "sequence": ["width": p.width, "height": p.height, "fps": p.fps, "duration": round3(p.duration)]]
        let missing = model.missingAssets
        if !missing.isEmpty { d["missing_media"] = missing.map { ["name": $0.name, "path": $0.path] } }
        return d
    }

    // MARK: Performing

    /// What placing, moving or trimming clips did to the clips underneath, as an extra note after the tool's result
    /// (none if nothing was): the agent can't see a neighbour lose its start, or a linked sound go.
    private static func overwrote(_ edits: [MagicEdit], in p: Project) -> [[String: Any]] {
        var kept = Set<UUID>()
        for e in edits {
            switch e {
            case .place(let clips, _): kept.formUnion(clips.map(\.id))
            case .move(let ids, _, _, _), .trimHead(let ids, _, _), .trimTail(let ids, _, _): kept.formUnion(ids)
            default: break
            }
        }
        var q = p
        for e in edits { e.apply(&q, 1) }
        let known = Set(p.clips.map(\.id))
        let eps = 1e-6
        let hit = p.clips.filter { !kept.contains($0.id) }.compactMap { c -> [String: Any]? in
            // What's left of it: itself, and the pieces cut off it, which have new ids.
            let left = q.clips.filter { n in
                n.id == c.id || (!known.contains(n.id) && !kept.contains(n.id) && n.trackID == c.trackID && n.kind == c.kind
                    && n.assetID == c.assetID && n.start >= c.start - eps && n.end <= c.end + eps)
            }.sorted { $0.start < $1.start }
            if left.count == 1, abs(left[0].start - c.start) < eps, abs(left[0].end - c.end) < eps { return nil }
            var d: [String: Any] = ["id": c.id.uuidString, "name": p.name(of: c), "kind": c.kind.rawValue, "track": trackName(c.trackID, p),
                                    "change": left.isEmpty ? "removed" : left.count == 1 ? "trimmed" : "split",
                                    "was": ["start": round3(c.start), "end": round3(c.end)]]
            if !left.isEmpty { d["now"] = left.map { ["start": round3($0.start), "end": round3($0.end)] } }
            return d
        }
        guard !hit.isEmpty else { return [] }
        let out: [String: Any] = ["overwrote": hit, "note": "These clips were underneath and were overwritten. If that wasn't intended, undo with history; moving the clip away again doesn't bring them back."]
        let data = (try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]]
    }
    /// The tracks an edit across the whole sequence changes: the ones named, or every unlocked one.
    private static func rippleTracks(_ args: [String: Any], _ p: Project) throws -> Set<UUID> {
        let tracks: Set<UUID>
        if let names = args["tracks"] as? [String], !names.isEmpty {
            tracks = Set(try names.map { try trackArg($0, p, kind: $0.uppercased().hasPrefix("A") ? .audio : .video) }).filter { !p.isLocked($0) }
        } else {
            tracks = Set((p.videoTracks + p.audioTracks).filter { !$0.locked }.map(\.id))
        }
        guard !tracks.isEmpty else { throw MCPToolError(args["tracks"] == nil ? "Every track is locked." : "Those tracks are locked.") }
        return tracks
    }

    /// Plays edits with the agent's cursor and waits until they're done; during a Magic edit, just
    /// makes them in the draft.
    private static func perform(_ edits: [MagicEdit], _ model: EditorModel, _ who: String, _ draft: MCPDraft?) async throws {
        guard MagicEdit.hasRecordingSpace(edits, in: draft?.project ?? model.project) else {
            throw MCPToolError("The linked clips would overlap another clip. Choose a free track or time.")
        }
        if let draft { return draft.apply(edits) }
        reveal(edits, model)
        let color = Self.color(for: who)
        let start = AgentPresence.shared.take(who)
        let base = model.project
        let applied = await withCheckedContinuation { cont in
            Task { @MainActor in
                let cursor = MagicShow.Performer(name: who, color: color, start: start) { _ in cont.resume(returning: true) }
                if await !MagicShow.perform(model: model, base: base, edits: edits, as: cursor) { cont.resume(returning: false) }
            }
        }
        if !applied { throw MCPToolError("The project changed while waiting for another edit. Check get_project and try again.") }
    }

    /// Scrolls the timeline so what's being edited is in view.
    private static func reveal(_ edits: [MagicEdit], _ model: EditorModel) {
        var times: [Double] = []
        for e in edits {
            switch e {
            case .place(let clips, _): times += clips.flatMap { [$0.start, $0.end] }
            case .move(_, let from, let to, _): times += [from, to]
            case .trimHead(_, let from, let to), .trimTail(_, let from, let to): times += [from, to]
            case .blade(_, let at, _, _): times.append(at)
            default: times += e.clipIDs.compactMap { model.project.clip($0) }.flatMap { [$0.start, $0.end] }
            }
        }
        guard let lo = times.min(), let hi = times.max() else { return }
        let v = model.view
        let first = Double(v.scrollX / v.pps), last = Double((v.scrollX + v.viewWidth) / v.pps)
        guard lo < first || hi > last else { return }
        if hi - lo > last - first {
            model.setView(pps: (v.viewWidth - 80) / CGFloat(max(1, hi - lo)), scrollX: CGFloat(lo) * ((v.viewWidth - 80) / CGFloat(max(1, hi - lo))) - 40)
        } else {
            model.setView(scrollX: CGFloat(lo) * v.pps - v.viewWidth * 0.2)
        }
    }

    /// Claude in its orange, OpenAI's agents in their green, anyone else in a colour of their own.
    static func color(for name: String) -> NSColor {
        switch name {
        case "Claude": return NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case "Codex", "ChatGPT": return NSColor(srgbRed: 0.06, green: 0.64, blue: 0.50, alpha: 1)
        case "Antigravity": return NSColor(srgbRed: 0.30, green: 0.55, blue: 0.96, alpha: 1)
        default:
            var h: UInt64 = 1469598103934665603
            for b in name.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
            return NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.65, brightness: 0.95, alpha: 1)
        }
    }

    // MARK: Arguments

    private static func numArg(_ args: [String: Any], _ key: String) throws -> Double {
        if let d = args[key] as? Double { return d }
        if let i = args[key] as? Int { return Double(i) }
        throw MCPToolError("\(key) is needed, in seconds.")
    }

    private static func assetArg(_ args: [String: Any], _ p: Project) throws -> MediaAsset {
        guard let s = args["asset_id"] as? String else { throw MCPToolError("asset_id is needed (see list_media).") }
        guard let a = p.assets.first(where: { $0.id.uuidString == s.uppercased() || $0.name == s }) else {
            throw MCPToolError("No library item with id \(s). list_media has them.")
        }
        return a
    }

    private static func sourceAudioID(_ value: Any) throws -> Int32 {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let id = Int32(exactly: number.doubleValue) else {
            throw MCPToolError("Each source audio track id must be an integer from list_media.")
        }
        return id
    }

    private static func sourceAudioEdit(_ args: [String: Any], video: Clip, project: Project, media: MediaStore) throws -> SourceAudioEdit {
        guard video.kind == .video, let assetID = video.assetID, let runtime = media.runtimes[assetID] else {
            throw MCPToolError("Choose a video available in the library.")
        }
        guard let values = args["source_audio_track_ids"] as? [NSNumber] else {
            throw MCPToolError("Give source_audio_track_ids as a list of integer ids from list_media.")
        }
        let ids = try values.map(sourceAudioID)
        do {
            return try SourceAudioEdit(project: project, video: video, available: runtime.audioSources.map(\.id),
                                       file: media.stamps[assetID], selecting: ids)
        } catch {
            throw MCPToolError(error.localizedDescription)
        }
    }

    private static func clipArg(_ args: [String: Any], _ p: Project) throws -> Clip {
        guard let s = args["clip_id"] as? String else { throw MCPToolError("clip_id is needed (see get_project).") }
        guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s). get_project has them.") }
        guard !p.isLocked(c.trackID) else { throw MCPToolError("That clip is on a locked track.") }
        return c
    }

    private static func linkedGroup(_ c: Clip, _ p: Project) throws -> Set<UUID> {
        let ids = p.unlockedGroups([c.id])
        guard !ids.isEmpty else { throw MCPToolError("Unlock every linked track first.") }
        return ids
    }

    private static var timingConflict: MCPToolError {
        MCPToolError("That edit would separate or overwrite linked recordings. Include and unlock every linked track and leave enough space.")
    }

    private static func checkedTimingChange(_ id: UUID?, _ label: String, in project: Project,
                                            _ change: @escaping (inout Project) -> Bool) throws -> MagicEdit {
        guard let edit = MagicEdit.replayableTimingChange(id, label, in: project, change) else { throw timingConflict }
        return edit
    }

    private static func trackArg(_ name: String, _ p: Project, kind: TrackKind) throws -> UUID {
        let n = name.uppercased().trimmingCharacters(in: .whitespaces)
        let prefix = kind == .video ? "V" : "A"
        guard n.hasPrefix(prefix), let i = Int(n.dropFirst()), i >= 1 else {
            throw MCPToolError("\(name) isn't a \(kind == .video ? "video track (V1, V2…)" : "audio track (A1, A2…)").")
        }
        let tracks = p.tracks(kind)
        guard i <= tracks.count else { throw MCPToolError("There's no \(n); there are \(tracks.count). add_track adds one.") }
        guard !tracks[i - 1].locked else { throw MCPToolError("\(n) is locked.") }
        return tracks[i - 1].id
    }

    // MARK: JSON

    /// Three decimal places, written as such ("5.417", not "5.4169999999999998").
    private static func round3(_ v: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.3f", v)) }

    static func trackName(_ id: UUID, _ p: Project) -> String {
        if let i = p.trackIndex(id, kind: .video) { return "V\(i + 1)" }
        if let i = p.trackIndex(id, kind: .audio) { return "A\(i + 1)" }
        return "?"
    }

    /// A transcript in file seconds: sentences, the pauses between talking (and before and after it), and
    /// words if asked for.
    private static func transcriptJSON(_ t: Transcript, asset a: MediaAsset, words: Bool) -> [String: Any] {
        var d: [String: Any] = ["asset_id": a.id.uuidString, "name": a.name, "duration": round3(a.duration)]
        guard !t.isEmpty else {
            d["status"] = "no_speech"
            d["note"] = "Nobody talks in it (or only music or noise)."
            return d
        }
        d["status"] = "ready"
        d["language"] = t.language
        d["times"] = "Seconds in the file. A clip plays the file from its source_start."
        d["sentences"] = t.sentences().map { ["start": round3($0.start), "end": round3($0.end), "text": $0.text] }
        // Silence of half a second or more, which is where cuts can go (filler like "um" isn't written
        // out, so it shows as a pause).
        let talk = t.speech()
        var pauses: [[String: Any]] = []
        var at = 0.0
        for s in talk {
            if s.start - at >= 0.5 { pauses.append(["start": round3(at), "end": round3(s.start)]) }
            at = s.end
        }
        if a.duration - at >= 0.5 { pauses.append(["start": round3(at), "end": round3(a.duration)]) }
        d["pauses"] = pauses
        if words { d["words"] = t.words.map { [round3($0.start), round3($0.end), $0.text] as [Any] } }
        return d
    }

    private static func assetJSON(_ a: MediaAsset) -> [String: Any] {
        var d: [String: Any] = ["id": a.id.uuidString, "name": a.name, "kind": a.kind.rawValue, "path": a.path]
        if a.kind != .image { d["duration"] = round3(a.duration) }
        if a.kind != .audio { d["width"] = a.width; d["height"] = a.height }
        if a.kind == .video { d["fps"] = round3(a.fps); d["has_audio"] = a.hasAudio }
        return d
    }

    /// A library item with whether people talk in it (once it's been heard), for list_media.
    @MainActor private static func assetJSON(_ a: MediaAsset, media: MediaStore, common: Set<String> = []) -> [String: Any] {
        var d = assetJSON(a)
        if a.kind == .video, let sources = media.runtimes[a.id]?.audioSources {
            d["source_audio_tracks"] = sources.map { source -> [String: Any] in
                var track: [String: Any] = ["id": source.id, "default": source.id == sources.first?.id,
                                            "channels": source.channels, "sample_rate": source.rate,
                                            "start": round3(source.start), "duration": round3(source.range.end.seconds - source.start)]
                track["name"] = source.name
                track["language"] = source.language
                return track
            }
        } else if a.kind == .video, a.hasAudio {
            d[media.opening.contains(a.id) ? "source_audio_loading" : "source_audio_missing"] = true
        }
        if let s = media.sceneTags(a.id) {
            let shows = s.top(20).filter { !common.contains($0) }.prefix(8)
            if !shows.isEmpty { d["shows"] = Array(shows) }
        }
        if let n = MediaNotes.note(for: a.path) { d["notes"] = n.text }
        if let t = media.transcript(a.id) {
            d["speech"] = !t.isEmpty
            if !t.isEmpty { d["says"] = String(t.text.prefix(120)) + (t.text.count > 120 ? "…" : "") }
        }
        return d
    }

    private static func clipsJSON(_ ids: [UUID], _ p: Project) -> [[String: Any]] {
        ids.compactMap { p.clip($0) }.map { clipJSON($0, p) }
    }

    private static func clipJSON(_ c: Clip, _ p: Project, media: MediaStore? = nil) -> [String: Any] {
        var d: [String: Any] = ["id": c.id.uuidString, "name": p.name(of: c), "kind": c.kind.rawValue, "track": trackName(c.trackID, p),
                                "start": round3(c.start), "end": round3(c.end), "duration": round3(c.duration)]
        if c.kind.usesSource { d["source_start"] = round3(c.sourceStart); d["asset_id"] = c.assetID?.uuidString ?? "" }
        if c.speed != 1 { d["speed"] = c.speed }
        if c.isRamped, let r = c.ramp {
            // Speed ramp, in seconds of the file (as set_speed_ramp takes them): `speed` from `from` to `to`,
            // easing from `start_speed` before and to `end_speed` after.
            d["speed_ramp"] = ["from": r.inTo, "to": r.outFrom, "ease_in": r.inTo - r.inFrom, "ease_out": r.outTo - r.outFrom,
                               "start_speed": r.startSpeed, "end_speed": r.endSpeed]
        }
        if c.isReversed { d["reversed"] = true }
        if c.isFreeze { d["freeze_frame"] = true }
        if let link = c.linkID {
            let others = p.clips.filter { $0.linkID == link && $0.id != c.id }
            d["linked_to"] = others.first?.id.uuidString
            if others.count > 1 { d["linked_clip_ids"] = others.map(\.id.uuidString) }
        }
        if c.kind == .audio, let id = c.assetID, p.asset(id)?.kind == .video {
            let runtime = media?.runtimes[id]
            d["source_audio_track_id"] = c.sourceAudioTrackID ?? runtime?.audioSources.first?.id
            if c.sourceAudioTrackID == nil { d["uses_default_audio"] = true }
            if let media, media.audioSource(for: c) == nil {
                d[media.opening.contains(id) ? "source_audio_loading" : "source_audio_missing"] = true
            }
        }
        if c.kind == .audio || c.gainDB != 0 { d["gain_db"] = round3(c.gainDB) }
        if c.fadeIn > 0 { d["fade_in"] = round3(c.fadeIn) }
        if c.fadeOut > 0 { d["fade_out"] = round3(c.fadeOut) }
        if let t = c.transitionIn { d["transition_in"] = ["kind": t.kind.rawValue, "duration": t.duration] }
        if c.kind == .text {
            d["text"] = c.text.string
            var style: [String: Any] = ["font": c.text.fontName.isEmpty ? "System" : c.text.fontName, "size": round3(c.text.size), "bold": c.text.bold,
                                        "color": hex(c.text.color), "x": round3(c.text.x), "y": round3(c.text.y)]
            if let t = c.text.tracking { style["tracking"] = round3(t) }
            if let s = c.text.shadow {
                style["shadow"] = ["on": s.on, "color": hex(s.color), "opacity": round3(s.opacity), "blur": round3(s.blur),
                                   "distance": round3(s.distance), "angle": round3(s.angle ?? 180)] as [String: Any]
            }
            d["style"] = style
        }
        if c.kind == .solid { d["color"] = hex(c.color) }
        if let tf = c.transform, !tf.isIdentity {
            var t: [String: Any] = ["scale": round3(tf.scale), "x": round3(tf.x), "y": round3(tf.y)]
            // An animated zoom: seconds into the clip that it moves in and out.
            if let z = tf.zoom {
                var zd: [String: Any] = ["mode": z.mode == .zoomIn ? "in" : z.mode == .zoomOut ? "out" : "in_out", "smooth": z.smooth]
                if let from = z.from { zd["from"] = round3(from) }
                if z.mode != .zoomOut { zd["in"] = [round3(z.p1), round3(z.p2)] }
                if z.mode != .zoomIn { zd["out"] = [round3(z.p3), round3(z.p4)] }
                t["zoom"] = zd
            }
            if let xm = tf.xMove {
                var xd: [String: Any] = ["mode": xm.mode == .zoomIn ? "in" : xm.mode == .zoomOut ? "out" : "in_out", "from": round3(xm.from), "smooth": xm.smooth]
                if xm.mode != .zoomOut { xd["in"] = [round3(xm.p1), round3(xm.p2)] }
                if xm.mode != .zoomIn { xd["out"] = [round3(xm.p3), round3(xm.p4)] }
                t["x_move"] = xd
            }
            if let ym = tf.yMove {
                var yd: [String: Any] = ["mode": ym.mode == .zoomIn ? "in" : ym.mode == .zoomOut ? "out" : "in_out", "from": round3(ym.from), "smooth": ym.smooth]
                if ym.mode != .zoomOut { yd["in"] = [round3(ym.p1), round3(ym.p2)] }
                if ym.mode != .zoomIn { yd["out"] = [round3(ym.p3), round3(ym.p4)] }
                t["y_move"] = yd
            }
            d["transform"] = t
        }
        // Added effects (an "on": false one is kept but not drawn).
        if let m = c.mask {
            d["mask"] = ["on": m.on, "x": round3(m.x), "y": round3(m.y), "width": round3(m.width), "height": round3(m.height),
                         "feather": round3(m.feather), "corners": round3(m.corners),
                         "shadow": round3(m.shadow ?? 0)] as [String: Any]
        }
        if let hs = c.hueSaturation {
            var ranges: [String: Any] = [:]
            for (r, v) in hs.shifts where !v.isZero { ranges[r.rawValue] = ["hue": v.hue, "saturation": v.saturation, "lightness": v.lightness] }
            d["hue_saturation"] = ["on": hs.on, "ranges": ranges] as [String: Any]
        }
        if let lv = c.levels { d["levels"] = ["on": lv.on, "black": lv.black, "white": lv.white, "midtones": (lv.midPoint * 10).rounded() / 10] as [String: Any] }
        if let e = c.voiceIsolation { d["voice_isolation"] = ["on": e.on, "amount": e.amount] as [String: Any] }
        if let e = c.eq {
            d["equalizer"] = ["on": e.on, "preset": e.preset.map(\.key) ?? "custom", "bass": e.bass, "mid": e.mid, "treble": e.treble,
                              "low_cut": e.cutRumble] as [String: Any]
        }
        if let b = c.blend { d["blend"] = ["on": b.on, "mode": b.mode.key, "opacity": round3(b.opacity)] as [String: Any] }
        if let g = c.grain { d["grain"] = ["on": g.on, "amount": round3(g.amount), "size": round3(g.size), "roughness": round3(g.roughness), "chroma": round3(g.colour)] as [String: Any] }
        if let k = c.greenScreen {
            d["green_screen"] = ["on": k.on, "screen": k.blue ? "blue" : "green", "threshold": round3(k.threshold), "feather": round3(k.feather)] as [String: Any]
        }
        if let s = c.dropShadow {
            d["drop_shadow"] = ["on": s.on, "color": hex(s.color), "opacity": round3(s.opacity), "blur": round3(s.blur), "distance": round3(s.distance),
                               "angle": round3(s.angle ?? 180)] as [String: Any]
        }
        if let g = c.grade {
            var gd: [String: Any] = [:]
            if let look = g.look { gd["look"] = g.lookLabel; if look != g.lookLabel { gd["look_file"] = look } }
            if g.lookIntensity != 1 { gd["look_intensity"] = g.lookIntensity }
            if g.hasCubeLook, g.lookIsLog == true { gd["look_expects"] = "log" }
            if g.off { gd["enabled"] = false }
            for (k, v) in [("exposure", g.exposure), ("contrast", g.contrast), ("saturation", g.saturation), ("temperature", g.temperature), ("tint", g.tint),
                           ("shadows_level", g.shadowsLevel), ("midtones_level", g.midtonesLevel), ("highlights_level", g.highlightsLevel)] where v != 0 {
                gd[k] = round3(v)
            }
            d["grade"] = gd
        }
        return d
    }

    /// A new empty track with a known id, so the same edit makes the same track when it's played back.
    private static func addTrackEdit(_ kind: TrackKind, id: UUID) -> MagicEdit {
        .change(nil, kind == .video ? "Add video track" : "Add audio track") { proj in
            var t = Track(kind: kind)
            t.id = id
            if kind == .video { proj.videoTracks.append(t) } else { proj.audioTracks.append(t) }
        }
    }

    private static func projectJSON(_ p: Project, media: MediaStore, title: String, playhead: Double) -> [String: Any] {
        func labelled(_ d: [String: Any], _ t: Track) -> [String: Any] {
            guard let label = t.name, !label.isEmpty else { return d }
            return d.merging(["label": label]) { $1 }
        }
        let tracks = p.videoTracks.enumerated().reversed().map { i, t in
            labelled(["name": "V\(i + 1)", "kind": "video", "hidden": t.hidden, "locked": t.locked], t)
        } + p.audioTracks.enumerated().map { i, t in
            labelled(["name": "A\(i + 1)", "kind": "audio", "muted": t.muted, "solo": t.solo, "locked": t.locked, "gain_db": t.gainDB], t)
        }
        let clips = p.clips.sorted {
            (trackName($0.trackID, p), $0.start) < (trackName($1.trackID, p), $1.start)
        }.map { clipJSON($0, p, media: media) }
        return [
            "name": title,
            "sequence": ["width": p.width, "height": p.height, "fps": p.fps, "hdr": p.isHDR, "duration": round3(p.duration)],
            "playhead": round3(playhead),
            "tracks": tracks,
            "clips": clips,
            "markers": p.markerList.map { ["id": $0.id.uuidString, "time": round3($0.time), "name": $0.name, "color": $0.tint.rawValue] },
            "in_out": p.playRange.map { ["in": round3($0.start), "out": round3($0.end)] } ?? NSNull(),
            "captions": p.captions.map { c in
                var d = captionStyleJSON(c.style)
                d["hidden"] = c.hidden
                d["clip_ids"] = p.captionedClips.map(\.id.uuidString)
                return d
            } ?? NSNull(),
        ]
    }

    /// The caption track and its captions, as set_captions returns them.
    @MainActor private static func captionsJSON(_ p: Project, _ model: EditorModel) -> Any {
        guard let track = p.captions else { return NSNull() }
        let blocks = CaptionLayout.blocks(p) { model.media.transcript($0) }
        var out = captionStyleJSON(track.style)
        out["hidden"] = track.hidden
        out["clip_ids"] = p.captionedClips.map(\.id.uuidString)
        out["count"] = blocks.count
        out["captions"] = blocks.prefix(60).map { ["start": round3($0.start), "end": round3($0.end), "text": $0.text] }
        return out
    }

    /// The look all captions share: what's always given, and the rest when it's set.
    private static func captionStyleJSON(_ s: CaptionStyle) -> [String: Any] {
        var d: [String: Any] = ["size": s.size, "position": s.y, "highlight": s.highlight, "color": hex(s.textColor),
                                "highlight_color": hex(s.highlightColor), "outline": s.outline, "outline_color": hex(s.outlineColor)]
        if let v = s.fontName, !v.isEmpty { d["font"] = v }
        if s.bold == false { d["bold"] = false }
        if let v = s.tracking { d["tracking"] = round3(v) }
        if let sh = s.shadow {
            d["shadow"] = ["on": sh.on, "color": hex(sh.color), "opacity": round3(sh.opacity), "blur": round3(sh.blur),
                           "distance": round3(sh.distance), "angle": round3(sh.angle ?? 180)] as [String: Any]
        }
        if s.alignment != .center { d["align"] = s.alignment.rawValue }
        if let v = s.x { d["x"] = round3(v) }
        if s.reveals { d["reveal"] = true }
        return d
    }

    /// set_captions' settings for the look all captions share, as one change to it.
    private static func captionStyleChange(_ args: [String: Any]) throws -> (inout CaptionStyle) -> Void {
        var steps: [(inout CaptionStyle) -> Void] = []
        if let v = double(args["size"]) { steps.append { $0.size = v.clamped(to: CaptionStyle.sizeRange) } }
        if let v = double(args["position"]) { steps.append { $0.y = v.clamped(to: 0.1...0.95) } }
        if let v = args["highlight"] as? Bool { steps.append { $0.highlight = v } }
        if let v = (args["font"] as? String)?.trimmingCharacters(in: .whitespaces) {
            if !v.isEmpty, v.lowercased() != "system", !NSFontManager.shared.availableFontFamilies.contains(where: { $0.caseInsensitiveCompare(v) == .orderedSame }) {
                throw MCPToolError("There's no font family called \(v) on this Mac.")
            }
            let family = NSFontManager.shared.availableFontFamilies.first { $0.caseInsensitiveCompare(v) == .orderedSame }
            steps.append { $0.fontName = family }
        }
        if let v = args["bold"] as? Bool { steps.append { $0.bold = v ? nil : false } }
        if let v = double(args["tracking"]) { steps.append { $0.tracking = v == 0 ? nil : v.clamped(to: CaptionStyle.trackingRange) } }
        if let c = try colorArg(args["color"]) { steps.append { $0.textColor = c } }
        if let c = try colorArg(args["highlight_color"]) { steps.append { $0.highlightColor = c } }
        if let v = args["outline"] as? Bool { steps.append { $0.outline = v } }
        if let c = try colorArg(args["outline_color"]) { steps.append { $0.outlineColor = c } }
        let color = try colorArg(args["shadow_color"]), opacity = double(args["shadow_opacity"]), blur = double(args["shadow_blur"])
        let distance = double(args["shadow_distance"]), angle = double(args["shadow_angle"]), on = args["shadow"] as? Bool
        if on != nil || color != nil || opacity != nil || blur != nil || distance != nil || angle != nil {
            steps.append { s in
                var sh = s.shadow ?? TextShadow()
                sh.on = on ?? true
                if let color { sh.color = color }
                if let opacity { sh.opacity = opacity.clamped(to: 0...1) }
                if let blur { sh.blur = blur.clamped(to: 0...60) }
                if let distance { sh.distance = distance.clamped(to: 0...60) }
                if let angle { sh.angle = angle == 180 ? nil : angle.truncatingRemainder(dividingBy: 360) }
                s.shadow = sh
            }
        }
        if let v = args["align"] as? String {
            guard let a = CaptionAlign(rawValue: v) else { throw MCPToolError("align is left, center or right.") }
            steps.append { $0.align = a == .center ? nil : a }
        }
        if let v = double(args["x"]) { steps.append { $0.x = v == CaptionStyle.restingAcross($0.alignment) ? nil : v.clamped(to: 0...1) } }
        if let v = args["reveal"] as? Bool { steps.append { $0.reveal = v ? true : nil } }
        return { s in for step in steps { step(&s) } }
    }
}

// MARK: - Delivering, finding, marking, framing, and the rest

extension MCPTools {
    static var moreDefinitions: [[String: Any]] {
        [
            tool("export", "Export", "Exports the cut to a file, in the background (export_status says how it's going, or set wait). Saved in the folder the person last exported to (else beside the project, else Movies); never over an existing file. Not available while making a Magic edit.",
                 ["name": str("File name, without extension (default: the project's)."),
                  "format": ["type": "string", "enum": ["video", "audio"], "description": "An MP4, or a WAV of the sound (default video)."],
                  "shape": ["type": "string", "enum": ["original", "vertical", "square", "portrait"], "description": "original is the sequence's own shape; vertical 9:16, square 1:1 and portrait 4:5 crop it."],
                  "height": ["type": "integer", "description": "Output height in pixels (for vertical, square and portrait: the short side), e.g. 720, 1080, 2160. Default: the sequence's."],
                  "codec": ["type": "string", "enum": ["h264", "hevc"]], "quality": ["type": "string", "enum": ["high", "web"]],
                  "include_audio": ["type": "boolean", "description": "Default true."],
                  "loudness": num("Target loudness in LUFS: -14 for YouTube and social, -16 for podcasts, -23 for broadcast. Peaks are limited to −1 dBTP, as Premiere does; the result says the loudness reached. Leave out to keep the levels."),
                  "range_only": ["type": "boolean", "description": "Just the in/out range (see set_in_out)."],
                  "reframe_x": num("For a crop: which part to keep, 0 (left) to 1 (right). Default 0.5."),
                  "reframe_y": num("For a crop: 0 (top) to 1 (bottom). Default 0.5."),
                  "wait": ["type": "boolean", "description": "Wait until it's done (up to about 4 minutes) instead of returning straight away."]]),
            tool("export_status", "Export status", "Exports started from Editroom (by anyone): their files and whether they're waiting, running, done or failed.", readOnly: true),
            tool("search_media", "Search media", "Finds library items by what they show (people, places, things: \"beach\", \"dog\", \"car at night\") and/or what's said in them, with the times in each file. Much quicker than looking at or transcribing each one. Seen and heard on this Mac in the background after import, so a new file may not be searchable yet.",
                 ["shows": str("Words for what's in the shot; every word has to match."), "said": str("Words someone says, in order.")], readOnly: true),
            tool("set_marker", "Set marker", "Adds a marker on the timeline, or changes one (give marker_id, from get_project). Use markers when asked to mark moments (beats, highlights, places to cut).",
                 ["marker_id": str("To change an existing marker."), "time": num("Timeline seconds (needed for a new marker)."), "name": str("What to call it."),
                  "color": ["type": "string", "enum": Marker.Tint.allCases.map(\.rawValue)]]),
            tool("delete_markers", "Delete markers", "Removes markers.", ["marker_ids": ["type": "array", "items": ["type": "string"]], "all": ["type": "boolean", "description": "Remove every marker."]]),
            tool("set_in_out", "Set in and out", "The in/out range: what Loop plays and what export can be limited to (range_only).",
                 ["in": num("Timeline seconds."), "out": num("Timeline seconds."), "clear": ["type": "boolean", "description": "Remove the range."]]),
            tool("set_effects", "Hue/saturation, levels, grain, blend mode, mask, green screen and voice isolation",
                 "Effects on a video, photo or solid, and Voice Isolation and the equalizer on sound. voice_isolation (a sound clip, or a video's linked sound): as Final Cut's, keeps the voice and takes out everything else (noise, room, music); amount (0...100, default 100: all of it out); it's made in the background the first time. equalizer (a sound clip, or a video's linked sound): a preset (clearer_voice; background_music for music under talking; fuller; crisper; phone_call; flat), then bass, mid and treble in dB (-12...12) and low_cut (takes out hum, wind and traffic rumble) to adjust it. hue_saturation (video and photos): Photoshop's Hue/Saturation, for all colors (range master) or one range of them. levels (video and photos): black and white points, 0...255. mask: a rectangle on the clip's picture (before set_transform moves and scales it, so it goes with it), corners 100 for fully round (a circle when square), a shadow under it; a rounded mask with a shadow plus a smaller scale makes a picture-in-picture. green_screen: takes the green (or blue) screen out of the picture, showing what's on the tracks below. Give an object to add or change one (leave out what shouldn't change); {\"remove\": true} takes it off.",
                 ["clip_id": str("A video, photo or solid clip's id."),
                  "hue_saturation": ["type": "object", "description": "remove (true takes it off), on (boolean), range (master, reds, yellows, greens, cyans, blues or magentas; default master), hue (degrees, -180...180), saturation (-100...100), lightness (-100...100). Each range keeps its own values."],
                  "levels": ["type": "object", "description": "remove (true takes it off), on (boolean), black (0...254: this and darker becomes black), white (1...255: this and brighter becomes white), midtones (on the same 0...255 scale, between black and white: halfway leaves the midtones, nearer black brightens them, nearer white darkens them; it keeps them in proportion if black or white move after). Give black and white first when changing them too."],
                  "mask": ["type": "object", "description": "remove (true takes it off), on (boolean), x and y (its centre, 0...1 from the top left of the frame), width and height (0...1 of the frame), corners (0...100, 100 fully round), feather (soft edge, points for a 1080-pixel-tall frame, 0...200), shadow (0...100, a soft shadow under it; 0 none)."],
                  "blend": ["type": "object", "description": "How the picture combines with the tracks under it, as a Photoshop layer (video, photos and solids): remove (true takes it off), on (boolean), mode (normal, darken, multiply, color_burn, linear_burn, lighten, screen, color_dodge, add, overlay, soft_light, hard_light, difference, exclusion, hue, saturation, color, luminosity; default screen: for light leaks, flares or dust shot on black use screen or add; for grain or texture plates, overlay or soft_light; to darken with a texture, multiply), opacity (0...100, default 100). The clip goes on a track above what it blends with."],
                  "grain": ["type": "object", "description": "Film grain, as in Photoshop or Lightroom, changing every frame (video, photos and solids): remove (true takes it off), on (boolean), amount (0...100, how strong; default 45, fine cinematic grain; 20 to 30 is subtle, 70 and up heavy), size (0...100, how big the grains are; default 30), roughness (0...100, 0 even as fine film grain, 100 uneven with bigger clumps; default 10), chroma (0...100, how much colour is in it, as colour film's dye clouds; 0 is black-and-white film's grain; default 10)."],
                  "green_screen": ["type": "object", "description": "remove (true takes it off), on (boolean), screen (green or blue), threshold (0...100, how much goes; default 40), feather (0...100, how soft the edge; default 10)."],
                  "voice_isolation": ["type": "object", "description": "remove (true takes it off), on (boolean), amount (0...100: how much of everything but the voice is taken out; default 100)."],
                  "equalizer": ["type": "object", "description": "remove (true takes it off), on (boolean), preset (clearer_voice, background_music, fuller, crisper, phone_call, flat; applied first), bass, mid, treble (dB, -12...12), low_cut (boolean)."]],
                 required: ["clip_id"]),
            tool("set_transform", "Position, scale and zoom", "Moves and scales a video, photo or solid in the frame, for reframing (keeping a subject in a vertical crop, a picture-in-picture). With zoom, it animates over the clip between the full frame and this scale and framing: pushing in on a moment, or following the action in a screen recording. A title's place is set with set_title_style.",
                 ["clip_id": str("A clip's id."), "scale": num("1 fits the frame; 2 is twice as big (0.05...10). With zoom, how far in it goes (default 2)."),
                  "x": num("Offset of its centre across, as a fraction of the frame's width (0 is centred, 0.5 is the right edge)."),
                  "y": num("Offset down, as a fraction of the frame's height (0 is centred, positive is lower)."),
                  "focus_x": num("Instead of x: the point to frame, across the picture (0 left edge, 0.5 centre, 1 right edge). Scaled up, the picture is placed so that point is centred, as near as its edges allow."),
                  "focus_y": num("Instead of y: the point to frame, down the picture (0 top, 0.5 centre, 1 bottom)."),
                  "zoom": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate: in (zoom_from/full frame to this framing), in_out (in, hold, back out at the end), out (from this framing back to zoom_from/full frame), or off (stay at this framing)."],
                  "zoom_from": num("Starting scale when animating zoom (default 1.0, full frame)."),
                  "zoom_seconds": num("How long each move takes (default a quarter of the clip, 0.5 to 2 seconds)."),
                  "zoom_start": num("Seconds into the clip when the move starts: for in and in_out, when it starts moving in (default 0); for out, when it starts moving out (default so it ends with the clip)."),
                  "zoom_smooth": ["type": "boolean", "description": "Eased in and out (the default), or false for an even pace."],
                  "x_move": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate X (pan): in (x_from to x), in_out (move and back), out (x back to x_from), or off."],
                  "x_from": num("Starting X offset when animating X (same units as x; default 0). Passing x_from without x_move enables a full-clip linear/eased pan."),
                  "from_focus_x": num("Instead of x_from: starting focus point across the picture (0 left, 0.5 centre, 1 right)."),
                  "x_seconds": num("Duration of the X move in seconds (defaults to the full clip when x_from is given, or a quarter of the clip)."),
                  "x_start": num("Seconds into the clip when the X move starts."),
                  "x_smooth": ["type": "boolean", "description": "Eased X move (default true), or false for constant-speed linear pan."],
                  "y_move": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate Y (tilt): in (y_from to y), in_out (move and back), out (y back to y_from), or off."],
                  "y_from": num("Starting Y offset when animating Y (same units as y; default 0). Passing y_from without y_move enables a full-clip pan/tilt."),
                  "from_focus_y": num("Instead of y_from: starting focus point down the picture (0 top, 0.5 centre, 1 bottom)."),
                  "y_seconds": num("Duration of the Y move in seconds."),
                  "y_start": num("Seconds into the clip when the Y move starts."),
                  "y_smooth": ["type": "boolean", "description": "Eased Y move (default true), or false for constant-speed linear motion."],
                  "reset": ["type": "boolean", "description": "Back to fitted and centred, with no zoom or position animation."]],
                 required: ["clip_id"]),
            tool("set_title_style", "Title style", "A title's words and look, or several titles' at once (one undo step). Leave out what shouldn't change.",
                 ["clip_id": str("A title clip's id."), "clip_ids": ["type": "array", "items": ["type": "string"], "description": "Several title clips' ids, to style alike (instead of clip_id)."],
                  "text": str("The words (each title given gets them)."), "font": str("A font family installed on this Mac, or \"System\"."),
                  "size": num("Points, for a 1080-pixel-tall frame (12...600; default 110)."), "bold": ["type": "boolean"],
                  "color": str("Hex, like #FFFFFF."), "x": num("Its centre across, 0 (left) to 1 (right)."), "y": num("Its centre down, 0 (top) to 1 (bottom)."),
                  "outline": ["type": "boolean", "description": "An outline round the letters, on or off."],
                  "outline_color": str("Hex, like #000000 (turns the outline on)."),
                  "outline_width": num("Points, for a 1080-pixel-tall frame (1...40; default 6; turns the outline on)."),
                  "shadow": ["type": "boolean", "description": "A soft drop shadow, on or off (helps light text over bright footage)."],
                  "shadow_color": str("Hex (default #000000; turns the shadow on)."),
                  "shadow_opacity": num("0...1 (default 0.6; turns the shadow on)."),
                  "shadow_blur": num("Softness in points, for a 1080-pixel-tall frame (0...60; default 14; turns the shadow on)."),
                  "shadow_distance": num("How far it falls, in points for a 1080-pixel-tall frame (0...60; default 5; turns the shadow on)."),
                  "shadow_angle": num("Which way it falls, degrees clockwise from straight up: 90 right, 180 down (default 180; turns the shadow on)."),
                  "tracking": num("Space between letters, as a percentage of the size, on top of the font's kerning (-50...100; 0 is the font's own).")]),
            tool("freeze_frame", "Freeze frame", "Holds one frame of a video clip: the clip is cut there, the held frame goes in, and what follows on its tracks moves along to make room.",
                 ["clip_id": str("A video clip's id."), "at": num("Timeline time inside the clip (default: its middle)."), "seconds": num("How long to hold (default 2).")],
                 required: ["clip_id"]),
            tool("reverse_clip", "Reverse", "Plays a clip (and its linked sound) backwards; again plays it forwards.", ["clip_id": str("A clip's id.")], required: ["clip_id"]),
            tool("detach_audio", "Detach audio", "Unlinks a video from its sound, so each can be moved, trimmed or deleted on its own.", ["clip_id": str("The video's or its sound's id.")], required: ["clip_id"]),
            tool("duplicate_clip", "Duplicate clip", "Copies a clip and its linked clips to another time. Selected source recordings need free space. Other copies list any clips they overwrite.",
                 ["clip_id": str("A clip's id."), "start": num("Where the copy starts (default: straight after the clip).")], required: ["clip_id"]),
            tool("set_track", "Set track", "A track's label, switches and level.",
                 ["track": str("V1, V2… or A1, A2…"), "label": str("The track's label, shown in its header next to V1/A1 (empty clears it)."),
                  "hidden": ["type": "boolean", "description": "Video tracks."], "muted": ["type": "boolean", "description": "Audio tracks."],
                  "solo": ["type": "boolean", "description": "Audio tracks."], "locked": ["type": "boolean"], "gain_db": num("Audio tracks, -60...12.")],
                 required: ["track"]),
            tool("add_solid", "Add solid", "Adds a solid color (a background, a flash, a color card). What's underneath on that track is overwritten; the result lists any clips that were.",
                 ["color": str("Hex, like #000000 (default black)."), "start": num("Default 0."), "duration": num("Default 3."), "track": str("A video track (default: one that's free there).")]),
            tool("set_solid_color", "Solid color", "Changes a solid's color.", ["clip_id": str("A solid's id."), "color": str("Hex, like #1A1A1A.")], required: ["clip_id", "color"]),
        ]
    }

    static func hex(_ c: RGBA) -> String {
        String(format: "#%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    private static func colorArg(_ v: Any?) throws -> RGBA? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces) else { return nil }
        let h = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard h.count == 6, let n = UInt32(h, radix: 16) else { throw MCPToolError("Colors are hex, like #FF4A1C.") }
        return RGBA(r: Double(n >> 16 & 255) / 255, g: Double(n >> 8 & 255) / 255, b: Double(n & 255) / 255, a: 1)
    }

    private static func double(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }

    /// The tools above; nil for a name that isn't one of them.
    static func callMore(_ name: String, _ args: [String: Any], model: EditorModel, who: String, draft: MCPDraft?) async throws -> [[String: Any]]? {
        func now() -> Project { draft?.project ?? model.project }
        func text(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }
        func json(_ v: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return text(String(data: d, encoding: .utf8) ?? "{}")
        }
        let p = now()

        switch name {
        case "export":
            if draft != nil { throw MCPToolError("export isn't available while making a Magic edit; the person can export it when it's done.") }
            model.commitLive()
            let q = model.project
            guard !q.clips.isEmpty else { throw MCPToolError("The timeline is empty.") }
            var s = ExportSettings()
            if (args["format"] as? String) == "audio" { s.format = .wav }
            if let shape = args["shape"] as? String {
                guard let v = ExportSettings.Shape(rawValue: shape) else { throw MCPToolError("shape is original, vertical, square or portrait.") }
                s.shape = v
            }
            if let h = args["height"] as? Int {
                guard (144...4320).contains(h) else { throw MCPToolError("height is 144…4320.") }
                s.height = h
            }
            if (args["codec"] as? String) == "hevc" { s.codec = .hevc }
            if (args["quality"] as? String) == "web" { s.quality = .web }
            if let a = args["include_audio"] as? Bool { s.includeAudio = a }
            if let l = double(args["loudness"]) {
                guard (-40...(-5)).contains(l) else { throw MCPToolError("loudness is a LUFS target, -40…-5 (like -14).") }
                s.loudness = l
            }
            if args["range_only"] as? Bool == true {
                guard q.playRange != nil else { throw MCPToolError("There's no in/out range; set_in_out sets one.") }
                s.rangeOnly = true
            }
            s.reframe = CGPoint(x: (double(args["reframe_x"]) ?? 0.5).clamped(to: 0...1), y: (double(args["reframe_y"]) ?? 0.5).clamped(to: 0...1))
            if s.format == .wav, !q.clips.contains(where: { $0.kind == .audio }) { throw MCPToolError("There's no sound on the timeline.") }
            // Where the person last exported to, else beside the project, else Movies.
            let fm = FileManager.default
            var isDir: ObjCBool = false
            let folder: URL = {
                if let d = q.exportDir, fm.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue { return URL(fileURLWithPath: d) }
                if let f = model.fileURL?.deletingLastPathComponent() { return f }
                return fm.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            }()
            var base = ((args["name"] as? String) ?? q.exportName ?? model.title).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            if base.isEmpty { base = model.title }
            var url = folder.appendingPathComponent(base + "." + s.fileExtension)
            var n = 2
            while fm.fileExists(atPath: url.path) || model.exports.items.contains(where: { $0.url == url }) {
                url = folder.appendingPathComponent("\(base) \(n).\(s.fileExtension)")
                n += 1
            }
            model.exports.add(project: q, media: model.media, settings: s, url: url)
            let size = s.renderSize(for: s.output(q))
            var out: [String: Any] = ["file": url.path, "size": s.format == .wav ? "audio" : "\(Int(size.width))×\(Int(size.height))",
                                      "status": "started"]
            if args["wait"] as? Bool == true {
                let started = Date()
                while Date().timeIntervalSince(started) < 240 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let item = model.exports.items.first(where: { $0.url == url }) else { break }
                    switch item.status {
                    case .done:
                        out["status"] = "done"
                        if let r = item.reached { out.merge(Self.loudnessJSON(r, target: item.settings.loudness)) { $1 } }
                        return json(out)
                    case .failed(let why): throw MCPToolError("The export failed: \(why)")
                    case .cancelled: out["status"] = "cancelled"; return json(out)
                    default: continue
                    }
                }
                out["status"] = "still exporting; export_status says when it's done"
            }
            return json(out)

        case "export_status":
            let items = model.exports.items.map { item -> [String: Any] in
                let status: String = switch item.status {
                case .waiting: "waiting"
                case .running: "running"
                case .done: "done"
                case .failed(let why): "failed: \(why)"
                case .cancelled: "cancelled"
                }
                var d: [String: Any] = ["file": item.url.path, "status": status]
                if let r = item.reached { d.merge(Self.loudnessJSON(r, target: item.settings.loudness)) { $1 } }
                if item.status == .running { d["progress"] = NSDecimalNumber(string: String(format: "%.2f", model.exports.progress)) }
                return d
            }
            if items.isEmpty { return json(["exports": [Any](), "note": "Nothing exporting, and nothing finished recently."] as [String: Any]) }
            return json(["exports": items] as [String: Any])

        case "search_media":
            let shows = (args["shows"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            let said = (args["said"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !shows.isEmpty || !said.isEmpty else { throw MCPToolError("Give shows and/or said.") }
            let words = shows.split(separator: " ").map(String.init).filter { !["a", "an", "the", "of", "in", "on", "at", "with"].contains($0) }
            var found: [[String: Any]] = []
            var unseen = 0, unheard = 0
            for a in p.assets {
                var hit: [String: Any] = ["asset_id": a.id.uuidString, "name": a.name]
                if !words.isEmpty {
                    let tags = model.media.sceneTags(a.id)
                    if tags == nil, a.kind != .audio { unseen += 1 }
                    guard words.allSatisfy({ w in a.name.lowercased().contains(w) || tags?.shows(w) == true }) else { continue }
                    let matched = words.flatMap { tags?.matching($0) ?? [] }
                    if !matched.isEmpty {
                        hit["shows"] = matched.map { ["tag": $0.name, "times": $0.times.prefix(8).map { round3($0) }] as [String: Any] }
                    }
                }
                if !said.isEmpty {
                    guard a.kind != .image else { continue }
                    guard let t = model.media.transcript(a.id) else { unheard += 1; continue }
                    let places = t.occurrences(said)
                    guard !places.isEmpty else { continue }
                    hit["said"] = places.prefix(10).map { ["start": round3($0.start), "end": round3($0.end), "words": $0.context] as [String: Any] }
                }
                found.append(hit)
            }
            var out: [String: Any] = ["found": found, "times": "Seconds in each file, like source_start."]
            var notes: [String] = []
            if unseen > 0 { notes.append("\(unseen) item\(unseen == 1 ? " hasn't" : "s haven't") been looked through yet") }
            if unheard > 0 { notes.append("\(unheard) haven't been heard yet (get_transcript hears one now)") }
            if !notes.isEmpty { out["note"] = notes.joined(separator: "; ") + "." }
            return json(out)

        case "set_marker":
            let tint = try (args["color"] as? String).map { c -> Marker.Tint in
                guard let t = Marker.Tint(rawValue: c) else { throw MCPToolError("color is " + Marker.Tint.allCases.map(\.rawValue).joined(separator: ", ") + ".") }
                return t
            }
            let time = double(args["time"]).map { p.snapFrame(max(0, $0)) }
            let label = args["name"] as? String
            var id = UUID()
            if let s = args["marker_id"] as? String {
                guard let m = p.markerList.first(where: { $0.id.uuidString == s.uppercased() }) else { throw MCPToolError("No marker \(s); get_project lists them.") }
                id = m.id
                try await perform([.change(nil, "Marker") { q in
                    guard let i = q.markers?.firstIndex(where: { $0.id == m.id }) else { return }
                    if let time { q.markers![i].time = time }
                    if let label { q.markers![i].name = label }
                    if let tint { q.markers![i].tint = tint }
                }], model, who, draft)
            } else {
                guard let time else { throw MCPToolError("time is needed for a new marker.") }
                let m = Marker(id: id, time: time, name: label ?? "Marker \((p.markers?.count ?? 0) + 1)", tint: tint ?? .yellow)
                try await perform([.change(nil, "Marker") { q in q.markers = (q.markers ?? []) + [m] }], model, who, draft)
            }
            guard let m = now().markerList.first(where: { $0.id == id }) else { throw MCPToolError("The marker didn't stick.") }
            return json(["id": m.id.uuidString, "time": round3(m.time), "name": m.name, "color": m.tint.rawValue])

        case "delete_markers":
            let ids: Set<UUID> = args["all"] as? Bool == true ? Set(p.markerList.map(\.id))
                : Set(((args["marker_ids"] as? [String]) ?? []).compactMap { UUID(uuidString: $0) })
            guard !ids.isEmpty else { throw MCPToolError("Give marker_ids, or all: true.") }
            try await perform([.change(nil, "Markers") { q in
                q.markers?.removeAll { ids.contains($0.id) }
                if q.markers?.isEmpty == true { q.markers = nil }
            }], model, who, draft)
            return text("\(now().markerList.count) marker\(now().markerList.count == 1 ? "" : "s") left.")

        case "set_in_out":
            if args["clear"] as? Bool == true {
                try await perform([.change(nil, "Clear in/out") { q in q.inPoint = nil; q.outPoint = nil }], model, who, draft)
                return text("No in/out range.")
            }
            let i = double(args["in"]).map { p.snapFrame(max(0, $0)) }
            let o = double(args["out"]).map { p.snapFrame(max(0, $0)) }
            guard i != nil || o != nil else { throw MCPToolError("Give in and/or out, or clear: true.") }
            if let i, let o, o <= i { throw MCPToolError("out has to be after in.") }
            try await perform([.change(nil, "In/out") { q in
                if let i { q.inPoint = i; if let out = q.outPoint, out <= i { q.outPoint = nil } }
                if let o { q.outPoint = o; if let inn = q.inPoint, inn >= o { q.inPoint = nil } }
            }], model, who, draft)
            let r = now().playRange
            return json(["in": r.map { round3($0.start) } ?? NSNull(), "out": r.map { round3($0.end) } ?? NSNull()])

        case "set_effects":
            let c = try clipArg(args, p)
            func removes(_ v: Any?) -> Bool { v as? Bool == false || (v as? [String: Any])?["remove"] as? Bool == true }
            func editableSounds(_ action: String) throws -> [Clip] {
                let sounds = c.kind == .audio ? [c] : p.clips.filter { $0.kind == .audio && $0.linkID != nil && $0.linkID == c.linkID }
                guard !sounds.isEmpty else { throw MCPToolError("\(p.name(of: c)) has no sound to \(action).") }
                guard !sounds.contains(where: { p.isLocked($0.trackID) }) else { throw MCPToolError("Unlock the linked sound first.") }
                return sounds
            }
            var enhanceEdits: [MagicEdit] = []
            if args["voice_isolation"] != nil {
                for snd in try editableSounds("enhance") {
                    var e: VoiceIsolation? = snd.voiceIsolation
                    if removes(args["voice_isolation"]) { e = nil } else if let o = args["voice_isolation"] as? [String: Any] {
                        var v = e ?? VoiceIsolation()
                        v.on = o["on"] as? Bool ?? true
                        if let x = double(o["amount"]) { v.amount = x.clamped(to: 0...100) }
                        e = v
                    }
                    let value = e
                    enhanceEdits.append(.change(snd.id, "Voice Isolation") { q in if let i = q.index(of: snd.id) { q.clips[i].voiceIsolation = value } })
                }
            }
            if args["equalizer"] != nil {
                let sounds = try editableSounds("equalize")
                let o = args["equalizer"] as? [String: Any] ?? [:]
                let preset = try (o["preset"] as? String).map { key in
                    guard key == "flat" || Equalizer.Preset.allCases.contains(where: { $0.key == key }) else {
                        throw MCPToolError("preset is one of flat, \(Equalizer.Preset.allCases.map(\.key).joined(separator: ", ")).")
                    }
                    return Equalizer.Preset.allCases.first { $0.key == key }?.equalizer ?? Equalizer()
                }
                for snd in sounds {
                    var e: Equalizer?
                    if !removes(args["equalizer"]) {
                        var v = preset ?? snd.eq ?? Equalizer()
                        v.on = o["on"] as? Bool ?? true
                        if let x = double(o["bass"]) { v.bass = x.clamped(to: Equalizer.dbRange) }
                        if let x = double(o["mid"]) { v.mid = x.clamped(to: Equalizer.dbRange) }
                        if let x = double(o["treble"]) { v.treble = x.clamped(to: Equalizer.dbRange) }
                        if let x = o["low_cut"] as? Bool { v.cutRumble = x }
                        e = v
                    }
                    let value = e
                    enhanceEdits.append(.change(snd.id, "Equalizer") { q in if let i = q.index(of: snd.id) { q.clips[i].eq = value } })
                }
            }
            if c.kind == .audio {
                guard !enhanceEdits.isEmpty else { throw MCPToolError("Sound takes voice_isolation and equalizer; the other effects are for pictures.") }
                try await perform(enhanceEdits, model, who, draft)
                return json(clipsJSON([c.id], now()))
            }
            guard c.isTransformable else { throw MCPToolError(c.kind == .text ? "Titles have their own outline and shadow: set_title_style." : "Sound has no picture.") }
            var mask = c.mask, key = c.greenScreen, shadow = c.dropShadow, grain = c.grain, blend = c.blend
            if removes(args["blend"]) { blend = nil } else if let o = args["blend"] as? [String: Any] {
                var b = blend ?? ClipBlend()
                b.on = o["on"] as? Bool ?? true
                if let name = o["mode"] as? String {
                    guard let m = BlendMode(key: name) else {
                        throw MCPToolError("No blend mode \(name). One of: \(BlendMode.allCases.map(\.key).joined(separator: ", ")).")
                    }
                    b.mode = m
                }
                if let v = double(o["opacity"]) { b.opacity = v.clamped(to: 0...100) }
                blend = b
            }
            if removes(args["grain"]) { grain = nil } else if let o = args["grain"] as? [String: Any] {
                var g = grain ?? FilmGrain()
                g.on = o["on"] as? Bool ?? true
                if let v = double(o["amount"]) { g.amount = v.clamped(to: 0...100) }
                if let v = double(o["size"]) { g.size = v.clamped(to: 0...100) }
                if let v = double(o["roughness"]) { g.roughness = v.clamped(to: 0...100) }
                if let v = double(o["chroma"]) { g.chroma = v.clamped(to: 0...100) }
                grain = g
            }
            if removes(args["mask"]) { mask = nil } else if let o = args["mask"] as? [String: Any] {
                var m = mask ?? ClipMask()
                m.on = o["on"] as? Bool ?? true
                if let v = double(o["x"]) { m.x = v.clamped(to: -1...2) }
                if let v = double(o["y"]) { m.y = v.clamped(to: -1...2) }
                if let v = double(o["width"]) { m.width = v.clamped(to: 0.02...2) }
                if let v = double(o["height"]) { m.height = v.clamped(to: 0.02...2) }
                if let v = double(o["feather"]) { m.feather = v.clamped(to: 0...200) }
                if let v = double(o["corners"]) { m.corners = v.clamped(to: 0...100) }
                if let v = double(o["shadow"]) { m.shadow = v.clamped(to: 0...100) }
                mask = m
            }
            if removes(args["green_screen"]) { key = nil } else if let o = args["green_screen"] as? [String: Any] {
                guard c.kind != .solid else { throw MCPToolError("A solid has no screen to take out.") }
                var k = key ?? ChromaKey()
                k.on = o["on"] as? Bool ?? true
                if let s = o["screen"] as? String { k.blue = s == "blue" }
                if let v = double(o["threshold"]) { k.threshold = v.clamped(to: 0...100) }
                if let v = double(o["feather"]) { k.feather = v.clamped(to: 0...100) }
                key = k
            }
            var hueSat = c.hueSaturation, levels = c.levels
            let footage = c.kind == .video || c.kind == .image
            if removes(args["hue_saturation"]) { hueSat = nil } else if let o = args["hue_saturation"] as? [String: Any] {
                guard footage else { throw MCPToolError("Hue/Saturation is for video and photos.") }
                var v = hueSat ?? HueSaturation()
                v.on = o["on"] as? Bool ?? true
                let range = (o["range"] as? String).flatMap { HueSaturation.Range(rawValue: $0.lowercased()) } ?? .master
                var sh = v.shift(range)
                if let x = double(o["hue"]) { sh.hue = x.clamped(to: -180...180) }
                if let x = double(o["saturation"]) { sh.saturation = x.clamped(to: -100...100) }
                if let x = double(o["lightness"]) { sh.lightness = x.clamped(to: -100...100) }
                v.shifts[range] = sh.isZero ? nil : sh
                hueSat = v
            }
            if removes(args["levels"]) { levels = nil } else if let o = args["levels"] as? [String: Any] {
                guard footage else { throw MCPToolError("Levels is for video and photos.") }
                var v = levels ?? LevelsAdjust()
                v.on = o["on"] as? Bool ?? true
                if let x = double(o["black"]) { v.black = x.clamped(to: 0...254) }
                if let x = double(o["white"]) { v.white = x.clamped(to: 1...255) }
                if let x = double(o["midtones"]) { v.midtones = v.midtones(at: x) }
                if v.white <= v.black { v.white = min(255, v.black + 1) }
                levels = v
            }
            let (m, k, s, hs, lv, gr, bl) = (mask, key, shadow, hueSat, levels, grain, blend)
            try await perform([.change(c.id, "Effects") { q in
                guard let i = q.index(of: c.id) else { return }
                q.clips[i].mask = m
                q.clips[i].greenScreen = k
                q.clips[i].dropShadow = s
                q.clips[i].hueSaturation = hs
                q.clips[i].levels = lv
                q.clips[i].grain = gr
                q.clips[i].blend = bl
            }] + enhanceEdits, model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_transform":
            let c = try clipArg(args, p)
            guard c.isTransformable else { throw MCPToolError(c.kind == .text ? "Titles are placed with set_title_style." : "Sound has no picture to move.") }
            var tf = args["reset"] as? Bool == true ? ClipTransform() : (c.transform ?? ClipTransform())
            if let s = double(args["scale"]) { tf.scale = s.clamped(to: ClipTransform.scaleRange) }
            if let x = double(args["x"]) { tf.x = x.clamped(to: -5...5) }
            if let y = double(args["y"]) { tf.y = y.clamped(to: -5...5) }
            // Zoom: from the full frame to this framing over the clip (as the Scale field's zoom button).
            if let z = args["zoom"] as? String {
                switch z {
                case "off":
                    tf.zoom = nil
                case "in", "in_out", "out":
                    let mode: ZoomMove.Mode = z == "in" ? .zoomIn : z == "out" ? .zoomOut : .inOut
                    let length = c.duration
                    if double(args["scale"]) == nil, tf.scale <= 1.01 { tf.scale = 2 }
                    var move = ZoomMove.starter(mode, length: length)
                    let m = double(args["zoom_seconds"]).map { min(max($0, 0.05), mode == .inOut ? length / 2 : length) }
                        ?? (move.p2 - move.p1 > 0 ? move.p2 - move.p1 : move.p4 - move.p3)
                    let start = double(args["zoom_start"])
                    switch mode {
                    case .zoomIn:
                        move.p1 = start ?? 0; move.p2 = move.p1 + m; move.p3 = length; move.p4 = length
                    case .zoomOut:
                        move.p1 = 0; move.p2 = 0; move.p3 = start ?? (length - m); move.p4 = move.p3 + m
                    case .inOut:
                        move.p1 = start ?? 0; move.p2 = move.p1 + m; move.p3 = max(move.p2, length - m); move.p4 = length
                    }
                    if let smooth = args["zoom_smooth"] as? Bool { move.smooth = smooth }
                    if let from = double(args["zoom_from"]) {
                        let clamped = from.clamped(to: ClipTransform.scaleRange)
                        move.from = abs(clamped - 1) < 1e-4 ? nil : clamped
                    }
                    move.fit(length: length)
                    tf.zoom = move
                default:
                    throw MCPToolError("zoom is in, in_out, out or off.")
                }
            } else {
                if let smooth = args["zoom_smooth"] as? Bool { tf.zoom?.smooth = smooth }
                if let from = double(args["zoom_from"]) {
                    let clamped = from.clamped(to: ClipTransform.scaleRange)
                    tf.zoom?.from = abs(clamped - 1) < 1e-4 ? nil : clamped
                }
            }
            // A point to frame: the picture is moved so that point is centred (kept within its edges when it fills).
            if let fx = double(args["focus_x"]) { tf.x = (-(fx.clamped(to: 0...1) - 0.5) * tf.scale).clamped(to: -5...5) }
            if let fy = double(args["focus_y"]) { tf.y = (-(fy.clamped(to: 0...1) - 0.5) * tf.scale).clamped(to: -5...5) }

            // Animated X and Y position moves (pan / tilt / dolly).
            func parseAxisMove(prefix: String, focusKey: String, existing: AxisMove?) throws -> AxisMove? {
                let explicitMode = args["\(prefix)_move"] as? String
                let fromRaw = double(args["\(prefix)_from"])
                let fromFocus = double(args[focusKey]).map { (-(($0.clamped(to: 0...1)) - 0.5) * tf.scale).clamped(to: -5...5) }
                let fromVal = (fromFocus ?? fromRaw)?.clamped(to: -5...5)
                let smoothArg = args["\(prefix)_smooth"] as? Bool
                let secArg = double(args["\(prefix)_seconds"])
                let startArg = double(args["\(prefix)_start"])
                let modeStr = explicitMode ?? (fromVal != nil && existing == nil ? "in" : nil)
                if let mStr = modeStr {
                    switch mStr {
                    case "off":
                        return nil
                    case "in", "in_out", "out":
                        let mode: ZoomMove.Mode = mStr == "in" ? .zoomIn : mStr == "out" ? .zoomOut : .inOut
                        let length = c.duration
                        let from = fromVal ?? existing?.from ?? 0
                        var move = AxisMove.starter(mode, from: from, length: length)
                        // Full-clip pan by default when starting from explicit `from` in `in` mode without `*_seconds`.
                        let defaultSpan = (explicitMode == nil && mode == .zoomIn) ? length : (move.p2 - move.p1 > 0 ? move.p2 - move.p1 : move.p4 - move.p3)
                        let span = secArg.map { min(max($0, 0.05), mode == .inOut ? length / 2 : length) } ?? defaultSpan
                        switch mode {
                        case .zoomIn:
                            move.p1 = startArg ?? 0; move.p2 = move.p1 + span; move.p3 = length; move.p4 = length
                        case .zoomOut:
                            move.p1 = 0; move.p2 = 0; move.p3 = startArg ?? (length - span); move.p4 = move.p3 + span
                        case .inOut:
                            move.p1 = startArg ?? 0; move.p2 = move.p1 + span; move.p3 = max(move.p2, length - span); move.p4 = length
                        }
                        move.smooth = smoothArg ?? existing?.smooth ?? true
                        move.fit(length: length)
                        return move
                    default:
                        throw MCPToolError("\(prefix)_move is in, in_out, out or off.")
                    }
                }
                guard var cur = existing else { return nil }
                if let fromVal { cur.from = fromVal }
                if let smoothArg { cur.smooth = smoothArg }
                if secArg != nil || startArg != nil {
                    let length = c.duration
                    let span = secArg.map { min(max($0, 0.05), cur.mode == .inOut ? length / 2 : length) }
                        ?? (cur.mode == .zoomOut ? cur.p4 - cur.p3 : cur.p2 - cur.p1)
                    switch cur.mode {
                    case .zoomIn:
                        cur.p1 = startArg ?? cur.p1; cur.p2 = cur.p1 + span; cur.p3 = length; cur.p4 = length
                    case .zoomOut:
                        cur.p1 = 0; cur.p2 = 0; cur.p3 = startArg ?? (length - span); cur.p4 = cur.p3 + span
                    case .inOut:
                        cur.p1 = startArg ?? cur.p1; cur.p2 = cur.p1 + span; cur.p3 = max(cur.p2, length - span); cur.p4 = length
                    }
                    cur.fit(length: length)
                }
                return cur
            }
            tf.xMove = try parseAxisMove(prefix: "x", focusKey: "from_focus_x", existing: tf.xMove)
            tf.yMove = try parseAxisMove(prefix: "y", focusKey: "from_focus_y", existing: tf.yMove)
            tf.clampOffsets()
            let set = tf
            try await perform([.change(c.id, "Transform") { q in if let i = q.index(of: c.id) { q.clips[i].transform = set.isIdentity ? nil : set } }], model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_title_style":
            // One title (clip_id) or several (clip_ids), restyled as one undo step.
            let raw = (args["clip_ids"] as? [String]).flatMap { $0.isEmpty ? nil : $0 } ?? (args["clip_id"] as? String).map { [$0] } ?? []
            guard !raw.isEmpty else { throw MCPToolError("clip_id or clip_ids is needed (see get_project).") }
            var ids: [UUID] = []
            for s in raw {
                guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s). get_project has them.") }
                guard c.kind == .text else { throw MCPToolError("\(p.name(of: c)) isn't a title.") }
                guard !p.isLocked(c.trackID) else { throw MCPToolError("\(p.name(of: c)) is on a locked track.") }
                if !ids.contains(id) { ids.append(id) }
            }
            var font: String?
            if let f = (args["font"] as? String)?.trimmingCharacters(in: .whitespaces) {
                if f.lowercased() == "system" || f.isEmpty {
                    font = ""
                } else {
                    guard let family = NSFontManager.shared.availableFontFamilies.first(where: { $0.caseInsensitiveCompare(f) == .orderedSame }) else {
                        throw MCPToolError("\(f) isn't installed on this Mac. Try System, Helvetica Neue, Futura, Avenir Next, Georgia or Didot.")
                    }
                    font = family
                }
            }
            let color = try colorArg(args["color"])
            let words = args["text"] as? String
            let size = double(args["size"]).map { $0.clamped(to: 12...600) }
            let bold = args["bold"] as? Bool
            let x = double(args["x"]).map { $0.clamped(to: 0...1) }, y = double(args["y"]).map { $0.clamped(to: 0...1) }
            let outlineOn = args["outline"] as? Bool, outlineColor = try colorArg(args["outline_color"])
            let outlineWidth = double(args["outline_width"]).map { $0.clamped(to: 1...40) }
            let shadowOn = args["shadow"] as? Bool, shadowColor = try colorArg(args["shadow_color"])
            let shadowOpacity = double(args["shadow_opacity"]).map { $0.clamped(to: 0...1) }
            let shadowBlur = double(args["shadow_blur"]).map { $0.clamped(to: 0...60) }
            let shadowDistance = double(args["shadow_distance"]).map { $0.clamped(to: 0...60) }
            let shadowAngle = double(args["shadow_angle"]).map { a -> Double in let r = a.truncatingRemainder(dividingBy: 360); return r < 0 ? r + 360 : r }
            let tracking = double(args["tracking"]).map { $0.clamped(to: -50...100) }
            let outlineSet = outlineOn != nil || outlineColor != nil || outlineWidth != nil
            let shadowSet = shadowOn != nil || shadowColor != nil || shadowOpacity != nil || shadowBlur != nil || shadowDistance != nil || shadowAngle != nil
            guard font != nil || color != nil || words != nil || size != nil || bold != nil || x != nil || y != nil || tracking != nil || outlineSet || shadowSet else {
                throw MCPToolError("Give at least one of text, font, size, bold, color, x, y, tracking, outline…, shadow….")
            }
            func restyle(_ q: inout Project, _ id: UUID) {
                guard let i = q.index(of: id) else { return }
                if let font { q.clips[i].text.fontName = font }
                if let color { q.clips[i].text.color = color }
                if let size { q.clips[i].text.size = size }
                if let bold { q.clips[i].text.bold = bold }
                if let x { q.clips[i].text.x = x }
                if let y { q.clips[i].text.y = y }
                if let tracking { q.clips[i].text.tracking = tracking == 0 ? nil : tracking }
                if outlineSet {
                    var o = q.clips[i].text.outline ?? TextOutline()
                    o.on = outlineOn ?? true
                    if let outlineColor { o.color = outlineColor }
                    if let outlineWidth { o.width = outlineWidth }
                    q.clips[i].text.outline = o
                }
                if shadowSet {
                    var s = q.clips[i].text.shadow ?? TextShadow()
                    s.on = shadowOn ?? true
                    if let shadowColor { s.color = shadowColor }
                    if let shadowOpacity { s.opacity = shadowOpacity }
                    if let shadowBlur { s.blur = shadowBlur }
                    if let shadowDistance { s.distance = shadowDistance }
                    if let shadowAngle { s.angle = shadowAngle == 180 ? nil : shadowAngle }
                    q.clips[i].text.shadow = s
                }
            }
            var edits: [MagicEdit] = []
            for id in ids {
                if let words { edits.append(.type(id, words)) }
                edits.append(.change(id, "Title style") { restyle(&$0, id) })
            }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(ids, now()))

        case "freeze_frame":
            let c = try clipArg(args, p)
            guard c.kind == .video, !c.isFreeze else { throw MCPToolError("Freeze frames are made from a video clip.") }
            let t = p.snapFrame(double(args["at"]) ?? (c.start + c.duration / 2))
            guard t > c.start, t < c.end else { throw MCPToolError("at has to be inside the clip (\(round3(c.start))…\(round3(c.end))).") }
            let hold = max(1 / p.fps, double(args["seconds"]) ?? 2)
            let made = UUID()
            let edit = try checkedTimingChange(c.id, "Freeze", in: p) { $0.freezeFrame(c, at: t, duration: hold, id: made) }
            try await perform([edit], model, who, draft)
            return json(clipsJSON([made], now()))

        case "reverse_clip":
            let c = try clipArg(args, p)
            guard c.playsSource, c.reversedFrom == nil else { throw MCPToolError("Only video and sound from a file can be reversed.") }
            let group = try linkedGroup(c, p)
            let backwards = !c.playsBackwards
            for m in p.clips where group.contains(m.id) && m.kind == .audio && backwards {
                if let id = m.assetID { model.media.prepareReversedAudio(id, trackID: m.sourceAudioTrackID) }
            }
            try await perform([.change(c.id, backwards ? "Reverse" : "Forwards") { q in
                for i in q.clips.indices where group.contains(q.clips[i].id) && q.clips[i].playsSource && q.clips[i].reversedFrom == nil {
                    guard let length = q.asset(q.clips[i].assetID)?.duration else { continue }
                    let m = q.clips[i]
                    q.clips[i].sourceStart = max(0, length - (m.sourceStart + m.sourceLength))
                    q.clips[i].ramp = m.ramp?.mirrored(length: length)
                    q.clips[i].reversed = backwards ? true : nil
                }
            }], model, who, draft)
            return json(clipsJSON(Array(group), now()))

        case "detach_audio":
            let c = try clipArg(args, p)
            guard c.linkID != nil else { throw MCPToolError("That clip isn't linked to anything.") }
            let group = try linkedGroup(c, p)
            try await perform([.change(c.id, "Detach") { q in q.unlink(ids: group) }], model, who, draft)
            return json(clipsJSON(Array(group), now()))

        case "duplicate_clip":
            let c = try clipArg(args, p)
            let linked = try linkedGroup(c, p)
            let group = p.clips.filter { linked.contains($0.id) }
            let t0 = group.map(\.start).min() ?? c.start
            let at = p.snapFrame(max(0, double(args["start"]) ?? (group.map(\.end).max() ?? c.end)))
            var links: [UUID: UUID] = [:]
            let copies = group.map { original -> Clip in
                var n = original
                n.id = UUID()
                if let l = n.linkID { if links[l] == nil { links[l] = UUID() }; n.linkID = links[l] }
                n.start = at + (original.start - t0)
                return n
            }
            let edits = [MagicEdit.place(copies, asset: c.assetID)]
            try await perform(edits, model, who, draft)
            return json(clipsJSON(copies.map(\.id), now())) + overwrote(edits, in: p)

        case "set_track":
            guard let tn = args["track"] as? String else { throw MCPToolError("track is needed (V1, A1…).") }
            let isVideo = tn.uppercased().hasPrefix("V")
            let kind: TrackKind = isVideo ? .video : .audio
            let n = tn.uppercased().trimmingCharacters(in: .whitespaces)
            guard let i = Int(n.dropFirst()), i >= 1, i <= p.tracks(kind).count else { throw MCPToolError("There's no \(tn).") }
            let id = p.tracks(kind)[i - 1].id
            let hidden = args["hidden"] as? Bool, muted = args["muted"] as? Bool, solo = args["solo"] as? Bool, locked = args["locked"] as? Bool
            let gain = double(args["gain_db"]).map { $0.clamped(to: -60...12) }
            let label = args["label"] as? String
            guard label != nil || hidden != nil || muted != nil || solo != nil || locked != nil || gain != nil else {
                throw MCPToolError("Give label, hidden, muted, solo, locked or gain_db.")
            }
            try await perform([.change(nil, "Track") { q in
                func edit(_ t: inout Track) {
                    if let label { t.rename(label) }
                    if let hidden { t.hidden = hidden }
                    if let muted { t.muted = muted }
                    if let solo { t.solo = solo }
                    if let locked { t.locked = locked }
                    if let gain { t.gainDB = gain }
                }
                if let j = q.videoTracks.firstIndex(where: { $0.id == id }) { edit(&q.videoTracks[j]) }
                if let j = q.audioTracks.firstIndex(where: { $0.id == id }) { edit(&q.audioTracks[j]) }
            }], model, who, draft)
            let t = now().tracks(kind)[i - 1]
            return json(["track": n, "label": t.name ?? "", "hidden": t.hidden, "muted": t.muted, "solo": t.solo, "locked": t.locked, "gain_db": round3(t.gainDB)])

        case "add_solid":
            let color = try colorArg(args["color"]) ?? .black
            let start = p.snapFrame(max(0, double(args["start"]) ?? 0))
            let length = p.snapFrame(max(1 / p.fps, double(args["duration"]) ?? 3))
            var edits: [MagicEdit] = []
            let track: UUID
            if let tn = args["track"] as? String {
                track = try trackArg(tn, p, kind: .video)
            } else if let free = p.videoTracks.first(where: { t in !t.locked && !p.clips.contains { $0.trackID == t.id && $0.start < start + length && $0.end > start } }) {
                track = free.id
            } else {
                track = UUID()
                edits.append(addTrackEdit(.video, id: track))
            }
            var solid = Clip(trackID: track, kind: .solid, start: start, duration: length)
            solid.color = color
            edits.append(.place([solid], asset: nil))
            try await perform(edits, model, who, draft)
            return json(clipsJSON([solid.id], now())) + overwrote(edits, in: p)

        case "set_solid_color":
            let c = try clipArg(args, p)
            guard c.kind == .solid else { throw MCPToolError("That clip isn't a solid.") }
            guard let color = try colorArg(args["color"]) else { throw MCPToolError("color is needed, like #000000.") }
            try await perform([.change(c.id, "Color") { q in if let i = q.index(of: c.id) { q.clips[i].color = color } }], model, who, draft)
            return json(clipsJSON([c.id], now()))

        default:
            return nil
        }
    }
}
