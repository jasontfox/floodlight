import Foundation

enum InspectorSection: Hashable {
    case overview, files, trackers, peers, metadata, storage, options, pieces, additional

    var refreshesWithMore: Bool {
        self == .metadata || self == .trackers || self == .pieces
    }
}

struct InspectorField: Identifiable, Equatable {
    let id: String
    let label: String
    let value: String
    let spokenValue: String

    init(id: String, label: String, value: String, spokenValue: String? = nil) {
        self.id = id
        self.label = label
        self.value = value
        self.spokenValue = spokenValue ?? value
    }
}

enum InspectorFormat {
    static let unavailable = "Unavailable"
    static let unavailableReading = "—"
    static let waitingForMetadata = "Waiting for metadata"

    private static let byteUnits = [
        "B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"
    ]
    private static let spokenByteUnits = [
        "bytes", "kibibytes", "mebibytes", "gibibytes", "tebibytes", "pebibytes", "exbibytes"
    ]

    static func bytes(_ value: Int64?) -> String {
        guard let value, value >= 0 else { return unavailable }
        var amount = Double(value)
        var unit = 0
        while amount >= 1024, unit < byteUnits.count - 1 {
            amount /= 1024
            unit += 1
        }
        return "\(decimal(amount)) \(byteUnits[unit])"
    }

    static func spokenBytes(_ reading: String) -> String {
        guard let separator = reading.lastIndex(of: " "),
              let unit = byteUnits.firstIndex(of: String(reading[reading.index(after: separator)...])) else {
            return reading
        }
        return "\(reading[..<separator]) \(spokenByteUnits[unit])"
    }

    static func rate(_ value: Int64?) -> String {
        guard let value, value >= 0 else { return unavailable }
        return bytes(value) + "/s"
    }

    static func percent(_ value: Double?) -> String {
        guard let fraction = progressFraction(value) else { return unavailable }
        return fraction.formatted(.percent.precision(.fractionLength(0...1)))
    }

    static func progressFraction(_ progress: Double?) -> Double? {
        guard let progress, (0...100).contains(progress) else { return nil }
        return progress / 100
    }

    static func summaryMessage(_ message: String?) -> String? {
        guard let message else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare("OK") != .orderedSame else { return nil }
        return message
    }

    static func priority(_ value: Int?, isDirectory: Bool = true) -> String {
        switch value {
        case 0: "Skip"
        case 1: "Low"
        case 4: "Normal"
        case 7: "High"
        case 9 where isDirectory: "Mixed"
        case let value?: value.formatted()
        case nil: unavailable
        }
    }

    static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    static func duration(_ seconds: Double, unitsStyle: DateComponentsFormatter.UnitsStyle = .abbreviated) -> String? {
        guard seconds >= 0, seconds < Double(Int64.max) else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = unitsStyle
        return formatter.string(from: seconds.rounded(.down))
    }
}

struct InspectorCompletion {
    let amount: String?
    let progress: Double?

    var fraction: Double? { InspectorFormat.progressFraction(progress) }

    var text: String {
        let amount = amount ?? InspectorFormat.unavailableReading
        let percent = fraction == nil ? InspectorFormat.unavailableReading : InspectorFormat.percent(progress)
        return "\(amount) (\(percent))"
    }

    var accessibilityValue: String {
        let amount = amount.map(InspectorFormat.spokenBytes) ?? InspectorFormat.unavailable
        return "\(amount), \(InspectorFormat.percent(progress))"
    }
}

extension TorrentJSON {
    var inspectorObject: [String: TorrentJSON]? {
        if case .object(let object) = self { object } else { nil }
    }

    var inspectorArray: [TorrentJSON]? {
        if case .array(let array) = self { array } else { nil }
    }

    var inspectorString: String? {
        if case .string(let string) = self { string } else { nil }
    }

    var inspectorText: String? {
        guard let string = inspectorString, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return string
    }

    var inspectorInteger: Int64? {
        switch self {
        case .integer(let integer): integer
        case .number(let number): Int64(exactly: number)
        default: nil
        }
    }

    var inspectorNumber: Double? {
        switch self {
        case .integer(let integer): Double(integer)
        case .number(let number) where number.isFinite: number
        default: nil
        }
    }

