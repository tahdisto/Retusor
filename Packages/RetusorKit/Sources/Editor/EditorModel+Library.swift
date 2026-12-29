import Decode
import Edits
import Export
import Foundation
import Library

/// Photos in Apple Photos: which pixels and which edits are opened, and what happens when the library changes meanwhile.
extension EditorModel {
    /// Saves the photo that's open, then opens one from the library.
    public func open(library id: String, first: ThumbnailPicture? = nil, after pause: Duration = .zero) async {
        await open(library: id, first: first, after: pause, startsFromOriginal: false)
    }

    private func open(library id: String, first: ThumbnailPicture?, after pause: Duration, startsFromOriginal: Bool) async {
        guard let library else { return }
        ticket += 1
        opening?.cancel()
        download?.cancel()
        let ticket = ticket, photo = PhotoID.photos(id)
        isLeaving = true
        let unsaved = await leave()
        guard ticket == self.ticket else { return }
        close()
        phase = .loading
        self.id = photo
        thumbnail = first
        if pause > .zero {
            try? await Task.sleep(for: pause)
            guard ticket == self.ticket else { return }
        }
        await untilPasted?()
        guard ticket == self.ticket else { return }
        do {
            let here = startsFromOriginal ? LoadedEdits.none : try await store.load(photo)
            var base = startsFromOriginal ? EditBase.taken : EditBase.underOurs
            if case .edits(let document) = here, let wanted = document.origin?.base, wanted == .taken { base = .taken }
            var opened = try await fetch(id, base, from: library, ticket)
            let choice = startsFromOriginal ? LibraryEdits.Choice.none : LibraryEdits.choose(unsaved: here, library: opened.edits, mark: opened.photo.mark)
            let needed: EditBase = switch choice {
            case .none: startsFromOriginal ? .taken : .underOurs
            case .unsaved(let document): document.origin?.base == .taken ? .taken : .underOurs
            case .saved(let stored): stored.base == .taken ? .taken : .underOurs
            // With all the edits that are in it.
            case .viewOnly, .ask: .current
            }
            if needed != base {
                try? FileManager.default.removeItem(at: opened.file)
                (base, opened) = (needed, try await fetch(id, needed, from: library, ticket))
            }
            guard ticket == self.ticket else { return try FileManager.default.removeItem(at: opened.file) }
            downloadProgress = nil
            (libraryPhoto, libraryName, url) = (opened.photo, opened.name, opened.file)
            let mark = opened.photo.mark
            // What was there before our last edit, when the last one isn't ours, is what's there now.
            if base == .underOurs, mark.format != StoredEdits.format { base = .current }
            await load(opened.file, photo, ticket: ticket, unsaved: unsaved) { [store] in
                switch choice {
                case .none:
                    var document = EditDocument()
                    document.origin = LibraryOrigin(base: base, mark: mark)
                    return (.edits(document), .appData)
                case .unsaved(var document):
                    document.origin = LibraryOrigin(base: base, mark: mark, revision: document.origin?.revision)
                    return (.edits(document), .appData)
                case .saved(let stored):
                    // Whatever is still here is in the library.
                    try await store.remove(photo)
                    var document = stored.document
                    document.origin = LibraryOrigin(base: base, mark: mark, revision: stored.revision)
                    return (.edits(document), .appData)
                case .viewOnly:
                    switch here {
                    case .newerFormat, .unreadable: return (here, .appData)
                    default: return (.newerFormat(0), .appData)
                    }
                case .ask:
                    return (.none, .appData)
                }
            }
            guard ticket == self.ticket, phase == .ready else { return }
            // What later changes are told by, also when there are no edits to go with it.
            if document.origin == nil { document.origin = LibraryOrigin(base: .current, mark: mark) }
            if case .ours(let stored) = opened.edits { inLibrary = stored }
            if case .unsaved = choice { noteUnsaved() }
            if case .damaged(let backup) = here, notice == nil { notice = damaged(backup) }
            if case .viewOnly = choice, notice == Self.newerNotice {
                if case .newerFormat = here {} else { notice = Self.newerInLibraryNotice }
            }
            // Not before: without a network there would be neither.
            if startsFromOriginal {
                try await store.remove(photo)
                guard ticket == self.ticket else { return }
            }
            if choice == .ask { (asksWhichEdits, isReadOnly) = (true, true) }
            follow(id, library)
        } catch {
            guard ticket == self.ticket else { return }
            close()
            phase = .failed(Self.words(error))
            if let unsaved { notice = unsaved }
        }
        removeCopies(but: url)
    }

    private func fetch(_ id: String, _ base: EditBase, from library: any PhotoLibrary, _ ticket: Int) async throws -> OpenedPhoto {
        let work = Task { [copies] in
            try await library.open(id, base: base, into: copies) { progress in
                Task { @MainActor in if ticket == self.ticket, self.phase == .loading { self.downloadProgress = progress } }
            }
        }
        download = work
        return try await work.value
    }

