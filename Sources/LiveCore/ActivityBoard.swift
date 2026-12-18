import Foundation

/// Codex's actual turn identity (a root turn may contain multiple agent sessions).
public struct ActivityTurn: Equatable, Sendable {
    public let session: String
    public let id: String
    public let rootID: String
    public let began: Date
    public let inferred: Bool

    public init(session: String, id: String, rootID: String, began: Date = Date(), inferred: Bool = false) {
        self.session = session
        self.id = id
        self.rootID = rootID
        self.began = began
        self.inferred = inferred
    }

    public var isRoot: Bool { id == rootID }
}

public struct ActivityTurnEnd: Equatable, Sendable {
    public let turn: ActivityTurn
    public let finishedAt: Date
    public let outcome: ActivityOutcome
}

public struct ActivityBoardSlot: Equatable, Sendable, Identifiable {
    public let id: Int
    public var activity: Activity
    public var completion: ActivityCompletion?
    public var turnEnded = false

    public var isRunning: Bool { completion == nil && !turnEnded }
}

/// Stable reusable desktop slots up to the configured limit. A completed task stays visible until replaced by
/// new work, space is needed by an expanding task, or its root conversation turn ends.
/// Everything executing remains represented up to the configured capacity.
public struct ActivityBoard {
    public static let maximumCapacity = 6
    public static let defaultCapacity = 6
    public private(set) var capacity: Int
    public private(set) var slots: [Int: ActivityBoardSlot] = [:]
    public private(set) var pendingCount = 0
    private var presented = Set<String>()
    private var presentedRoots: [String: String] = [:]
    private var closedRoots = Set<String>()

    public init(capacity: Int = Self.defaultCapacity) {
        self.capacity = max(1, min(Self.maximumCapacity, capacity))
    }

    public mutating func setCapacity(_ requested: Int) {
        capacity = max(1, min(Self.maximumCapacity, requested))
        guard slots.count > capacity else { return }
        let keep = Set(slots.values.sorted { a, b in
            if a.isRunning != b.isRunning { return a.isRunning }
            if a.turnEnded != b.turnEnded { return !a.turnEnded }
            if !a.isRunning && !b.isRunning {
                let left = a.completion?.finishedAt ?? a.activity.began
                let right = b.completion?.finishedAt ?? b.activity.began
                if left != right { return left > right }
            }
            return a.id < b.id
        }.prefix(capacity).map(\.id))
        slots = slots.filter { keep.contains($0.key) }
    }

