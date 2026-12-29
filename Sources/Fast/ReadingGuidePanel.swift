import SwiftUI

/// Lives entirely in browser chrome. The article gets only native text ranges.
struct ReadingGuidePanel: View {
    let guide: ReadingGuide
    let close: () -> Void
    var limit: CGFloat = 480
    @State private var contentHeight: CGFloat = 184

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                if guide.detail == .map {
                    icon("chevron.left", "Back to reading guide", guide.dismissDetail)
                    Text("Argument map")
                    if guide.thinking { spinner }
                } else {
                    ViewThatFits(in: .horizontal) {
                        Label("Reading guide", systemImage: "book").fixedSize()
                        Text("Reading guide").lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                Spacer(minLength: 0)
                icon("xmark", "Close reading guide", close)
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let failure = guide.failure {
                        Text(failure).foregroundStyle(.secondary)
                    } else if let snapshot = guide.snapshot {
                        if guide.detail == .map { map(snapshot.map) }
                        else { controls(snapshot) }
                    } else {
                        spinner
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .id(guide.detail == .map)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, max(64, limit - 40)))
        }
        .font(.system(size: 13))
        .buttonStyle(.plain)
    }

    private var spinner: some View {
        ProgressView().controlSize(.small)
    }

    private func icon(_ image: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 20, height: 24)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .keyTip(label)
    }

    @ViewBuilder private func controls(_ snapshot: ReadingGuide.Snapshot) -> some View {
        ViewThatFits(in: .horizontal) {
            times(compact: false)
            times(compact: true)
        }
        .disabled(guide.busy)
        HStack(spacing: 4) {
            if snapshot.count == 0 {
                Text("Try a longer reading time.").foregroundStyle(.secondary)
            } else {
                Text(snapshot.index < 0
                 ? (snapshot.count == 1 ? "1 passage" : "\(snapshot.count) passages")
                 : "\(snapshot.index + 1) of \(snapshot.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 0)
                icon("chevron.up", "Previous passage") { guide.step(-1) }
                icon("chevron.down", "Next passage") { guide.step(1) }
            }
        }
        .disabled(guide.busy)
        Divider()
        HStack(spacing: 4) {
            name("highlighter", "Evidence")
            Spacer(minLength: 0)
            Toggle("Evidence", isOn: Binding(get: { guide.evidence }, set: guide.setEvidence))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .disabled(guide.busy)
        if guide.evidence {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), alignment: .leading)], alignment: .leading, spacing: 6) {
                key("Numbers", .blue)
                key("Findings", .green)
                key("Sources", .purple)
                key("Caveats", .orange)
            }
        }
        row("point.3.connected.trianglepath.dotted", "Argument map", guide.showMap)
        row("text.viewfinder", "Explain selection", guide.explainSelection)
        if guide.detail == .explanation {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 4) {
                    Text(guide.selection?.term ?? "Selection").fontWeight(.semibold)
                    Spacer(minLength: 0)
                    icon("xmark", "Dismiss explanation", guide.dismissDetail)
                }
                if let explanation = guide.explanation {
                    Text(explanation).textSelection(.enabled)
                } else { spinner }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func times(compact: Bool) -> some View {
        Picker("Reading time", selection: Binding(get: { guide.seconds }, set: guide.choose)) {
            Text(compact ? "30s" : "30 sec").tag(30)
            Text(compact ? "90s" : "90 sec").tag(90)
            Text(compact ? "5m" : "5 min").tag(300)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(compact ? .mini : .regular)
        .frame(maxWidth: .infinity)
    }

    private func name(_ image: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: image).frame(width: 16)
            Text(label).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func key(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.system(size: 11.5))
        }
    }

    private func row(_ image: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                name(image, label)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .disabled(guide.busy)
    }

    @ViewBuilder private func map(_ map: ReadingGuide.Map) -> some View {
        let analysis = guide.inference
        let thesis = analysis?.thesis ?? map.thesis
        let evidence = analysis?.evidence ?? map.evidence
        VStack(alignment: .leading, spacing: 0) {
            branch("Thesis", .blue, thesis.map { [$0] } ?? [])
            branch("Supporting evidence", .green, evidence)
            branch("Assumption", .purple, map.assumption.map { [$0] } ?? [], inferred: analysis?.assumption)
            branch("Strongest counterargument", .orange, map.counter.map { [$0] } ?? [],
                   inferred: analysis?.counter, last: true)
        }
    }

    private func branch(_ label: String, _ color: Color, _ passages: [ReadingPassage],
                        inferred: String? = nil, last: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 0) {
                Circle().fill(color).frame(width: 8, height: 8)
                if !last { Rectangle().fill(.secondary.opacity(0.3)).frame(width: 1) }
            }
            .padding(.top, 4)
            VStack(alignment: .leading, spacing: 6) {
                Text(label).fontWeight(.semibold)
                if !passages.isEmpty {
                    ForEach(passages) { passage in
                        Button { guide.jump(passage) } label: {
                            Text(passage.text).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .keyTip("Show in article")
                        .disabled(guide.busy)
                    }
                } else if let inferred, !inferred.isEmpty {
                    Text("Inferred").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Text(inferred)
                } else {
                    Text(guide.thinking ? "Checking…" : "Not identified").foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, last ? 0 : 12)
        }
    }
}
