import SwiftUI
import BridgeCore

/// Write to any Claude Code session in any account, and read the replies.
struct MessagesView: View {
    @Bindable var model: AppModel
    @State private var targetID: String?
    @State private var text = ""
    @State private var sending = false
    @State private var result: String?
    @State private var failed = false

    private var sessions: [SessionRecord] {
        model.snapshot.sessions.sorted {
            (model.label(for: $0.accountID), $0.name) < (model.label(for: $1.accountID), $1.name)
        }
    }
    private var target: SessionRecord? { sessions.first { $0.id == targetID } }

    var body: some View {
        if model.account.allows(.messages) { content } else {
            ProLock(model: model, feature: .messages,
                    detail: "Write to any Claude Code session in any account, and get its replies here.")
                .frame(width: 520, height: 300)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Message a session").font(.title3.weight(.semibold))
            Picker("To", selection: $targetID) {
                Text("Choose a session").tag(String?.none)
                ForEach(model.config.accounts.filter(\.enabled)) { account in
                    let list = sessions.filter { $0.accountID == account.id }
                    if !list.isEmpty {
                        Section(account.label) {
                            ForEach(list) { s in Text(s.name).tag(Optional(s.id)) }
                        }
                    }
                }
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(height: 110)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                if let result {
                    Label(result, systemImage: failed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(failed ? .red : .green).lineLimit(2)
                }
                Spacer()
                Button("Send") { send() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(target == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
            }
            Text("The session sees your message as coming from \"\(model.config.bridgeName)\". Its reply comes back here, and as a notification.")
                .font(.caption).foregroundStyle(.secondary)

            Divider()

            HStack {
                Text("Replies").font(.headline)
                Spacer()
                Text("\(model.snapshot.inbox.count)").foregroundStyle(.secondary)
            }
            if model.snapshot.inbox.isEmpty {
                Text("No replies yet.").font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                List(model.snapshot.inbox) { m in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(m.from).font(.callout.weight(.semibold))
                            Text(m.account).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(m.date, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(m.text).font(.callout).textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
                .frame(minHeight: 160)
            }
        }
        .padding(20)
        .frame(width: 520, height: 560)
        .onAppear { model.markInboxRead() }
        .onChange(of: model.snapshot.inbox.count) { model.markInboxRead() }
    }

    private func send() {
        guard let target else { return }
        sending = true
        result = nil
        model.send(to: target, text: text) { error in
            sending = false
            failed = error != nil
            result = error ?? "Sent to \(target.name)."
            if error == nil { text = "" }
        }
    }
}

/// The profile's colour, as claude-multiprofile names them; profiles without one get a stable pick.
enum ProfileColor {
    static let palette: [String: Color] = [
        "orange": .orange, "red": .red, "yellow": .yellow, "green": .green,
        "teal": .teal, "blue": .blue, "purple": .purple, "pink": .pink,
    ]
    static let order = ["blue", "green", "purple", "orange", "teal", "pink", "red", "yellow"]

    static func color(for p: ClaudeProfile) -> Color {
        if p.isDefault { return .gray }
        if let c = p.desktop?.color, let col = palette[c] { return col }
        let sum = p.name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[order[sum % order.count]]!
    }
}

/// A row of colour swatches: "none" plus claude-multiprofile's eight colours.
struct ColorSwatches: View {
    @Binding var selection: String?
    var body: some View {
        HStack(spacing: 7) {
            swatch(nil)
            ForEach(ProfileColors.hues, id: \.name) { swatch($0.name) }
        }
    }
    private func swatch(_ name: String?) -> some View {
        let selected = selection == name
        return Button { selection = name } label: {
            ZStack {
                if let name, let c = ProfileColor.palette[name] {
                    Circle().fill(c.gradient)
                } else {
                    Circle().fill(Color.secondary.opacity(0.15))
                    Image(systemName: "nosign").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 20, height: 20)
            .overlay(Circle().stroke(selected ? Color.primary : Color.clear, lineWidth: 2).padding(-3))
        }
        .buttonStyle(.plain)
        .help(name?.capitalized ?? "Standard Claude icon")
    }
}

struct ProfileBadge: View {
    let profile: ClaudeProfile
    var account: AccountInfo? = nil
    var photo: NSImage? = nil
    var size: CGFloat = 22
    var body: some View {
        ZStack {
            if let photo {
                Image(nsImage: photo).resizable().scaledToFill()
            } else {
                Circle().fill(ProfileColor.color(for: profile).gradient)
                Text(account?.initials ?? (profile.isDefault ? "D" : String(profile.name.prefix(1)).uppercased()))
                    .font(.system(size: size * ((account?.initials?.count ?? 1) > 1 ? 0.42 : 0.5), weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .help(account.map { [$0.fullName ?? $0.displayName, $0.email].compactMap { $0 }.joined(separator: "\n") } ?? profile.displayName)
    }
}
