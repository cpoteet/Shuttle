import ShuttleCore

nonisolated struct ChecklistRows: Equatable {
    enum Mark: Equatable {
        case pending, running, stalled, done, other(String)

        var spoken: String {
            switch self {
            case .done: "Done"
            case .running: "In progress"
            case .pending: "Not started"
            case .stalled: "Not updated"
            case .other(let raw): raw.isEmpty ? "Not started" : raw
            }
        }
    }

    struct Row: Equatable, Identifiable {
        let id: String
        let title: String
        let mark: Mark
    }

    let rows: [Row]
    let progress: String
    let closingLine: String?

    init(_ checklist: Checklist, isWorking: Bool) {
        rows = checklist.items.map { item in
            let mark: Mark = switch item.status {
            case .done: .done
            case .active: isWorking ? .running : .stalled
            case .pending: .pending
            case .other(let raw): .other(raw)
            }
            let title = mark == .running ? item.activeTitle ?? item.title : item.title
            return Row(id: item.id, title: title, mark: mark)
        }
        let done = rows.count { $0.mark == .done }
        let open = rows.count - done
        progress = "\(done) of \(rows.count)"
        closingLine = isWorking || open == 0 ? nil : "\(open) \(open == 1 ? "step" : "steps") not updated"
    }
}
