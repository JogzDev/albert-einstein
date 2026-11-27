import RedeKit
import SwiftUI
import UIKit

/// One moment as the tree screen shows it, in display order (newest first, undated last).
struct TreeMoment: Identifiable, Hashable {
    let id: String
    let date: Date?
    let photoIDs: [String]
    let personIDs: Set<String>
}

/// A network of light drawn from the supplied layout. Geometry is prepared once per
/// layout/width change, and a lazy stack limits drawing and photo requests to nearby rows.
struct NetworkView: View {
    let layout: NetworkLayout
    let moments: [String: TreeMoment]
    let names: [String: String]
    let minWidth: CGFloat
    @Binding var selected: String?
    let momentTransition: Namespace.ID
    let open: (TreeMoment) -> Void
    var crown: BotanicalTreeCrown? = nil

    var isObscured = false
    var prepareCamera: (CGFloat) async -> Void = { _ in }
    var followCamera: (CGFloat, CGFloat, Double) -> Void = { _, _, _ in }
    var growthChanged: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var drawing: BotanicalDrawing?
    @State private var growth: CGFloat = 0
    @State private var hasGrown = false

    @State private var knownThreads: Set<ThreadID> = []
    @State private var pendingThreads: Set<ThreadID> = []
    @State private var drawingInput: BotanicalDrawing.Input?
    @State private var replay: Replay?
    @State private var arrived: [ThreadID: Set<String>] = [:]
    @State private var arrivalFeedback = 0
    @State private var openingStarted: Date?

    private struct Replay {
        let start: Date
        let plans: [ThreadID: ThreadGrowth]
    }

    private struct PlaybackKey: Equatable {
        let input: BotanicalDrawing.Input?
        let requestedInput: BotanicalDrawing.Input
        let pending: Set<ThreadID>
        let obscured: Bool
        let reduceMotion: Bool
        let active: Bool
    }

    // Three blur radii of overscan keep each tile's bloom continuous with its neighbors.
    fileprivate static let haloPadding: CGFloat = 32

    private var animationAllowed: Bool { isVisible && !isObscured && scenePhase == .active }

    private func topInset(for index: Int) -> CGFloat {
        index == 0 && crown != nil ? Self.haloPadding : 0
    }

