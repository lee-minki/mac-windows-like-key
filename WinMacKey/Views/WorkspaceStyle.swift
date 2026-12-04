import SwiftUI

struct WorkspaceIcon: View {
    let symbol: String
    var tint: Color = .teal
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

struct WorkspaceSidebarItems<Item: Identifiable & Hashable>: View {
    let items: [Item]
    let selection: Item?
    let title: KeyPath<Item, String>
    let symbol: KeyPath<Item, String>
    let select: (Item) -> Void

    @FocusState private var focusedItem: Item?

    var body: some View {
        VStack(spacing: 3) {
            ForEach(items) { item in
                let selected = item == selection
                Button { select(item) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item[keyPath: symbol])
                            .frame(width: 20)
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .accessibilityHidden(true)
                        Text(item[keyPath: title])
                            .fontWeight(selected ? .semibold : .regular)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                    .background(selected ? Color.accentColor.opacity(0.14) : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedItem, equals: item)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down,
                          let index = items.firstIndex(of: item) else { return }
                    let next = direction == .up ? index - 1 : index + 1
                    guard items.indices.contains(next) else { return }
                    focusedItem = items[next]
                    select(items[next])
                }
            }
        }
        .padding(.horizontal, 10)
    }
}

struct WorkspaceHeading: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 23, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension View {
    func workspacePanel() -> some View {
        background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.primary.opacity(0.11), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// Displays the Mac's observed input source even when keystrokes are routed to a remote session.
struct InputStatusCard: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        HStack(spacing: 13) {
            VStack(alignment: .leading, spacing: 5) {
                Label("Mac 입력 소스", systemImage: "globe")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.76))
                Text(appState.stateManager.currentSourceName.isEmpty ? "확인 중" : appState.stateManager.currentSourceName)
                    .font(.system(size: 22, weight: .bold))
                    .lineLimit(2)
                    .foregroundStyle(.white)
                if let warning = appState.inputRouteWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(appState.isVdiMode ? "원격 세션에 F16 전달" : (appState.isRemoteMacMode ? "원격 Mac 연결" : "로컬 Mac"))
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.82))
                }
            }
            Spacer(minLength: 8)
            Text(appState.stateManager.currentSourceShortName)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .font(.system(size: 25, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(red: 0.79, green: 1, blue: 0.91))
                .padding(4)
                .frame(width: 54, height: 51)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.31)) }
                .shadow(color: .black.opacity(0.18), radius: 1, y: 2)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 14)
        .background(
            LinearGradient(colors: [Color(red: 0.08, green: 0.15, blue: 0.16),
                                     Color(red: 0.12, green: 0.30, blue: 0.27)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 13)
        )
        .accessibilityElement(children: .combine)
    }
}
