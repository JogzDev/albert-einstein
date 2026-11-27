import RedeKit
import SwiftUI

/// The roots share the network's prepared strokes, glow and viewport-paused light riders.
struct RootNetworkView: View {
    let layout: RootLayout
    let names: [String: String]
    let minWidth: CGFloat
    @Binding var selected: String?
    let momentTransition: Namespace.ID
    let open: (TreeMoment) -> Void
    let crown: BotanicalTreeCrown
    var isObscured: Bool
    var usesMetalLights: Bool
    var growthChanged: (Bool) -> Void
    var prepareCamera: (CGFloat) async -> Void
    var followCamera: (CGFloat, CGFloat, Double) -> Void
    var drawingReady: (RootDrawing) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.self) private var environment
    @State private var visible = false
    @State private var drawing: RootDrawing?
    @State private var preparedKey: DrawingKey?
    @State private var known: Set<String>?
    @State private var pending: Set<String> = []
    @State private var replay: Replay?
    @State private var arrived: Set<String> = []
    @State private var feedback = 0

    private struct DrawingKey: Hashable { let layout: RootLayout; let width: CGFloat }
    private struct PlaybackKey: Equatable {
        let prepared: DrawingKey?; let pending: Set<String>; let active: Bool; let reduced: Bool
    }
    private struct Replay { let start: Date; let plans: [String: ThreadGrowth] }
    private var active: Bool { visible && !isObscured && scenePhase == .active }
    private var key: DrawingKey { DrawingKey(layout: layout, width: minWidth) }

    var body: some View {
        Group {
            if let drawing {
                LazyVStack(spacing: 0) {
                    crown.plate(width: drawing.width, rootX: drawing.originX)
                        .mask(LinearGradient(stops: [.init(color: .white, location: 0), .init(color: .white, location: 0.87),
                                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                        .padding(.bottom, -20)
                    ForEach(drawing.rows.indices, id: \.self) { index in
                        row(index, drawing: drawing)
                        .frame(width: drawing.width, height: RootDrawing.rowHeight)
                    }
                }
                .frame(width: drawing.width)
            } else { Color.clear.frame(width: minWidth, height: 1) }
        }
        .task(id: key) {
            let requested = key
            let start = ContinuousClock.now
            let accent = BotanicalStyle.accent.resolve(in: environment)
            let lightColor = usesMetalLights ? SIMD3(accent.linearRed, accent.linearGreen, accent.linearBlue) : nil
            let prepared = await RootDrawing.prepare(layout, minimumWidth: minWidth,
                                                     lightColor: lightColor)
            guard !Task.isCancelled else { return }
            let current = Set(layout.roots.map(\.id))
            pending.formIntersection(current)
            if let known { pending.formUnion(current.subtracting(known)) }
            known = current
            replay = nil
            drawing = prepared
            preparedKey = requested
            if let selected, !current.contains(selected) { self.selected = nil }
            drawingReady(prepared)
            growthChanged(!pending.isEmpty)
            #if DEBUG
            print("ROOT_DRAWING bands=\(layout.bands.count) roots=\(layout.roots.count) width=\(prepared.width) polylines=\(prepared.lightPolylines.count) duration=\(start.duration(to: .now))")
            #endif
        }
        .task(id: PlaybackKey(prepared: preparedKey, pending: pending, active: active, reduced: reduceMotion)) {
            await play()
        }
        .onAppear { visible = true }
        .onDisappear { visible = false; replay = nil }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.35), trigger: feedback)
    }

    private func limit(_ id: String, elapsed: Double) -> CGFloat {
        guard pending.contains(id) else { return .greatestFiniteMagnitude }
        guard let plan = replay?.plans[id] else { return -1 }
        return CGFloat(plan.lastRow * plan.progress(at: elapsed)) * RootDrawing.rowHeight
    }

    private func play() async {
        guard active, !pending.isEmpty, preparedKey == key else { return }
        let incoming = layout.roots.filter { pending.contains($0.id) }
        guard !incoming.isEmpty else { return }
        selected = incoming.count == 1 ? incoming[0].id : nil
        if reduceMotion {
            pending = []; replay = nil; growthChanged(false)
            return
        }
        arrived = []
        do {
            try await Task.sleep(for: .milliseconds(300))
            await prepareCamera(0)
            try Task.checkCancellation()
            let plans = Dictionary(uniqueKeysWithValues: incoming.map { root in
                (root.id, ThreadGrowth(firstRow: 0, lastRow: root.route.last?.y ?? 0.45))
            })
            let start = Date.now
            replay = Replay(start: start, plans: plans)
            if incoming.count == 1, let plan = plans[incoming[0].id] {
                followCamera(0, CGFloat(plan.lastRow) * RootDrawing.rowHeight, plan.duration)
            }
            let events = layout.nodes.filter { !$0.personIDs.isDisjoint(with: pending) }.map { node in
                (node, node.personIDs.compactMap { plans[$0]?.arrival(at: node.y) }.max() ?? 0)
            }.sorted { $0.1 < $1.1 }
            for (node, time) in events {
                try await Task.sleep(for: .seconds(max(0, time - Date.now.timeIntervalSince(start))))
                try Task.checkCancellation()
                withAnimation(.easeOut(duration: 0.3)) { _ = arrived.insert(node.id) }
                feedback += 1
            }
            let end = plans.values.map(\.duration).max() ?? 0
            try await Task.sleep(for: .seconds(max(0, end - Date.now.timeIntervalSince(start))))
            try Task.checkCancellation()
            replay = nil; pending = []; growthChanged(false)
            #if DEBUG
            RootDemoChecks.scheduleShakeIfRequested()
            #endif
        } catch { replay = nil }
    }

    private func row(_ index: Int, drawing: RootDrawing) -> some View {
        let band = index > 0 && layout.bands.indices.contains(index - 1) ? layout.bands[index - 1] : nil
        return ZStack(alignment: .topLeading) {
            VisibleNetworkTimeline(active: replay != nil && active && !reduceMotion) { date in
                ink(index, drawing: drawing, elapsed: date.timeIntervalSince(replay?.start ?? date))
            }

            if !usesMetalLights, let selected, !pending.contains(selected), let stroke = drawing.rows[index].first(where: { $0.id == .person(selected) }) {
                ThreadLights(stroke: stroke, tint: BotanicalStyle.accent, length: drawing.lengths[selected, default: 0],
                             width: drawing.width, offset: CGFloat(index) * RootDrawing.rowHeight, height: RootDrawing.rowHeight,
                             revealedThrough: .greatestFiniteMagnitude, active: active && !reduceMotion)
            }
            if index == 0 {
                ForEach(layout.roots) { root in
                    Button { selected = selected == root.id ? nil : root.id } label: {
                        Text(names[root.id] ?? "?")
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .foregroundStyle(selected == nil || selected == root.id ? BotanicalStyle.accent : BotanicalStyle.graphite)
                            .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
                            .background(BotanicalStyle.paper, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .position(x: drawing.x(root.lane), y: 86)
                }
            }
            if let band {
                ForEach(band.nodes) { node in
                    let waiting = !node.personIDs.isDisjoint(with: pending) && !arrived.contains(node.id)
                    let lit = selected.map { node.personIDs.contains($0) } ?? false
                    Button {
                        open(TreeMoment(id: node.id, date: node.date, photoIDs: node.photoIDs, personIDs: node.personIDs))
                    } label: {
                        RootSpecimen(node: node, names: names, lit: lit, dimmed: selected != nil && !lit,
                                     waiting: waiting)
                    }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: node.id, in: momentTransition)
                    .position(x: drawing.x(node.x), y: 20)
                    .accessibilityLabel(nodeLabel(node))
                    .accessibilityIdentifier("root-node-\(node.photoIDs.first ?? node.id)")
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: selected)
    }

    private func ink(_ index: Int, drawing: RootDrawing, elapsed: Double) -> some View {
        let offset = CGFloat(index) * RootDrawing.rowHeight
        return Canvas(rendersAsynchronously: replay == nil) { context, _ in
            context.translateBy(x: 32, y: 32 - offset)
            var dimmed = Path()
            for stroke in drawing.rows[index] {
                guard case .person(let id) = stroke.id else { continue }
                if selected != nil, selected != id, !pending.contains(id) {
                    dimmed.addPath(stroke.path)
                    continue
                }
                let root = layout.roots.first { $0.id == id }
                let lit = selected == id
                let weight = min(1.5, log2(Double((root?.dayCount ?? 0) + 1)) * 0.23)
                var ink = context
                let bottom = limit(id, elapsed: elapsed)
                if bottom < .greatestFiniteMagnitude {
                    ink.clip(to: Path(CGRect(x: 0, y: 0, width: drawing.width, height: max(0, bottom))))
                }
                ink.strokeGlowing(stroke.path, with: BotanicalStyle.accent.opacity(lit ? 1 : selected == nil ? 0.5 + weight * 0.12 : 0.09),
                                  lineWidth: (lit ? 2.5 : 1) + weight, glow: lit ? 1.3 : 0.65)
                if pending.contains(id), let head = stroke.centerline.last(where: { $0.y <= bottom }),
                   bottom >= offset, bottom <= offset + RootDrawing.rowHeight {
                    ink.fill(Path(ellipseIn: CGRect(x: head.x - 12, y: head.y - 12, width: 24, height: 24)),
                             with: .radialGradient(Gradient(colors: [BotanicalStyle.glow, .clear]), center: head, startRadius: 0, endRadius: 12))
                    ink.fill(Path(ellipseIn: CGRect(x: head.x - 2.5, y: head.y - 2.5, width: 5, height: 5)), with: .color(BotanicalStyle.wetInk))
                }
            }
            if !dimmed.isEmpty {
                context.strokeGlowing(dimmed, with: BotanicalStyle.accent.opacity(0.09), lineWidth: 1.2, glow: 0.45)
            }
        }
        .frame(width: drawing.width + 64, height: RootDrawing.rowHeight + 64)
        .padding(-32)
        .clipped()
        .accessibilityHidden(true)
    }

    private func nodeLabel(_ node: RootLayout.Node) -> String {
        let people = node.personIDs.compactMap { names[$0] }.sorted().joined(separator: ", ")
        if node.photoIDs.count == 1 { return String(localized: "\(people), 1 foto") }
        return String(localized: "\(people), \(node.photoIDs.count) fotos")
    }
}

private struct RootSpecimen: View {
    let node: RootLayout.Node
    let names: [String: String]
    let lit: Bool
    let dimmed: Bool
    let waiting: Bool
    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .stroke(BotanicalStyle.accent.opacity(lit ? 0.9 : 0.35), lineWidth: 0.8 + log2(Double(node.dayCount + 1)) * 0.35)
                    .frame(width: 16, height: 16)
                    .shadow(color: BotanicalStyle.glow.opacity(lit ? 0.8 : 0.2), radius: 3 + Double(node.dayCount))
                    .offset(y: -49)
                if node.personIDs.count >= 3 {
                    RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.15))
                        .frame(width: 76, height: 88).rotationEffect(.degrees(9)).offset(x: 5, y: -4)
                    RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.1))
                        .frame(width: 76, height: 88).rotationEffect(.degrees(-7)).offset(x: -4, y: -2)
                }
                Polaroid(width: 78) {
                    AssetThumbnail(localIdentifier: node.photoIDs[0], specimen: true)
                } strip: {
                    Text(node.date?.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year(.twoDigits).locale(Locale(identifier: "pt_BR"))) ?? String(localized: "Sem data"))
                        .font(.system(size: 9, weight: .bold, design: .rounded)).lineLimit(1)
                }
                .shadow(color: BotanicalStyle.glow.opacity(lit && !waiting ? 0.8 : 0.16), radius: lit ? 12 : 4)
                if node.personIDs.count == 2 {
                    HStack(spacing: -3) {
                        Circle().stroke(BotanicalStyle.accent, lineWidth: 1.3)
                        Circle().stroke(BotanicalStyle.accent, lineWidth: 1.3)
                    }.frame(width: 20, height: 12).offset(y: -48)
                }
            }
            .opacity(dimmed ? 0.28 : 1)
            .background(BotanicalStyle.paper, in: RoundedRectangle(cornerRadius: 78 * 0.045))
            Text(node.personIDs.compactMap { names[$0] }.sorted().joined(separator: " · "))
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(lit ? BotanicalStyle.accent : BotanicalStyle.graphite)
                .lineLimit(2).multilineTextAlignment(.center).frame(width: 108)
                .opacity(dimmed ? 0.28 : 1)
                .background(BotanicalStyle.paper, in: Capsule())
        }
        .brightness(waiting ? -0.7 : 0)
        .scaleEffect(waiting ? 0.85 : 1)
        .animation(.easeOut(duration: 0.3), value: waiting)
        .frame(width: 112, height: 126)
        .contentShape(Rectangle())
    }
}