    var body: some View {
        let input = BotanicalDrawing.Input(nodes: layout.nodes, threads: layout.threads, width: minWidth)
        let colors = Self.colors(for: layout)
        Group {
            if let drawing {
                LazyVStack(spacing: 0) {
                    if let crown {
                        crown.plate(width: drawing.width, rootX: drawing.rootX)
                            .mask {
                                LinearGradient(stops: [
                                    .init(color: .white, location: 0),
                                    .init(color: .white, location: 260 / BotanicalTreeCrown.height),
                                    .init(color: .clear, location: 1)
                                ], startPoint: .top, endPoint: .bottom)
                            }
                            .padding(.bottom, -Self.haloPadding)
                    }
                    ForEach(Array(layout.nodes.enumerated()), id: \.element.momentID) { index, node in
                        if drawing.rows.indices.contains(index) {
                            replayRow(index: index, node: node, drawing: drawing, colors: colors)
                                .frame(width: drawing.width, height: BotanicalDrawing.rowHeight + topInset(for: index))
                                .mask {
                                    InkReveal(
                                        progress: reduceMotion ? 1 : growth,
                                        totalHeight: CGFloat(drawing.rows.count) * BotanicalDrawing.rowHeight,
                                        offset: CGFloat(index) * BotanicalDrawing.rowHeight - topInset(for: index)
                                    )
                                }
                        }
                    }
                }
                .frame(width: drawing.width)
                // Keyed on emptiness: a tree's first photos arrive after this view already ran its task with no rows.
                .task(id: drawing.rows.isEmpty) {
                    guard !hasGrown, !drawing.rows.isEmpty else { return }
                    hasGrown = true
                    openingStarted = .now
                    if reduceMotion {
                        growth = 1
                    } else {
                        withAnimation(.easeInOut(duration: 1.4)) { growth = 1 }
                    }
                }
            } else {
                Color.clear.frame(width: minWidth, height: 1)
            }
        }
        .task(id: input) {
            replay = nil
            let prepared = await BotanicalDrawing.prepare(layout: layout, width: minWidth)
            guard !Task.isCancelled else { return }
            let current = Set(layout.threads.map(\.id).filter { $0 != .root })
            if drawingInput != nil, hasGrown {
                pendingThreads.formIntersection(current)
                pendingThreads.formUnion(current.subtracting(knownThreads))
            }
            knownThreads = current
            replay = nil
            drawing = prepared
            drawingInput = input
            growthChanged(!pendingThreads.isEmpty)
            if let selected, !current.contains(.person(selected)) { self.selected = nil }
        }
        .task(id: PlaybackKey(input: drawingInput, requestedInput: input, pending: pendingThreads, obscured: isObscured, reduceMotion: reduceMotion, active: animationAllowed)) {
            await playNewThreads()
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.35), trigger: arrivalFeedback)
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            replay = nil
        }
        .onChange(of: animationAllowed) {
            if !animationAllowed { replay = nil }
        }
        .onChange(of: reduceMotion) {
            if reduceMotion { growth = 1 }
        }
    }

    @ViewBuilder
    private func replayRow(index: Int, node: NetworkLayout.Point, drawing: BotanicalDrawing, colors: [ThreadID: Color]) -> some View {
        if replay != nil {
            VisibleNetworkTimeline(active: animationAllowed && !reduceMotion) { date in
                let elapsed = replay.map { date.timeIntervalSince($0.start) } ?? 0
                plateRow(index: index, node: node, drawing: drawing, colors: colors, elapsed: elapsed)
            }
        } else {
            plateRow(index: index, node: node, drawing: drawing, colors: colors, elapsed: 0)
        }
    }

    private func limit(for id: ThreadID, elapsed: Double) -> CGFloat {
        guard pendingThreads.contains(id) else { return .greatestFiniteMagnitude }
        guard let plan = replay?.plans[id] else { return -1 }
        let first = CGFloat(plan.firstRow) * BotanicalDrawing.rowHeight + BotanicalDrawing.rowHeight / 2
        if plan.firstRow == plan.lastRow {
            return first - 11 + 22 * plan.progress(at: elapsed)
        }
        return first + CGFloat(plan.lastRow - plan.firstRow) * BotanicalDrawing.rowHeight * plan.progress(at: elapsed)
    }

    private func clipped(_ context: GraphicsContext, ids: Set<ThreadID>, drawing: BotanicalDrawing, elapsed: Double) -> GraphicsContext {
        var copy = context
        let bottom = ids.map { limit(for: $0, elapsed: elapsed) }.min() ?? .greatestFiniteMagnitude
        if bottom < .greatestFiniteMagnitude {
            copy.clip(to: Path(CGRect(x: 0, y: 0, width: drawing.width, height: max(0, bottom))))
        }
        return copy
    }

    private func playNewThreads() async {
        let input = BotanicalDrawing.Input(nodes: layout.nodes, threads: layout.threads, width: minWidth)
        guard animationAllowed, !pendingThreads.isEmpty, drawingInput == input else { return }
        let threads = layout.threads.filter { pendingThreads.contains($0.id) }
        guard !threads.isEmpty else { return }
        let single = threads.count == 1
        if single, case .person(let id) = threads[0].id { selected = id } else { selected = nil }
        arrived = [:]
        if reduceMotion {
            for thread in threads { announce(thread) }
            pendingThreads = []
            replay = nil
            growthChanged(false)
            return
        }
        // Let the naming card leave and the initial opening finish before the new replay.
        let openingRemaining = max(0, 1.4 - Date.now.timeIntervalSince(openingStarted ?? .distantPast))
        do {
            try await Task.sleep(for: .seconds(max(0.25, openingRemaining)))
            if single, let first = threads[0].points.first {
                await prepareCamera(CGFloat(first.y) * BotanicalDrawing.rowHeight + BotanicalDrawing.rowHeight / 2)
            }
            try Task.checkCancellation()
            let plans = Dictionary(uniqueKeysWithValues: threads.compactMap { thread -> (ThreadID, ThreadGrowth)? in
                guard let first = thread.points.first, let last = thread.points.last else { return nil }
                return (thread.id, ThreadGrowth(firstRow: first.y, lastRow: last.y))
            })
            let start = Date.now
            replay = Replay(start: start, plans: plans)
            if single, let plan = plans[threads[0].id] {
                let first = CGFloat(plan.firstRow) * BotanicalDrawing.rowHeight + BotanicalDrawing.rowHeight / 2
                let last = CGFloat(plan.lastRow) * BotanicalDrawing.rowHeight + BotanicalDrawing.rowHeight / 2
                followCamera(first, last, plan.duration)
            }
            // Arrival times are prepared once. The drawing only replays cached geometry.
            var events: [(time: Double, thread: NetworkLayout.Thread, moment: String?)] = []
            for thread in threads {
                guard let plan = plans[thread.id] else { continue }
                for point in thread.points {
                    events.append((plan.arrival(at: point.y), thread, point.momentID))
                }
                events.append((plan.duration, thread, nil))
            }
            events.sort { $0.time < $1.time }
            for event in events {
                try await Task.sleep(for: .seconds(max(0, event.time - Date.now.timeIntervalSince(start))))
                try Task.checkCancellation()
                if let moment = event.moment {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        _ = arrived[event.thread.id, default: []].insert(moment)
                    }
                    arrivalFeedback += 1
                } else {
                    announce(event.thread)
                }
            }
            replay = nil
            pendingThreads = []
            if !single { selected = nil }
            growthChanged(false)
        } catch {
            // A changed layout or an opened sheet cancels this task. Pending threads replay when visible.
        }
    }

    private func announce(_ thread: NetworkLayout.Thread) {
        guard case .person(let id) = thread.id else { return }
        let count = thread.points.count
        let moments = count == 1 ? "1 momento" : "\(count) momentos"
        UIAccessibility.post(notification: .announcement, argument: "Fio de \(names[id] ?? "Pessoa"): \(moments)")
    }

    private func plateRow(index: Int, node: NetworkLayout.Point, drawing: BotanicalDrawing, colors: [ThreadID: Color], elapsed: Double) -> some View {
        let row = drawing.rows[index]
        let inset = topInset(for: index)
        let offset = CGFloat(index) * BotanicalDrawing.rowHeight - inset
        let height = BotanicalDrawing.rowHeight + inset
        let padding = Self.haloPadding
        let side: CGFloat = index.isMultiple(of: 2) ? 1 : -1
        return ZStack(alignment: .topLeading) {
            Canvas(rendersAsynchronously: replay == nil) { context, _ in
                context.translateBy(x: padding, y: padding - offset)
                let dimmed = selected != nil
                var cords = Path()
                for band in row.bundles {
                    if band.members.isDisjoint(with: pendingThreads) {
                        cords.addPath(band.path)
                    } else {
                        clipped(context, ids: band.members, drawing: drawing, elapsed: elapsed)
                            .strokeGlowing(band.path, with: BotanicalStyle.glow.opacity(dimmed ? 0.12 : 0.65), lineWidth: 3.2, glow: 0.65)
                    }
                }
                if !cords.isEmpty {
                    context.strokeGlowing(cords, with: BotanicalStyle.glow.opacity(dimmed ? 0.12 : 0.65), lineWidth: 3.2, glow: 0.65)
                }

                // All faint threads use one path and one halo, regardless of the number of people.
                var faint = Path()
                for stroke in row.strokes where stroke.id != .root {
                    let isSelected = stroke.id == selected.map(ThreadID.person)
                    let light = colors[stroke.id, default: BotanicalStyle.glow]
                    if !stroke.highlighted, !isSelected, !pendingThreads.contains(stroke.id) {
                        faint.addPath(stroke.path)
                        continue
                    }
                    let opacity = isSelected ? 1.0 : dimmed ? 0.12 : stroke.highlighted ? 0.68 : 0.3
                    clipped(context, ids: [stroke.id], drawing: drawing, elapsed: elapsed)
                        .strokeGlowing(stroke.path, with: light.opacity(opacity),
                                       lineWidth: isSelected ? 2.7 : stroke.highlighted ? 1.5 : 0.65,
                                       glow: isSelected ? 1.4 : 0.65)
                }
                if !faint.isEmpty {
                    context.strokeGlowing(faint, with: BotanicalStyle.glow.opacity(dimmed ? 0.1 : 0.3), lineWidth: 0.65, glow: 0.5)
                }

                var root = Path()
                if index == 0, crown != nil {
                    root.move(to: CGPoint(x: drawing.rootX, y: -Self.haloPadding))
                    root.addLine(to: CGPoint(x: drawing.rootX, y: BotanicalDrawing.rowHeight / 2))
                }
                for stroke in row.strokes where stroke.id == .root { root.addPath(stroke.path) }
                if !root.isEmpty {
                    if index == 0, crown != nil {
                        // Crossfade the crown's clipped stem into the root, including its bloom.
                        let shading = GraphicsContext.Shading.linearGradient(Gradient(stops: [
                            .init(color: BotanicalStyle.ink.opacity(0), location: 0),
                            .init(color: BotanicalStyle.ink.opacity(0.85), location: 0.25),
                            .init(color: BotanicalStyle.accent.opacity(dimmed ? 0.35 : 0.9), location: 1)
                        ]), startPoint: CGPoint(x: drawing.rootX, y: -Self.haloPadding),
                            endPoint: CGPoint(x: drawing.rootX, y: 20))
                        context.drawLayer { halo in
                            halo.opacity = 0.55
                            halo.addFilter(.blur(radius: 3.8 * 2.5 * 0.9))
                            halo.stroke(root, with: shading, style: StrokeStyle(lineWidth: 3.8 * 2.4, lineCap: .round))
                        }
                        context.stroke(root, with: shading, style: StrokeStyle(lineWidth: 3.8, lineCap: .round))
                    } else {
                        context.strokeGlowing(root, with: BotanicalStyle.accent.opacity(dimmed ? 0.35 : 0.9), lineWidth: 3.8, glow: 0.9)
                    }
                }
            }
            .frame(width: drawing.width + 2 * padding, height: height + 2 * padding)
            .padding(-padding)
            .clipped()
            .accessibilityHidden(true)

            if let selected, let stroke = row.strokes.first(where: { $0.id == .person(selected) }) {
                ThreadLights(
                    stroke: stroke, tint: colors[stroke.id, default: BotanicalStyle.glow], length: drawing.threadLengths[stroke.id, default: 0],
                    width: drawing.width, offset: offset, height: height,
                    revealedThrough: limit(for: stroke.id, elapsed: elapsed),
                    active: animationAllowed && !reduceMotion
                )
            }

            if let replay, animationAllowed, !reduceMotion {
                Canvas { context, _ in
                    context.translateBy(x: padding, y: padding - offset)
                    for (id, plan) in replay.plans where elapsed < plan.duration {
                        let y = limit(for: id, elapsed: elapsed)
                        guard y + 12 >= offset - padding, y - 40 < offset + height + padding,
                              let stroke = row.strokes.first(where: { $0.id == id }),
                              let head = point(at: y, on: stroke.centerline) else { continue }
                        let tailY = max(y - 28, stroke.centerline.first?.y ?? y)
                        var trail = Path()
                        if let tail = point(at: tailY, on: stroke.centerline) {
                            trail.move(to: tail)
                            for sample in stroke.centerline where sample.y > tailY && sample.y < y {
                                trail.addLine(to: sample)
                            }
                            trail.addLine(to: head)
                        }
                        context.stroke(trail, with: .linearGradient(
                            Gradient(colors: [BotanicalStyle.glow.opacity(0), BotanicalStyle.wetInk]),
                            startPoint: CGPoint(x: head.x, y: tailY), endPoint: head
                        ), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        context.fill(Path(ellipseIn: CGRect(x: head.x - 12, y: y - 12, width: 24, height: 24)),
                                     with: .radialGradient(Gradient(colors: [BotanicalStyle.glow.opacity(0.9), .clear]),
                                                           center: head, startRadius: 0, endRadius: 12))
                        context.fill(Path(ellipseIn: CGRect(x: head.x - 2.4, y: y - 2.4, width: 4.8, height: 4.8)),
                                     with: .color(BotanicalStyle.wetInk))
                    }
                }
                .frame(width: drawing.width + 2 * padding, height: height + 2 * padding)
                .padding(-padding)
                .clipped()
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }

            if let moment = moments[node.momentID] {
                let belongs = selected.map { moment.personIDs.contains($0) } ?? true
                Button { open(moment) } label: {
                    specimen(moment, side: side)
                }
                .buttonStyle(.plain)
                .opacity(belongs ? 1 : 0.35)
                .accessibilityLabel(label(moment))
                .position(x: drawing.rootX + side * 54, y: BotanicalDrawing.rowHeight / 2 + inset)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: selected)
    }

    private func point(at y: CGFloat, on samples: [CGPoint]) -> CGPoint? {
        guard let first = samples.first, let last = samples.last, y >= first.y, y <= last.y,
              let upper = samples.firstIndex(where: { $0.y >= y }) else { return nil }
        let a = samples[max(0, upper - 1)]
        let b = samples[upper]
        let fraction = (y - a.y) / max(0.001, b.y - a.y)
        return CGPoint(x: a.x + (b.x - a.x) * fraction, y: y)
    }

    private func specimen(_ moment: TreeMoment, side: CGFloat) -> some View {
        let motionReduced = reduceMotion
        let waiting: Bool
        if let selected {
            let id = ThreadID.person(selected)
            waiting = moment.personIDs.contains(selected) && pendingThreads.contains(id)
                && !arrived[id, default: []].contains(moment.id)
        } else {
            let incoming = pendingThreads.filter { id in
                guard case .person(let person) = id else { return false }
                return moment.personIDs.contains(person)
            }
            waiting = !incoming.isEmpty && !incoming.contains { arrived[$0, default: []].contains(moment.id) }
        }
        let lit = selected.map { moment.personIDs.contains($0) } ?? false
        let stemX: CGFloat = side > 0 ? 9 : 117
        let photoX = stemX + side * 68
        let angle = Double(BotanicalSeed.unit(BotanicalSeed.hash(moment.id), 7) * 12 - 6)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: stemX, y: 48))
                path.addLine(to: CGPoint(x: photoX, y: 48))
            }
            .stroke(BotanicalStyle.accent.opacity(lit ? 0.8 : 0.35), lineWidth: 0.8)
            Circle()
                .fill(waiting ? BotanicalStyle.accent.opacity(0.25) : BotanicalStyle.wetInk)
                .frame(width: 5, height: 5)
                .shadow(color: BotanicalStyle.glow, radius: waiting ? 0 : 5)
                .position(x: stemX, y: 48)
            Polaroid(width: 78) {
                if let identifier = moment.photoIDs.first {
                    AssetThumbnail(localIdentifier: identifier, specimen: true)
                } else {
                    BotanicalStyle.paperShade
                }
            } strip: {
                Text(moment.date?.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits)) ?? "Sem data")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .shadow(color: BotanicalStyle.glow.opacity(waiting ? 0.08 : lit ? 0.85 : 0.3), radius: lit ? 12 : 5)
            .rotationEffect(.degrees(angle))
            .visualEffect { effect, proxy in
                let viewport = proxy.bounds(of: .scrollView(axis: .vertical))
                let distance = viewport.map { abs($0.midY - proxy.size.height / 2) / max(1, $0.height / 2) } ?? 0
                let reveal = motionReduced ? 1 : max(0, min(1, (1 - distance) / 0.6))
                return effect
                    .saturation(waiting ? 0 : reveal)
                    .brightness(waiting ? -0.65 : -0.38 * (1 - reveal))
                    .blur(radius: motionReduced ? 0 : 2 * (1 - reveal))
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: waiting)
            .matchedTransitionSource(id: moment.id, in: momentTransition)
            .position(x: photoX, y: 48)
        }
        .frame(width: 126, height: 104)
        .contentShape(Rectangle())
    }

    static func colors(for layout: NetworkLayout) -> [ThreadID: Color] {
        let people = layout.threads.filter { $0.id != .root }
        var colors: [ThreadID: Color] = [.root: BotanicalStyle.accent]
        let ordered = people.filter(\.isHighlighted) + people.filter { !$0.isHighlighted }
        for (index, thread) in ordered.enumerated() {
            colors[thread.id] = BotanicalStyle.palette[index % BotanicalStyle.palette.count]
        }
        return colors
    }

    private func label(_ moment: TreeMoment) -> String {
        let date = moment.date?.formatted(date: .long, time: .omitted) ?? "Sem data"
        let photos = moment.photoIDs.count == 1 ? "1 foto" : "\(moment.photoIDs.count) fotos"
        let people = moment.personIDs.compactMap { names[$0] }.sorted()
        return people.isEmpty ? "\(date), \(photos)" : "\(date), \(photos), com \(people.formatted(.list(type: .and)))"
    }
}

