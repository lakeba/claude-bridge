import SwiftUI
import BridgeCore

/// The account row at the top of the menu, as Tailscale shows its signed-in user.
struct MenuAccountSection: View {
    @Bindable var model: AppModel
    var account: AccountService { model.account }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch account.state {
            case .signedIn(let user):
                HStack(spacing: 10) {
                    AccountAvatar(user: user, image: account.avatar, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(user.name ?? user.email ?? "Signed in")
                        if let email = user.email, user.name != nil { Text(email).foregroundStyle(.secondary) }
                    }
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
            case .signingIn:
                Label("Signing in…", systemImage: "person.crop.circle.badge.clock")
                    .padding(.horizontal, 10).padding(.vertical, 4)
            case .signedOut, .failed:
                MenuItem("Sign In with Apple…") { account.signIn(with: .apple) }
                MenuItem("Sign In with Google…") { account.signIn(with: .google) }
                if case .failed(let message) = account.state {
                    Text(message).font(.callout).foregroundStyle(.red).padding(.horizontal, 10).lineLimit(2)
                }
            }
        }
    }
}

struct AccountAvatar: View {
    let user: BridgeUser
    let image: NSImage?
    var size: CGFloat = 32
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Circle().fill(Color.accentColor.gradient)
                Text(initials).font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
    private var initials: String {
        let words = (user.name ?? user.email ?? "?").split(separator: " ")
        return words.prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

/// Settings → Account.
struct AccountTab: View {
    @Bindable var model: AppModel
    var account: AccountService { model.account }

    var body: some View {
        Form {
            if !Backend.isConfigured {
                Section {
                    Label("Sign-in is not set up in this build.", systemImage: "info.circle")
                    Text("It is optional: add SupabaseURL and SupabaseAnonKey to Info.plist to turn it on (see docs/GUIDE.md → Accounts).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Section("Account") {
                    switch account.state {
                    case .signedIn(let user):
                        HStack(spacing: 12) {
                            AccountAvatar(user: user, image: account.avatar, size: 44)
                            VStack(alignment: .leading) {
                                Text(user.name ?? user.email ?? "Signed in").font(.headline)
                                if let e = user.email { Text(e).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button("Sign Out") { account.signOut() }
                        }
                    case .signingIn:
                        Text("Signing in… finish in your browser.")
                    case .signedOut, .failed:
                        HStack {
                            Button("Sign In with Apple…") { account.signIn(with: .apple) }
                            Button("Sign In with Google…") { account.signIn(with: .google) }
                        }
                        if case .failed(let m) = account.state { Text(m).foregroundStyle(.red).font(.caption) }
                    }
                }
            }
            Section {
                Text("Signing in is optional. It only tells the project which Macs and versions use Claude Bridge; every feature works without it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
