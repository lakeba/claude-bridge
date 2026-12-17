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
                    PlanPill(plan: account.plan)
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                if account.plan == .pro {
                    MenuItem("Manage Subscription…") { account.manageSubscription() }
                } else {
                    MenuItem("Upgrade to Pro…") { account.upgrade() }
                }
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

struct PlanPill: View {
    let plan: Plan
    var body: some View {
        Text(plan == .pro ? "Pro" : "Free")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(plan == .pro ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.secondary.opacity(0.2)), in: Capsule())
            .foregroundStyle(plan == .pro ? Color.white : Color.secondary)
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

/// Shown where a Pro feature would be, on the free plan.
struct ProLock: View {
    @Bindable var model: AppModel
    let feature: ProFeature
    var detail: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill").font(.title).foregroundStyle(.secondary)
            Text("\(feature.rawValue) is part of Claude Bridge Pro.").font(.headline).multilineTextAlignment(.center)
            if let detail { Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            switch model.account.state {
            case .signedIn:
                Button("Upgrade to Pro…") { model.account.upgrade() }.buttonStyle(.borderedProminent)
            default:
                HStack {
                    Button("Sign In with Apple…") { model.account.signIn(with: .apple) }
                    Button("Sign In with Google…") { model.account.signIn(with: .google) }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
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
                    Label("Accounts are not set up in this build, so every feature is available.", systemImage: "info.circle")
                    Text("Add SupabaseURL and SupabaseAnonKey to Info.plist to turn on sign-in and Pro (see README → Accounts and Pro).")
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
                            Button("Sign Out") { account.signOut(); model.applyPlan() }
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
                Section("Plan") {
                    HStack {
                        PlanPill(plan: account.plan)
                        if let at = account.planCheckedAt {
                            Text("checked \(at.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Refresh") { Task { await account.refreshPlan(); model.applyPlan() } }
                            .disabled(account.user == nil)
                        if account.plan == .pro {
                            Button("Manage Subscription…") { account.manageSubscription() }
                        } else {
                            Button("Upgrade to Pro…") { account.upgrade() }.disabled(account.user == nil || account.busy)
                        }
                    }
                }
            }
            Section("Pro features") {
                ForEach(ProFeature.allCases, id: \.self) { f in
                    Label(f.rawValue, systemImage: account.allows(f) ? "checkmark.circle.fill" : "lock")
                        .foregroundStyle(account.allows(f) ? Color.primary : Color.secondary)
                }
                Text("Free: the bridge, profiles (Default plus one), updates.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