    /// Only the open photo's is of use, and any that a save still reads.
    func removeCopies(but url: URL?) {
        guard let all = try? FileManager.default.contentsOfDirectory(at: copies, includingPropertiesForKeys: nil) else { return }
        let needed = Set((Array(beingRead.keys) + [url].compactMap(\.self)).map(\.lastPathComponent))
        for copy in all where !needed.contains(copy.lastPathComponent) && !copy.lastPathComponent.hasPrefix("New-") { try? FileManager.default.removeItem(at: copy) }
    }

    // MARK: Changes made elsewhere

    private func follow(_ id: String, _ library: any PhotoLibrary) {
        let changes = library.changes(of: id)
        following = Task { [weak self] in
            // It may have changed while it was being opened.
            await self?.changedElsewhere(id, library.photo(id))
            for await photo in changes {
                guard !Task.isCancelled else { return }
                self?.changedElsewhere(id, photo)
            }
        }
    }

    private func changedElsewhere(_ id: String, _ photo: LibraryPhoto?) {
        // What's told while a photo is being saved is most likely that. It's looked at afterwards.
        guard self.id == .photos(id), phase == .ready, !isLeaving, beingSaved != self.id else { return }
        guard let photo else {
            libraryPhoto?.canSave = false
            let name = libraryName ?? "This photo"
            notice = library?.access == .limited ? "Retușor can't see \(name) anymore. It was deleted, or isn't among the photos you allow. \(Self.stillExports)."
                : "\(name) was deleted from Apple Photos. \(Self.stillExports)."
            return
        }
        let mark = document.origin?.mark ?? EditMark()
        libraryPhoto = photo
        // Made a favorite, for one.
        guard !photo.mark.isSame(as: mark) else { return }
        // Once is enough, however often it's told.
        isLeaving = true
        // With edits here it asks, and without them the library's are shown. Not from here: opening ends this watch.
        Task { await open(library: id, first: thumbnail) }
    }

    // MARK: Saving

    /// Whether the library holds edits of ours, by what's known of it here.
    private var coversOurs: Bool { document.origin?.mark.format == StoredEdits.format }

    /// Whether there's nothing here that the library doesn't have.
    var isAsInLibrary: Bool {
        guard coversOurs, let inLibrary else { return settings.isIdentity && !coversOurs }
        return settings == inLibrary.document.settings && !hasNewDecoder && (document.origin?.base == .taken) == (inLibrary.base == .taken)
    }

    public var canSaveToPhotos: Bool {
        phase == .ready && !isReadOnly && !asksWhichEdits && saveProgress == nil && !savesMany && isWorthSaving && libraryPhoto?.canSave == true
    }

    /// Whether a save would change what the library has.
    var isWorthSaving: Bool { hasUnsavedEdits && (canReset || coversOurs) }

    /// A photo from the system's picker, with edits that only Retușor has. They could go to the library if it was allowed to see it.
    public var needsAccessToSave: Bool {
        guard case .photos(let name) = id, libraryPhoto == nil, phase == .ready, !isReadOnly, canReset else { return false }
        return !name.hasPrefix(Self.unnamed)
    }
    /// What the picker gives without saying which photo of the library it is.
    public nonisolated static let unnamed = "unnamed "

    public func askForAccessToSave() {
        notice = "To save to Apple Photos, let Retușor see your photos. Until then the edits are kept in Retușor."
        noticeAction = .allowAccess
    }

    /// Whether the library shows this photo to the app, which may be allowed only some of them.
    public func isInReach(_ name: String) async -> Bool {
        guard let library, library.access == .allowed || library.access == .limited else { return false }
        return library.access == .allowed ? true : await library.photo(name) != nil
    }

    /// What a save would do to someone else's edits.
    public enum SaveWarning: Sendable { case joins, replaces }
    public var saveWarning: SaveWarning? {
        guard libraryPhoto?.isEditedByPerson == true, !coversOurs else { return nil }
        return document.origin?.base == .taken ? .replaces : .joins
    }

    /// Saves the finished photo with its settings, to go on from later. It goes on when another photo is opened.
    public func saveToPhotos() async {
        guard canSaveToPhotos, let id, case .photos(let name) = id, let read = photoForFile(settings) else { return }
        (saveProgress, beingSaved) = (0, id)
        let title = libraryName ?? "The photo", isLive = libraryPhoto?.isLive == true
        // By the time it's needed another photo may be open.
        var document = document
        document.settings = settings
        let done = reads(url)
        defer { done() }
        let work = Task { [document] in
            do {
                try await save(read(), document, to: name, isLive: isLive, with: exporter) { progress in
                    Task { @MainActor in if let shown = self.saveProgress { self.saveProgress = max(shown, progress) } }
                }
            } catch {
                await notSaved(id, title, error)
            }
        }
        saveToLibrary = work
        await work.value
        (saveProgress, saveToLibrary) = (nil, nil)
        await isSaved(name)
    }