    var inspectorBool: Bool? {
        if case .bool(let flag) = self { flag } else { nil }
    }

    var inspectorFractionPercent: Double? {
        guard let fraction = inspectorNumber, (0...1).contains(fraction) else { return nil }
        return fraction * 100
    }

    var inspectorNonnegativeInteger: Int64? {
        guard let number = inspectorInteger, number >= 0 else { return nil }
        return number
    }
}

enum InspectorMetadata: Equatable {
    case waiting, available, unknown

    static let keys = ["num_files", "num_pieces", "piece_length", "total_size"]

    init(_ raw: [String: TorrentJSON]) {
        let counts = Self.keys.compactMap { raw[$0]?.inspectorNonnegativeInteger }
        if counts.contains(where: { $0 > 0 }) {
            self = .available
        } else {
            self = counts.count == Self.keys.count ? .waiting : .unknown
        }
    }
}

struct InspectorScalar {
    enum Format {
        case text, optionalText(String), bool, bytes, rate, percent, eta, ratio, decimal
        case count, reportedCount, queue, date, duration, elapsed, limit, speedLimit, storageMode

        func render(_ value: TorrentJSON) -> String? {
            switch self {
            case .text:
                return value.inspectorText
            case .optionalText(let empty):
                guard value.inspectorString != nil else { return nil }
                return value.inspectorText ?? empty
            case .bool:
                return value.inspectorBool.map { $0 ? "Yes" : "No" }
            case .bytes:
                return value.inspectorNonnegativeInteger.map { InspectorFormat.bytes($0) }
            case .rate:
                return value.inspectorNonnegativeInteger.map { InspectorFormat.rate($0) }
            case .percent:
                guard let number = value.inspectorNumber, (0...100).contains(number) else { return nil }
                return InspectorFormat.percent(number)
            case .eta, .duration, .elapsed:
                guard let number = value.inspectorNumber else { return nil }
                switch self {
                case .eta where number <= 0: return "No estimate"
                case .elapsed where number == -1: return "Not recorded"
                default: return InspectorFormat.duration(number)
                }
            case .ratio, .decimal:
                guard let number = value.inspectorNumber else { return nil }
                if case .ratio = self, number == -1 { return "∞" }
                return number >= 0 ? InspectorFormat.decimal(number) : nil
            case .queue:
                guard let index = value.inspectorInteger else { return nil }
                return index < 0 ? "Not queued" : (UInt64(index) + 1).formatted()
            case .date:
                guard let seconds = value.inspectorNumber else { return nil }
                if seconds <= 0 { return "Not recorded" }
                guard seconds < 253_402_300_800 else { return nil }
                return Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .shortened)
            case .count:
                return value.inspectorNonnegativeInteger?.formatted()
            case .reportedCount:
                return value.inspectorInteger.map { $0 < 0 ? "Unknown" : $0.formatted() }
            case .limit:
                return value.inspectorInteger.map { $0 < 0 ? "Unlimited" : $0.formatted() }
            case .speedLimit:
                return value.inspectorNumber.map { $0 < 0 ? "Unlimited" : InspectorFormat.decimal($0) + " KiB/s" }
            case .storageMode:
                guard let mode = value.inspectorText else { return nil }
                switch mode {
                case "sparse": return "Sparse"
                case "allocate": return "Allocate"
                default: return mode
                }
            }
        }
    }

    let key: String
    let label: String
    let format: Format
    let alias: String?
    let needsMetadata: Bool

    init(_ key: String, _ label: String, _ format: Format, alias: String? = nil, needsMetadata: Bool = false) {
        self.key = key
        self.label = label
        self.format = format
        self.alias = alias
        self.needsMetadata = needsMetadata
    }

    func value(in raw: [String: TorrentJSON]) -> TorrentJSON? {
        if let canonical = raw[key], format.render(canonical) != nil { return canonical }
        return alias.flatMap { raw[$0] }
    }

    func row(in raw: [String: TorrentJSON], metadata: InspectorMetadata) -> InspectorField {
        let value = value(in: raw)
        let display = needsMetadata && metadata == .waiting
            ? InspectorFormat.waitingForMetadata
            : value.flatMap(format.render) ?? InspectorFormat.unavailable
        let spokenValue = switch format {
        case .rate where display.hasSuffix("/s"):
            InspectorFormat.spokenBytes(String(display.dropLast(2))) + " per second"
        case .eta:
            value?.inspectorNumber.flatMap { seconds in
                seconds > 0 ? InspectorFormat.duration(seconds, unitsStyle: .full) : nil
            } ?? display
        default:
            display
        }
        return InspectorField(id: key, label: label, value: display, spokenValue: spokenValue)
    }
}

