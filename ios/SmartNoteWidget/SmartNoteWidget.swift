import SwiftUI
import WidgetKit

private let appGroupId = "group.com.shradharathod.smartnotes"
private let snapshotKey = "widget_snapshot"
private let accent = Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255)

// MARK: - Data

struct WidgetNote: Identifiable {
    let id: String
    let title: String
    let locked: Bool
}

struct SmartNoteEntry: TimelineEntry {
    let date: Date
    let signedIn: Bool
    let notes: [WidgetNote]
}

/// Reads the small JSON snapshot the Flutter app writes into the shared App Group.
/// Anything missing or unreadable becomes the safe "signed out / empty" state.
enum SnapshotReader {
    static func read() -> SmartNoteEntry {
        guard
            let defaults = UserDefaults(suiteName: appGroupId),
            let raw = defaults.string(forKey: snapshotKey),
            let data = raw.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return SmartNoteEntry(date: Date(), signedIn: false, notes: [])
        }

        let signedIn = json["signedIn"] as? Bool ?? false
        let items = json["notes"] as? [[String: Any]] ?? []
        let notes = items.prefix(3).compactMap { item -> WidgetNote? in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            return WidgetNote(
                id: id,
                title: item["title"] as? String ?? "",
                locked: item["locked"] as? Bool ?? false
            )
        }
        return SmartNoteEntry(date: Date(), signedIn: signedIn, notes: Array(notes))
    }
}

// MARK: - Links (the `homeWidget` marker is how the Flutter plugin recognises them)

private let newNoteURL = URL(string: "smartnotes://new-note?homeWidget")!

private func noteURL(_ id: String) -> URL {
    let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    return URL(string: "smartnotes://note/\(encoded)?homeWidget") ?? newNoteURL
}

// MARK: - Timeline

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> SmartNoteEntry {
        SmartNoteEntry(
            date: Date(),
            signedIn: true,
            notes: [
                WidgetNote(id: "1", title: "Meeting notes", locked: false),
                WidgetNote(id: "2", title: "Shopping list", locked: false),
                WidgetNote(id: "3", title: "Ideas", locked: false),
            ]
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (SmartNoteEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : SnapshotReader.read())
    }

    // The app asks WidgetKit to reload whenever notes change, so there is no
    // polling: the single entry stays until the app says otherwise.
    func getTimeline(in context: Context, completion: @escaping (Timeline<SmartNoteEntry>) -> Void) {
        completion(Timeline(entries: [SnapshotReader.read()], policy: .never))
    }
}

// MARK: - Views

private extension View {
    @ViewBuilder
    func widgetBackground() -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { Color(UIColor.systemBackground) }
        } else {
            background(Color(UIColor.systemBackground))
        }
    }
}

private struct BrandHeader: View {
    var body: some View {
        HStack(spacing: 6) {
            Image("Logo")
                .resizable()
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            Text("SmartNotes")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(accent)
                .lineLimit(1)
        }
    }
}

private struct PlusButton: View {
    let size: CGFloat
    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(accent))
    }
}

private struct NoteTitle: View {
    let note: WidgetNote
    let font: Font

    var body: some View {
        HStack(spacing: 5) {
            if note.locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Text(note.title)
                .font(font)
                .foregroundColor(note.locked ? .secondary : .primary)
                .lineLimit(1)
                .privacySensitive()
        }
    }
}

private func emptyMessage(_ entry: SmartNoteEntry) -> String {
    entry.signedIn ? "No notes yet. Tap + to write one." : "Open SmartNotes to sign in."
}

struct SmallWidgetView: View {
    let entry: SmartNoteEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                BrandHeader()
                Spacer(minLength: 4)
                PlusButton(size: 26)
            }
            if let first = entry.notes.first {
                Text(first.locked ? WidgetStrings.locked : first.title)
                    .font(.system(size: 14))
                    .foregroundColor(first.locked ? .secondary : .primary)
                    .lineLimit(3)
                    .privacySensitive()
            } else {
                Text(emptyMessage(entry))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .widgetBackground()
        // A small widget has a single tap target, so the whole widget is Quick Add.
        .widgetURL(newNoteURL)
    }
}

struct MediumWidgetView: View {
    let entry: SmartNoteEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                BrandHeader()
                Spacer()
                Link(destination: newNoteURL) { PlusButton(size: 26) }
            }
            if entry.notes.isEmpty {
                Link(destination: entry.signedIn ? newNoteURL : URL(string: "smartnotes://open?homeWidget")!) {
                    Text(emptyMessage(entry))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ForEach(entry.notes) { note in
                    Link(destination: noteURL(note.id)) {
                        NoteTitle(note: note, font: .system(size: 13))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(accent.opacity(0.14))
                            )
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .widgetBackground()
    }
}

private enum WidgetStrings {
    static let locked = "Locked note"
}

struct SmartNoteWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SmartNoteEntry

    var body: some View {
        switch family {
        case .systemMedium:
            MediumWidgetView(entry: entry)
        default:
            SmallWidgetView(entry: entry)
        }
    }
}

// MARK: - Widget

struct SmartNoteWidget: Widget {
    // Must match kIosWidgetKind in lib/services/widget_service.dart.
    let kind = "SmartNoteWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            SmartNoteWidgetView(entry: entry)
        }
        .configurationDisplayName("SmartNotes")
        .description("Quick add and your latest notes.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct SmartNoteWidgetBundle: WidgetBundle {
    var body: some Widget {
        SmartNoteWidget()
    }
}
