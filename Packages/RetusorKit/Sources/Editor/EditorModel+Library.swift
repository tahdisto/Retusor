import Decode
import Edits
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
        await flush()
        guard ticket == self.ticket else { return }
        let unsaved = isDirty ? notice : nil
        close()
        phase = .loading
        self.id = photo
        thumbnail = first
        if pause > .zero {
            try? await Task.sleep(for: pause)
            guard ticket == self.ticket else { return }
        }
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
                    if case .none = here { return (.newerFormat(0), .appData) }
                    return (here, .appData)
                case .ask:
                    return (.none, .appData)
                }
            }
            guard ticket == self.ticket, phase == .ready else { return }
            // What later changes are told by, also when there are no edits to go with it.
            if document.origin == nil { document.origin = LibraryOrigin(base: .current, mark: mark) }
            if case .unsaved = choice { hasUnsavedEdits = true }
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
        for copy in all where copy.lastPathComponent != url?.lastPathComponent { try? FileManager.default.removeItem(at: copy) }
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
        guard self.id == .photos(id), phase == .ready, !isLeaving else { return }
        guard let photo else {
            libraryPhoto?.canSave = false
            notice = "This photo was deleted from Apple Photos. You can still export it."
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

    // MARK: Which edits

    /// Goes on with the edits kept here. Nothing in the library changes until they're saved.
    public func keepMine() async {
        guard asksWhichEdits, let library, case .photos(let id) = id, case .edits(var document)? = try? await store.load(.photos(id)) else { return }
        do {
            // As it is by now, which is what the person has been asked about.
            let opened = try await library.open(id, base: .current, into: copies) { _ in }
            guard opened.photo.mark.isSame(as: libraryPhoto?.mark ?? EditMark()) else { return await open(library: id, first: thumbnail) }
            document.origin = LibraryOrigin(base: LibraryEdits.baseForKeeping(document.origin?.base, library: opened.edits), mark: opened.photo.mark)
            try await store.save(document, for: .photos(id))
            await open(library: id, first: thumbnail)
        } catch {
            notice = Self.words(error)
        }
    }

    public func useLibraryVersion() async {
        guard asksWhichEdits, case .photos(let id) = id else { return }
        do {
            try await store.remove(.photos(id))
            forgetHistory(of: .photos(id))
            await open(library: id, first: thumbnail)
        } catch {
            notice = Self.words(error)
        }
    }

    /// Whether there's an earlier version than the one these edits are made on.
    public var canStartFromOriginal: Bool { phase == .ready && !asksWhichEdits && libraryPhoto?.isEditedByPerson == true && document.origin?.base != .taken }

    /// Takes the file as the camera saved it, without anyone's edits. Those made here and not saved yet are gone.
    public func startFromOriginal() async {
        guard canStartFromOriginal, case .photos(let id) = id else { return }
        // Nothing of them may be written on the way out.
        isDirty = false
        do {
            try await store.remove(.photos(id))
            await open(library: id, first: nil, after: .zero, startsFromOriginal: true)
        } catch {
            notice = Self.words(error)
        }
    }
}