enum TorrentInspectorContent {
    static let summary: [InspectorScalar] = [
        .init("message", "Status message", .text),
        .init("progress", "Progress", .percent),
        .init("download_payload_rate", "Download", .rate),
        .init("upload_payload_rate", "Upload", .rate),
        .init("eta", "ETA", .eta)
    ]

    static let overview: [InspectorScalar] = [
        .init("total_done", "Data present", .bytes),
        .init("total_wanted", "Data wanted", .bytes),
        .init("total_remaining", "Data remaining", .bytes),
        .init("total_uploaded", "Lifetime uploaded", .bytes),
        .init("all_time_download", "Lifetime downloaded", .bytes),
        .init("total_payload_download", "Session payload downloaded", .bytes),
        .init("total_payload_upload", "Session payload uploaded", .bytes),
        .init("ratio", "Share ratio", .ratio),
        .init("distributed_copies", "Available copies", .decimal),
        .init("seed_rank", "Seed rank", .count),
        .init("queue", "Queue position", .queue),
        .init("is_finished", "Finished", .bool),
        .init("is_seed", "Seeding", .bool),
        .init("paused", "Paused", .bool),
        .init("time_added", "Added", .date),
        .init("completed_time", "Completed", .date),
        .init("last_seen_complete", "Last seen complete", .date),
        .init("active_time", "Active time", .duration),
        .init("seeding_time", "Seeding time", .duration),
        .init("finished_time", "Time spent finished", .duration),
        .init("time_since_download", "Since last download", .elapsed),
        .init("time_since_upload", "Since last upload", .elapsed),
        .init("time_since_transfer", "Since last transfer", .elapsed)
    ]

    static let metadata: [InspectorScalar] = [
        .init("comment", "Comment", .optionalText("None supplied"), needsMetadata: true),
        .init("creator", "Creator", .optionalText("None supplied"), needsMetadata: true),
        .init("num_files", "File count", .count, needsMetadata: true),
        .init("total_size", "Total size", .bytes, needsMetadata: true),
        .init("private", "Private", .bool, needsMetadata: true),
        .init("owner", "Owner", .text),
        .init("shared", "Shared", .bool)
    ]

    static let storage: [InspectorScalar] = [
        .init("download_location", "Download location", .text, alias: "save_path"),
        .init("storage_mode", "Storage mode", .storageMode),
        .init("move_completed", "Move when complete", .bool, alias: "move_on_completed"),
        .init("move_completed_path", "Move destination", .text, alias: "move_on_completed_path")
    ]

    static let optionGroups: [(title: String, fields: [InspectorScalar])] = [
        (String(localized: "Speed limits"), [
            .init("max_download_speed", "Download speed limit", .speedLimit),
            .init("max_upload_speed", "Upload speed limit", .speedLimit)
        ]),
        (String(localized: "Connections"), [
            .init("max_connections", "Connection limit", .limit),
            .init("max_upload_slots", "Upload slot limit", .limit)
        ]),
        (String(localized: "Download behavior"), [
            .init("sequential_download", "Sequential download", .bool),
            .init("prioritize_first_last_pieces", "Prioritize first and last pieces", .bool, alias: "prioritize_first_last")
        ]),
        (String(localized: "Queue"), [
            .init("auto_managed", "Auto-managed", .bool, alias: "is_auto_managed")
        ]),
        (String(localized: "Seeding"), [
            .init("stop_at_ratio", "Stop at ratio", .bool),
            .init("stop_ratio", "Stop ratio threshold", .decimal),
            .init("remove_at_ratio", "Remove at ratio", .bool),
            .init("super_seeding", "Super seeding", .bool),
            .init("seed_mode", "Seed mode", .bool)
        ])
    ]

