import Foundation

/// Library photos being read, one after another: each can be stopped by
/// itself, and one that never comes (a picture still in iCloud, with no
/// connection) then holds nothing up.
@MainActor
final class CrewPhotoLoads {
    private var waiting: [UUID: CheckedContinuation<CrewJobPhoto?, Never>] = [:]
    private var stopped: Set<UUID> = []

    /// `work`'s photo, or nil as soon as `id` is stopped.
    func load(_ id: UUID, _ work: @escaping @MainActor () async -> CrewJobPhoto?) async -> CrewJobPhoto? {
        guard stopped.remove(id) == nil else { return nil }
        let task = Task { [weak self] in
            let photo = await work()
            self?.finish(id, photo)
        }
        defer { task.cancel() }
        return await withCheckedContinuation { waiting[id] = $0 }
    }

    func stop(_ id: UUID) {
        if waiting[id] == nil { stopped.insert(id) } else { finish(id, nil) }
    }

    private func finish(_ id: UUID, _ photo: CrewJobPhoto?) {
        waiting.removeValue(forKey: id)?.resume(returning: photo)
    }
}