    /// Of any photo, open or not. While it lasts `beingSaved` has to say so, and `isSaved` ends it.
    func save(_ photo: DecodedPhoto, _ document: EditDocument, to name: String, isLive: Bool, with exporter: PhotoExporter, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let library, var origin = document.origin else { throw PhotoLibraryError.unavailable }
        let id = PhotoID.photos(name)
        var kept = document
        // They may not be on screen yet, or never get there. With their sources, the library's edits are complete.
        kept.settings.retouch.strokes = try await exporter.retoucher.retouched(photo.source, kept.settings.retouch.strokes).strokes
        // Known here before the library changes: if the app is closed in between, this tells that the save went through.
        let revision = UUID()
        origin.revision = revision
        kept.origin = origin
        // Being opened again, it has nothing of its own yet to write.
        if self.id == id, phase == .ready {
            self.document.origin?.revision = revision
            // By the usual way, so that no write that's still waiting comes after this one.
            isDirty = true
            guard await flush() else { throw CancellationError() }
        } else {
            try await store.keep(kept, for: id)
            // As they were before their strokes got their sources.
            isWritten(document, of: id)
        }
        var stored = kept
        stored.origin = nil
        let settings = kept.settings, seed = kept.seed, content: PhotoSave.Content
        if isLive {
            let look = try exporter.videoLook(photo, settings: settings, seed: seed)
            content = .live(size: look.stillSize, frame: { try look.blocking($0.image, seconds: $0.seconds, scale: $0.scale) }, still: { place, type, identifier in
                try await exporter.export(photo, settings: settings, options: .library(type), to: place, replacing: true, seed: seed, livePhotoIdentifier: identifier) { progress(0.8 + $0 * 0.15) }
            })
        } else {
            content = .still { place, type in try await exporter.export(photo, settings: settings, options: .library(type), to: place, replacing: true, seed: seed) { progress($0 * 0.9) } }
        }
        let save = PhotoSave(edits: StoredEdits(revision: revision, base: origin.base, document: stored), expected: origin.mark, content: content)
        let after = try await library.save(save, to: name, progress: progress)
        try? await store.noteSaved(id)
        await store.noteHDR(.init(version: after.item.version, isOn: photo.source.isHDR(settings), opensOn: photo.source.opensInHDR), of: id)
        await saved(id, kept, save.edits, after)
    }

    /// Or not: whatever was told of the photo meanwhile is looked at now.
    func isSaved(_ name: String) async {
        beingSaved = nil
        if id == .photos(name), let library { changedElsewhere(name, await library.photo(name)) }
    }

    /// The library has them now, so they needn't be here. Unless there are newer ones by now.
    private func saved(_ id: PhotoID, _ kept: EditDocument, _ stored: StoredEdits, _ after: LibraryPhoto) async {
        let isOpen = self.id == id && phase == .ready && !asksWhichEdits
        if isOpen {
            libraryPhoto = after
            document.origin?.mark = after.mark
            document.origin?.revision = kept.origin?.revision
            // What was shown there before is under our edit now.
            if document.origin?.base == .current { document.origin?.base = .underOurs }
            inLibrary = stored
            if kept.decoder == document.decoder { hasNewDecoder = false }
            noteUnsaved()
            // Changed and changed back, there's nothing to write. Otherwise once more, as taking everything back is a change
            // now that the library has it.
            isDirty = hasUnsavedEdits
        }
        do {
            if try await !store.remove(id, ifStill: kept) { try await store.rebase(id, on: after.mark) }
        } catch {
            // Left here, they're told apart by their revision the next time.
        }
        if isOpen, self.id == id { await flush() }
    }

    private func notSaved(_ id: PhotoID, _ title: String, _ error: any Error) async {
        switch error {
        // The person's own choice.
        case is CancellationError, PhotoLibraryError.declined, PhotoLibraryError.failed("CancellationError()"): break
        case PhotoLibraryError.changedElsewhere where self.id == id: break
        default:
            saveProblem = "\(title) wasn't saved to Apple Photos. \(Self.words(error)) Its edits are kept in Retușor."
            notice = saveProblem
            // Another try would end the same way.
            switch error {
            case PhotoLibraryError.failed where self.id == id, PhotoLibraryError.refused where self.id == id: noticeAction = .saveAsNewPhoto
            default: break
            }
        }
    }