    static let options = optionGroups.flatMap { $0.fields }

    static let trackers: [InspectorScalar] = [
        .init("tracker", "Current tracker", .optionalText("None reported")),
        .init("tracker_host", "Tracker host", .optionalText("None reported")),
        .init("tracker_status", "Tracker status", .text),
        .init("next_announce", "Next announce", .duration)
    ]

    static let peers: [InspectorScalar] = [
        .init("num_seeds", "Connected seeds", .count),
        .init("total_seeds", "Reported seeds", .reportedCount),
        .init("num_peers", "Connected peers", .count),
        .init("total_peers", "Reported peers", .reportedCount),
        .init("seeds_peers_ratio", "Seeds-to-peers ratio", .ratio)
    ]

    static let pieces: [InspectorScalar] = [
        .init("num_pieces", "Piece count", .count, needsMetadata: true),
        .init("piece_length", "Piece size", .bytes, needsMetadata: true)
    ]

    static let scalarFields = summary + overview + metadata + storage + options + trackers + peers + pieces
    static let identity = [
        InspectorScalar("name", "Name", .text), .init("state", "State", .text), .init("hash", "Info hash", .text)
    ]
    static let overviewKeys = keys(for: identity + scalarFields)

    static func keys(for fields: [InspectorScalar]) -> [String] {
        fields.flatMap { field in [field.key] + (field.alias.map { [$0] } ?? []) }
    }

    static func fields(for section: InspectorSection) -> [InspectorScalar] {
        switch section {
        case .overview: overview
        case .trackers: trackers
        case .peers: peers
        case .metadata: metadata
        case .storage: storage
        case .options: options
        case .pieces: pieces
        case .files, .additional: []
        }
    }

    static func additionalFields(in raw: [String: TorrentJSON]) -> [String: TorrentJSON] {
        var additional = raw
        let metadata = InspectorMetadata(raw)
        for field in identity + scalarFields {
            let canonical = raw[field.key]
            if let canonical, field.format.render(canonical) != nil,
               !field.needsMetadata || metadata != .waiting {
                additional.removeValue(forKey: field.key)
            }
            if let alias = field.alias, let value = raw[alias], field.format.render(value) != nil,
               canonical == value || canonical.flatMap(field.format.render) == nil {
                additional.removeValue(forKey: alias)
            }
        }

        // Remove only collections whose entries the corresponding renderer can represent.
        for key in ["files", "orig_files", "file_progress", "file_priorities", "trackers", "peers", "pieces"] {
            if let value = raw[key], representsCollection(key, value: value, raw: raw) {
                additional.removeValue(forKey: key)
            }
        }
        return additional
    }

    private static func representsCollection(_ key: String, value: TorrentJSON, raw: [String: TorrentJSON]) -> Bool {
        if key == "pieces", case .null = value {
            return raw["is_seed"]?.inspectorBool == true || InspectorMetadata(raw) == .waiting
        }
        guard let entries = value.inspectorArray else { return false }
        switch key {
        case "pieces", "file_priorities":
            return entries.allSatisfy { $0.inspectorInteger.flatMap(Int.init(exactly:)) != nil }
        case "file_progress":
            return entries.allSatisfy { $0.inspectorFractionPercent != nil }
        case "files", "orig_files":
            return entries.allSatisfy {
                guard let file = $0.inspectorObject else { return false }
                return file["path"]?.inspectorText != nil && file["index"]?.inspectorNonnegativeInteger != nil
                    && file["size"]?.inspectorNonnegativeInteger != nil && file["offset"]?.inspectorNonnegativeInteger != nil
            }
        case "trackers":
            return entries.allSatisfy {
                guard let tracker = $0.inspectorObject else { return false }
                return tracker["url"]?.inspectorText != nil && tracker["tier"]?.inspectorNonnegativeInteger != nil
            }
        case "peers":
            return entries.allSatisfy {
                guard let peer = $0.inspectorObject else { return false }
                return peer["ip"]?.inspectorText != nil && peer["progress"]?.inspectorFractionPercent != nil
                    && peer["down_speed"]?.inspectorNonnegativeInteger != nil && peer["up_speed"]?.inspectorNonnegativeInteger != nil
                    && peer["client"]?.inspectorString != nil && peer["country"]?.inspectorString != nil
                    && InspectorPeer.seedFlag(peer["seed"]) != nil
            }
        default:
            return false
        }
    }
}