    public mutating func reconcile(active: [Activity], completed: [ActivityCompletion], turns: [ActivityTurn], ended: [ActivityTurnEnd], names: [String: String]? = nil) {
        let observed = Dictionary(uniqueKeysWithValues: turns.map { ($0.session, $0) })
        let roots = Set(turns.map(\.rootID))
        let activityByID = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0) })
        let completionByID = Dictionary(completed.map { ($0.activity.id, $0) }, uniquingKeysWith: { _, later in later })
        let rootsEndedNow = Set(ended.filter { $0.turn.isRoot || !roots.contains($0.turn.rootID) }.map { $0.turn.rootID })
        closedRoots.formUnion(rootsEndedNow)
        if closedRoots.count > 8_192 { closedRoots = rootsEndedNow }

        // Refresh the same slot rather than remove it at the moment its tool finishes.
        for index in Array(slots.keys) {
            guard var slot = slots[index] else { continue }
            if let current = activityByID[slot.activity.id] { slot.activity = current }
            if let completion = completionByID[slot.activity.id] {
                slot.activity = completion.activity
                slot.completion = completion
            }
            if slot.activity.turn?.inferred == true, let actual = observed[slot.activity.session], !actual.inferred {
                slot.activity.turn = actual
            }
            if let names { slot.activity.context = slot.activity.context.withConversationNames(names, preserveMissing: true) }
            if let completion = slot.completion {
                slot.completion = ActivityCompletion(activity: slot.activity, outcome: completion.outcome, finishedAt: completion.finishedAt)
            }
            if isEnded(slot.activity, roots: roots, ended: ended) ||
                (slot.activity.turn != nil && !roots.contains(slot.activity.turnKey) && activityByID[slot.activity.id] == nil) {
                slot.turnEnded = true
            }
            slots[index] = slot
        }

        // Running work takes priority; completed-only events can use any remaining slot.
        var usedThisRead = Set<Int>()
        let ordered = active.sorted(by: Self.chronological)
        for activity in ordered where !contains(activity.id) && !closedRoots.contains(activity.turnKey) {
            if let index = chooseSlot(for: activity, reserved: usedThisRead) {
                assign(activity, completion: nil, at: index, turnEnded: false)
                usedThisRead.insert(index)
            }
        }
        pendingCount = ordered.filter { !contains($0.id) && !closedRoots.contains($0.turnKey) }.count
        if pendingCount == 0 {
            for completion in completed.sorted(by: { $0.finishedAt < $1.finishedAt }) where !contains(completion.activity.id) && !presented.contains(completion.activity.id) {
                let activity = completion.activity
                let endNow = isEnded(activity, roots: roots, ended: ended)
                if closedRoots.contains(activity.turnKey) && !rootsEndedNow.contains(activity.turnKey) { continue }
                if let index = chooseSlot(for: activity, reserved: usedThisRead) {
                    assign(activity, completion: completion, at: index, turnEnded: endNow)
                    usedThisRead.insert(index)
                }
            }
        }
        // Keep the seen-task set bounded; the history retains the actual completed records.
        if presented.count > 8_192 {
            presented = Set(slots.values.map { $0.activity.id })
            presentedRoots = Dictionary(uniqueKeysWithValues: slots.values.map { ($0.activity.id, $0.activity.turnKey) })
        }
        for root in rootsEndedNow {
            for id in presentedRoots.keys.filter({ presentedRoots[$0] == root }) {
                presentedRoots.removeValue(forKey: id)
                presented.remove(id)
            }
        }
    }

    /// Release only the same retired slot that completed its native exit animation.
    public mutating func release(slotID: Int, activityID: String) {
        guard let slot = slots[slotID], slot.turnEnded, slot.activity.id == activityID else { return }
        slots.removeValue(forKey: slotID)
    }

    /// A pressure-driven dismissal retires the completed snapshot, retaining the seen-task history.
    @discardableResult
    public mutating func retireCompleted(slotID: Int, activityID: String) -> Bool {
        guard let slot = slots[slotID], slot.activity.id == activityID, slot.completion != nil else { return false }
        slots.removeValue(forKey: slotID)
        return true
    }

    private func contains(_ id: String) -> Bool { slots.values.contains { $0.activity.id == id } }

    private func isEnded(_ activity: Activity, roots: Set<String>, ended: [ActivityTurnEnd]) -> Bool {
        if closedRoots.contains(activity.turnKey) { return true }
        for boundary in ended {
            if boundary.turn.isRoot && activity.turnKey == boundary.turn.rootID { return true }
            // A child agent's tool windows stay on the root board while the root turn is active.
            if boundary.turn.session == activity.session,
               (activity.turn?.inferred == true || activity.turn?.id == boundary.turn.id || activity.turn == nil),
               !roots.contains(boundary.turn.rootID) { return true }
        }
        return false
    }

    private func chooseSlot(for activity: Activity, reserved: Set<Int>) -> Int? {
        let reusable = slots.values.filter { !$0.isRunning && !reserved.contains($0.id) }
        if let sameTurn = reusable.filter({ $0.activity.turnKey == activity.turnKey && !$0.turnEnded }).min(by: { $0.id < $1.id }) { return sameTurn.id }
        if slots.count < capacity, let empty = (0..<Self.maximumCapacity).first(where: { slots[$0] == nil && !reserved.contains($0) }) { return empty }
        return reusable.min(by: { a, b in
            if a.turnEnded != b.turnEnded { return a.turnEnded }
            return (a.completion?.finishedAt ?? a.activity.began) < (b.completion?.finishedAt ?? b.activity.began)
        })?.id
    }

    private mutating func assign(_ activity: Activity, completion: ActivityCompletion?, at index: Int, turnEnded: Bool) {
        slots[index] = ActivityBoardSlot(id: index, activity: activity, completion: completion, turnEnded: turnEnded)
        presented.insert(activity.id)
        presentedRoots[activity.id] = activity.turnKey
    }

    private static func chronological(_ a: Activity, _ b: Activity) -> Bool {
        if a.began != b.began { return a.began < b.began }
        if a.kind != b.kind { return a.kind == .file }
        return a.id < b.id
    }
}