/// SwiftUI interpolates this clipping edge only during the opening replay.
/// Lazy stacks may retain offscreen rows. Their clocks run only while intersecting the viewport.
struct VisibleNetworkTimeline<Content: View>: View {
    let active: Bool
    @ViewBuilder var content: (Date) -> Content
    @State private var isVisible = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active || !isVisible)) { timeline in
            content(timeline.date)
        }
        .onScrollVisibilityChange(threshold: 0) { isVisible = $0 }
        .onDisappear { isVisible = false }
    }
}

/// A few riders replay arc-length samples prepared with the layout. No particle simulation or
/// route calculation runs here, and only this overlay ticks during an ordinary selection.
struct ThreadLights: View {
    let stroke: BotanicalDrawing.Stroke
    /// The thread's own color: the designers' green riders read as a bug on a lavender thread.
    let tint: Color
    let length: CGFloat
    let width: CGFloat
    let offset: CGFloat
    let height: CGFloat
    let revealedThrough: CGFloat
    let active: Bool

    // FlowTypes' near-white head and the riders' 55–120 pt/s speed range.
    private static let head = Color(red: 0.92, green: 1, blue: 0.94)
    private static let speeds: [CGFloat] = [58, 83, 112]

    var body: some View {
        let bounds = stroke.path.boundingRect.insetBy(dx: -12, dy: 0)
        VisibleNetworkTimeline(active: active) { date in
            Canvas { context, _ in
                guard active, let first = stroke.distances.first, let last = stroke.distances.last,
                      length > 0 else { return }
                context.translateBy(x: -bounds.minX, y: -offset)
                context.blendMode = .plusLighter
                let seconds = date.timeIntervalSinceReferenceDate
                for (stream, speed) in Self.speeds.enumerated() {
                    let spacing = min(330, max(36, length + 24))
                    let phase = CGFloat((seconds * Double(speed)).truncatingRemainder(dividingBy: Double(spacing)))
                        + CGFloat(stream) * spacing / 3
                    let lower = Int(floor((first - phase) / spacing))
                    let upper = Int(ceil((last - phase) / spacing))
                    for rider in lower...upper {
                        let distance = CGFloat(rider) * spacing + phase
                        let tailLength = max(5, min(14, speed * 0.07))
                        guard distance >= first, distance <= last,
                              let head = point(at: distance),
                              head.y + 12 >= offset, head.y - tailLength - 12 <= offset + height,
                              head.y < revealedThrough - 28,
                              let tail = point(at: max(first, distance - tailLength)) else { continue }
                        // Fade at the actual thread endpoints, never at a tile boundary.
                        let fade = Double(min(1, min(distance, length - distance) / 12))
                        var trail = Path()
                        trail.move(to: tail)
                        for (sample, arc) in zip(stroke.centerline, stroke.distances)
                            where arc > distance - tailLength && arc < distance {
                            trail.addLine(to: sample)
                        }
                        trail.addLine(to: head)
                        let gradient = Gradient(stops: [
                            .init(color: tint.opacity(0), location: 0),
                            .init(color: tint.opacity(0.55 * fade), location: 0.35),
                            .init(color: Self.head.opacity(fade), location: 1)
                        ])
                        // A finite radial bloom reaches zero before the tile's overscan ends.
                        context.fill(Path(ellipseIn: CGRect(x: head.x - 12, y: head.y - 12, width: 24, height: 24)),
                                     with: .radialGradient(Gradient(colors: [tint.opacity(0.7 * fade), .clear]),
                                                           center: head, startRadius: 0, endRadius: 12))
                        context.stroke(trail, with: .linearGradient(gradient, startPoint: tail, endPoint: head),
                                       style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        context.fill(Path(ellipseIn: CGRect(x: head.x - 1.2, y: head.y - 1.2, width: 2.4, height: 2.4)),
                                     with: .color(Self.head.opacity(fade)))
                    }
                }
            }
            .frame(width: bounds.width, height: height)
            .clipped()
        }
        .offset(x: bounds.minX)
        .frame(width: width, height: height, alignment: .topLeading)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func point(at distance: CGFloat) -> CGPoint? {
        guard let upper = stroke.distances.firstIndex(where: { $0 >= distance }) else { return nil }
        let lower = max(0, upper - 1)
        let fraction = (distance - stroke.distances[lower]) / max(0.001, stroke.distances[upper] - stroke.distances[lower])
        let a = stroke.centerline[lower]
        let b = stroke.centerline[upper]
        return CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction)
    }
}

private struct InkReveal: Shape {
    var progress: CGFloat
    let totalHeight: CGFloat
    let offset: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        if progress >= 1 { return Path(rect.insetBy(dx: -NetworkView.haloPadding, dy: -NetworkView.haloPadding)) }
        return Path(CGRect(x: 0, y: 0, width: rect.width, height: min(rect.height, max(0, totalHeight * progress - offset))))
    }
}