struct InspectorFile: Identifiable, Equatable {
    let name: String
    let path: String
    var index: Int? = nil
    var size: Int64? = nil
    var progress: Double? = nil
    var priority: Int? = nil
    var offset: Int64? = nil
    var originalPath: String? = nil
    var children: [InspectorFile]? = nil

    var id: String {
        if let index { return "file-\(index)" }
        return "\(children == nil ? "file" : "directory")-\(path)"
    }

    static func webTree(_ result: TorrentJSON) -> [InspectorFile]? {
        guard let root = result.inspectorObject, let contents = root["contents"]?.inspectorObject else { return nil }
        return webChildren(contents, parentPath: "")
    }

    private static func webChildren(
        _ contents: [String: TorrentJSON], parentPath: String
    ) -> [InspectorFile]? {
        var files: [InspectorFile] = []
        for name in contents.keys.sorted() {
            guard !name.isEmpty, let raw = contents[name]?.inspectorObject else { return nil }
            let path = raw["path"]?.inspectorText ?? (parentPath.isEmpty ? name : parentPath + "/" + name)
            var file = InspectorFile(name: name, path: path)
            file.size = raw["size"]?.inspectorNonnegativeInteger
            file.progress = raw["progress"]?.inspectorFractionPercent
            file.priority = raw["priority"]?.inspectorInteger.flatMap(Int.init(exactly:))
            switch raw["type"]?.inspectorString {
            case "dir":
                guard let contents = raw["contents"]?.inspectorObject,
                      let children = webChildren(contents, parentPath: path) else { return nil }
                file.children = children
                // Deluge Web reports 100 for directories whose files have no bytes.
                if file.size == 0, raw["progress"]?.inspectorNumber == 100 { file.progress = 100 }
            case "file":
                file.index = raw["index"]?.inspectorNonnegativeInteger.flatMap(Int.init(exactly:))
                file.offset = raw["offset"]?.inspectorNonnegativeInteger
            default:
                return nil
            }
            files.append(file)
        }
        return files
    }

    func addingOriginalPaths(_ paths: [Int: String]) -> InspectorFile {
        var file = self
        file.originalPath = index.flatMap { paths[$0] }
        file.children = children?.map { $0.addingOriginalPaths(paths) }
        return file
    }

    static func originalPaths(_ value: TorrentJSON?) -> [Int: String] {
        var paths: [Int: String] = [:]
        for entry in value?.inspectorArray ?? [] {
            guard let record = entry.inspectorObject, let path = record["path"]?.inspectorText,
                  let index = record["index"]?.inspectorNonnegativeInteger.flatMap(Int.init(exactly:)) else { continue }
            paths[index] = path
        }
        return paths
    }

    static func coreTree(_ status: [String: TorrentJSON]) -> [InspectorFile]? {
        guard let entries = status["files"]?.inspectorArray else { return nil }
        let progress = status["file_progress"]?.inspectorArray ?? []
        let priorities = status["file_priorities"]?.inspectorArray ?? []
        let originals = originalPaths(status["orig_files"])
        let files = entries.compactMap { entry -> InspectorFile? in
            guard let raw = entry.inspectorObject, let path = raw["path"]?.inspectorText,
                  let name = path.split(separator: "/").last else { return nil }
            let index = raw["index"]?.inspectorNonnegativeInteger.flatMap(Int.init(exactly:))
            let percent = index.flatMap { progress.indices.contains($0) ? progress[$0].inspectorFractionPercent : nil }
            let priority = index.flatMap { priorities.indices.contains($0) ? priorities[$0].inspectorInteger : nil }
            return InspectorFile(
                name: String(name), path: path, index: index, size: raw["size"]?.inspectorNonnegativeInteger,
                progress: percent, priority: priority.flatMap(Int.init(exactly:)),
                offset: raw["offset"]?.inspectorNonnegativeInteger, originalPath: index.flatMap { originals[$0] }
            )
        }
        guard files.count == entries.count else { return nil }
        let paths = files.map { file in (file, file.path.split(separator: "/")[...]) }
        return coreChildren(paths, parent: "")
    }