    /// Adds the finished photo to the library as a new one, with the date and the place of this. This one stays as it is.
    public func saveAsNewPhoto() async {
        guard phase == .ready, saveProgress == nil, !savesMany, let library, let id, case .photos(let name) = id, let read = photoForFile(settings) else { return }
        (saveProgress, beingSaved) = (0, id)
        let settings = settings, seed = document.seed, base = document.origin?.base ?? .current, isLive = libraryPhoto?.isLive == true, title = libraryName ?? "Photo"
        let folder = copies.appending(path: "New-\(UUID().uuidString)", directoryHint: .isDirectory)
        let done = reads(url)
        defer { done() }
        let work = Task {
            do {
                let photo = try await read()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let show: @Sendable (Double) -> Void = { progress in Task { @MainActor in if let shown = self.saveProgress { self.saveProgress = max(shown, progress) } } }
                let still = folder.appending(path: ((title as NSString).deletingPathExtension) + ".HEIC"), identifier = UUID().uuidString
                try await exporter.export(photo, settings: settings, options: .library(.heic), to: still, seed: seed, livePhotoIdentifier: isLive ? identifier : nil) { show($0 * 0.2) }
                var video: URL?
                if isLive {
                    let taken = try await library.video(of: name, base: base, into: folder), finished = folder.appending(path: "video.mov"), look = try exporter.videoLook(photo, settings: settings, seed: seed)
                    try await LivePhotoFile.write(video: taken, look: look, identifier: identifier, to: finished) { show(0.2 + $0 * 0.7) }
                    video = finished
                }
                try Task.checkCancellation()
                _ = try await library.add(photo: still, video: video, like: name)
                notice = "A new photo with your edits is in Apple Photos. This one is as it was there."
            } catch is CancellationError {
            } catch PhotoLibraryError.declined {
            } catch {
                saveProblem = "The new photo couldn't be saved. \(Self.words(error))"
                notice = saveProblem
            }
        }
        saveToLibrary = work
        await work.value
        try? FileManager.default.removeItem(at: folder)
        (saveProgress, beingSaved, saveToLibrary) = (nil, nil, nil)
        // Whatever was told meanwhile.
        if self.id == id { changedElsewhere(name, await library.photo(name)) }
    }

    public func cancelSave() { saveToLibrary?.cancel() }

    /// Before quitting. Gives what to say if a save that was still under way failed.
    public func finishSaving() async -> String? {
        guard let saveToLibrary else { return nil }
        saveProblem = nil
        await saveToLibrary.value
        return saveProblem
    }

    // MARK: Which edits

    /// Goes on with the edits kept here. Nothing in the library changes until they're saved.
    public func keepMine() async {
        guard asksWhichEdits, downloadProgress == nil, let library, case .photos(let id) = id else { return }
        let ticket = ticket
        (notice, downloadProgress) = (nil, 0)
        do {
            guard case .edits(var document) = try await store.load(.photos(id)) else {
                if ticket == self.ticket { downloadProgress = nil }
                return
            }
            // As it is by now, which is what the person has been asked about.
            let opened = try await library.open(id, base: .current, into: copies) { progress in
                Task { @MainActor in if ticket == self.ticket, self.downloadProgress != nil { self.downloadProgress = progress } }
            }
            // On to another photo meanwhile. This one asks again when it's opened.
            guard ticket == self.ticket else { return try FileManager.default.removeItem(at: opened.file) }
            downloadProgress = nil
            guard opened.photo.mark.isSame(as: libraryPhoto?.mark ?? EditMark()) else { return await open(library: id, first: thumbnail) }
            document.origin = LibraryOrigin(base: LibraryEdits.baseForKeeping(document.origin?.base, library: opened.edits), mark: opened.photo.mark)
            try await store.save(document, for: .photos(id))
            guard ticket == self.ticket else { return }
            await open(library: id, first: thumbnail)
        } catch {
            guard ticket == self.ticket else { return }
            (notice, downloadProgress) = (Self.words(error), nil)
        }
    }

    public func useLibraryVersion() async {
        guard asksWhichEdits, case .photos(let id) = id else { return }
        let ticket = ticket
        do {
            try await store.remove(.photos(id))
            forgetHistory(of: .photos(id))
            guard ticket == self.ticket else { return }
            await open(library: id, first: thumbnail)
        } catch {
            if ticket == self.ticket { notice = Self.words(error) }
        }
    }

    /// Whether there's an earlier version than the one these edits are made on.
    public var canStartFromOriginal: Bool { phase == .ready && !asksWhichEdits && libraryPhoto?.isEditedByPerson == true && document.origin?.base != .taken }

    /// Takes the file as the camera saved it, without anyone's edits. Those made here and not saved yet are gone.
    public func startFromOriginal() async {
        guard canStartFromOriginal, case .photos(let id) = id else { return }
        await open(library: id, first: nil, after: .zero, startsFromOriginal: true)
    }
}