#Preview("Prancha botânica") {
    @Previewable @State var selected: String?
    @Previewable @Namespace var momentTransition
    let groups: [Set<String>] = [
        ["ana", "bia", "caio"], ["ana", "bia", "caio"], ["ana", "duda"], ["bia", "duda"],
        ["ana", "caio", "eva"], ["caio"], [], ["ana", "bia", "duda"],
        ["ana", "bia", "duda"], ["eva"], ["bia", "caio"], ["duda"], ["ana", "eva"], ["ana", "caio", "filipe"],
    ].enumerated().map { index, group in
        // Filipe skips twelve rows before returning at the bottom of the plate.
        index == 0 ? group.union(["filipe"]) : group
    }
    let date = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 11))!
    let moments = groups.enumerated().map { index, people in
        TreeMoment(
            id: "m\(index)", date: Calendar.current.date(byAdding: .month, value: -2 * index, to: date),
            photoIDs: ["p\(index)"], personIDs: people
        )
    }
    ScrollView([.vertical, .horizontal]) {
        NetworkView(
            layout: NetworkLayout(moments: moments.map { LayoutMoment(id: $0.id, personIDs: $0.personIDs) }),
            moments: Dictionary(uniqueKeysWithValues: moments.map { ($0.id, $0) }),
            names: ["ana": "Ana", "bia": "Bia", "caio": "Caio", "duda": "Duda", "eva": "Eva", "filipe": "Filipe"],
            minWidth: 390, selected: $selected, momentTransition: momentTransition
        ) { _ in }
    }
    .defaultScrollAnchor(.top)
    .background { BotanicalPaper().ignoresSafeArea() }
    .preferredColorScheme(.dark)
}