    private static func coreChildren(
        _ paths: [(InspectorFile, ArraySlice<Substring>)], parent: String
    ) -> [InspectorFile] {
        var leaves: [InspectorFile] = []
        var groups: [String: [(InspectorFile, ArraySlice<Substring>)]] = [:]
        for (file, path) in paths {
            if path.count > 1, let directory = path.first {
                groups[String(directory), default: []].append((file, path.dropFirst()))
            } else {
                leaves.append(file)
            }
        }
        for name in groups.keys.sorted() {
            let path = parent.isEmpty ? name : parent + "/" + name
            guard let group = groups[name] else { continue }
            let children = coreChildren(group, parent: path)
            leaves.append(directory(name, path: path, children: children))
        }
        return leaves.sorted { $0.name < $1.name }
    }

    private static func directory(_ name: String, path: String, children: [InspectorFile]) -> InspectorFile {
        let sizes = children.compactMap(\.size)
        var size: Int64? = sizes.count == children.count ? 0 : nil
        for childSize in sizes {
            guard let confirmedSize = size else { break }
            let sum = confirmedSize.addingReportingOverflow(childSize)
            size = sum.overflow ? nil : sum.partialValue
        }

        var progress: Double?
        if let size, size > 0, children.allSatisfy({ $0.progress != nil || $0.size == 0 }) {
            let weighted = children.reduce(0.0) { total, child in
                total + Double(child.size ?? 0) / Double(size) * (child.progress ?? 0)
            }
            progress = min(weighted, 100)
        } else if size == 0 {
            progress = 100
        }

        let priorities = Set(children.compactMap(\.priority))
        let priority = priorities.count > 1 ? 9 : children.allSatisfy { $0.priority != nil } ? priorities.first : nil
        return InspectorFile(name: name, path: path, size: size, progress: progress, priority: priority, children: children)
    }
}

struct InspectorTracker: Identifiable, Equatable {
    let id: Int
    let url: String
    let tier: Int?
    let isCurrent: Bool

    static func list(_ value: TorrentJSON?, current: String?) -> [Self]? {
        guard let entries = value?.inspectorArray else { return nil }
        let trackers = entries.enumerated().compactMap { index, entry -> Self? in
            guard let raw = entry.inspectorObject, let url = raw["url"]?.inspectorText else { return nil }
            return Self(id: index, url: url, tier: raw["tier"]?.inspectorNonnegativeInteger.flatMap(Int.init(exactly:)), isCurrent: current == url)
        }
        return trackers.count == entries.count ? trackers : nil
    }
}

struct InspectorPeer: Identifiable, Equatable {
    let id: Int
    let endpoint: String
    let client: String?
    let country: String?
    let downloadRate: Int64?
    let uploadRate: Int64?
    let progress: Double?
    let isSeed: Bool?

    static func seedFlag(_ value: TorrentJSON?) -> Bool? {
        value?.inspectorBool ?? value?.inspectorNonnegativeInteger.map { $0 != 0 }
    }

    static func list(_ value: TorrentJSON?) -> [Self]? {
        guard let entries = value?.inspectorArray else { return nil }
        let peers = entries.enumerated().compactMap { index, entry -> Self? in
            guard let raw = entry.inspectorObject, let endpoint = raw["ip"]?.inspectorText else { return nil }
            return Self(
                id: index, endpoint: endpoint, client: raw["client"]?.inspectorText, country: raw["country"]?.inspectorText,
                downloadRate: raw["down_speed"]?.inspectorNonnegativeInteger,
                uploadRate: raw["up_speed"]?.inspectorNonnegativeInteger, progress: raw["progress"]?.inspectorFractionPercent,
                isSeed: seedFlag(raw["seed"])
            )
        }
        return peers.count == entries.count ? peers : nil
    }
}
