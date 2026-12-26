import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The icon editor's Image tab (#133, #1583): Choose File… (when the app has one), the image in use when it wasn't found in
/// the project, then what the daemon found there, best first. Opening the tab starts the search. Ids:
/// `icon-picker-choose-image`, `icon-picker-own`, `icon-picker-candidate-<n>`, `icon-picker-nothing-found`, `icon-picker-retry`.
public struct ProjectImageGrid: View {
    private let project: Project
    private let icons: ProjectIconCache?
    private let flow: IconPickerFlow
    private let chooseFile: (() -> Void)?
    private let search: () -> Void
    private let onPick: (IconCandidate) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let columnCount = 3

    public init(
        project: Project, icons: ProjectIconCache?, flow: IconPickerFlow, chooseFile: (() -> Void)? = nil,
        search: @escaping () -> Void, onPick: @escaping (IconCandidate) -> Void
    ) {
        self.project = project
        self.icons = icons
        self.flow = flow
        self.chooseFile = chooseFile
        self.search = search
        self.onPick = onPick
    }

    public var body: some View {
        let cells = ProjectImageCell.all(settings: project.settings, state: flow.searchState, choosesFiles: chooseFile != nil)
        #if os(macOS)
        // Fixed, not `maxHeight`: a ScrollView's ideal height is tiny, so the popover sized itself to a sliver.
        ScrollView { grid(cells) }.frame(height: 200)
        #else
        grid(cells)
        #endif
    }

    private func grid(_ cells: [ProjectImageCell]) -> some View {
        // Not lazy: a lazy grid in the Mac popover's ScrollView measured 0 high (no tiles, found in the UI test).
        Grid(horizontalSpacing: Spacing.s, verticalSpacing: Spacing.s) {
            ForEach(Array(stride(from: 0, to: max(cells.count, 1), by: Self.columnCount)), id: \.self) { start in
                let row = Array(cells[start ..< min(start + Self.columnCount, cells.count)])
                GridRow {
                    ForEach(row.indices, id: \.self) { tile(row[$0]) }
                    if row.count < Self.columnCount {
                        Group { if start == 0 { status } else { Color.clear.frame(height: 1).accessibilityHidden(true) } }
                            .gridCellColumns(Self.columnCount - row.count)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: flow.searchState)
        .onAppear { if flow.searchState == .idle { search() } }
    }

    @ViewBuilder private func tile(_ cell: ProjectImageCell) -> some View {
        switch cell {
        case .chooseFile: chooseTile
        case .own(let image): candidateTile(image, kind: String(localized: "Current", bundle: #bundle), isCurrent: true, id: "icon-picker-own")
        case .found(let index, let image):
            candidateTile(
                image, kind: IconPickerModel.kindText(image.kind), isCurrent: IconPickerModel.isCurrent(image, settings: project.settings),
                id: "icon-picker-candidate-\(index)")
        }
    }

    @ViewBuilder private var status: some View {
        VStack(spacing: Spacing.s) {
            switch flow.searchState {
            case .idle, .searching:
                HStack(spacing: Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Looking for images…", bundle: #bundle)
                }
            case .empty:
                Text("No images found in this project.", bundle: #bundle).accessibilityIdentifier("icon-picker-nothing-found")
            case .failed(let message):
                Text(verbatim: message)
                Button(action: search) { Text("Try Again", bundle: #bundle) }.accessibilityIdentifier("icon-picker-retry")
            case .results: EmptyView()
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .transition(.opacity)
    }

    private var chooseTile: some View {
        Button { chooseFile?() } label: {
            tileBody(name: String(localized: "Choose File…", bundle: #bundle), detail: String(localized: "or drop here", bundle: #bundle), isCurrent: false) {
                RoundedRectangle(cornerRadius: SidebarMetrics.tileCornerRadius, style: .continuous)
                    .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [4]))
                    .overlay { Image(systemName: "plus").font(.title2).foregroundStyle(.secondary) }
                    .frame(width: ProjectIconPreview.side, height: ProjectIconPreview.side)
            }
        }
        .buttonStyle(.plain)
        .disabled(flow.isWorking)
        .accessibilityLabel(Text("Choose File…", bundle: #bundle))
        .accessibilityIdentifier("icon-picker-choose-image")
    }

    private func candidateTile(_ image: IconCandidate, kind: String, isCurrent: Bool, id: String) -> some View {
        let name = IconPickerModel.fileName(of: image)
        return Button { if !isCurrent { onPick(image) } } label: {
            tileBody(name: name, detail: kind, isCurrent: isCurrent) {
                ProjectIconPreview(
                    project: project.id, path: image.path, token: image.token,
                    state: icons?.previewState(for: project.id, path: image.path, token: image.token) ?? .failed)
            }
        }
        .buttonStyle(.plain)
        .disabled(flow.isWorking)
        .help(image.path)
        .accessibilityLabel(Text(verbatim: "\(name), \(kind)"))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func tileBody(name: String, detail: String, isCurrent: Bool, @ViewBuilder picture: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(spacing: Spacing.xs) {
            picture()
            Text(verbatim: name).font(.caption).lineLimit(1).truncationMode(.middle)
            Text(verbatim: detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(Spacing.xs)
        .frame(maxWidth: .infinity)
        .background(isCurrent ? AnyShapeStyle(Color.accentColor.opacity(0.15)) : AnyShapeStyle(.clear), in: shape)
        .overlay { shape.strokeBorder(Color.accentColor, lineWidth: 2).opacity(isCurrent ? 1 : 0) }
        .contentShape(shape)
    }
}

/// One tile of the Image tab. Not nested in the view: that would tie it to the main actor.
enum ProjectImageCell: Equatable, Sendable {
    case chooseFile
    case own(IconCandidate)
    case found(Int, IconCandidate)

    /// The tiles in order.
    static func all(settings: ProjectSettings?, state: IconPickerFlow.SearchState, choosesFiles: Bool) -> [ProjectImageCell] {
        let found = if case .results(let candidates) = state { candidates } else { [IconCandidate]() }
        // Until the answer the image in use may still turn up among the found ones: it would jump.
        let own = state == .idle || state == .searching ? nil : IconPickerModel.ownImage(settings, found: found)
        return (choosesFiles ? [.chooseFile] : []) + (own.map { [.own($0)] } ?? []) + found.enumerated().map { .found($0, $1) }
    }
}
