extension DemoFiles {
    /// `GooseAlarmApp.swift` with `{{ALARM}}`, `{{SNOOZE}}`, `{{AWAKE}}`, `{{HONK}}` standing for the world's values
    /// (`app(_:)` fills them). A raw string: the app's own `\(…)` and quotes stay as written.
    static let appSource = #"""
    import SwiftUI

    // Goose Alarm: a tiny, silly alarm clock. Static content, no network, the clock stands at 9:41.

    @main
    struct GooseAlarmApp: App {
        var body: some Scene { WindowGroup { RootView().tint(.honk) } }
    }

    enum GooseWorld {
        static let alarm = "{{ALARM}}"
        static let snooze = "{{SNOOZE}}"
        static let awake = "{{AWAKE}}"
        static let honkLevel = {{HONK}}
        /// The clock never moves: 9:41 AM, in minutes since midnight.
        static let now = 9 * 60 + 41
    }

    extension Color {
        static let honk = Color(red: 0.91, green: 0.35, blue: 0.05)
        static let feather = Color(red: 0.98, green: 0.96, blue: 0.92)
    }

    struct Alarm: Identifiable, Hashable {
        let id: Int
        var minutes: Int
        var label: String
        var days: String
        var honk: Double
        var isOn: Bool

        var hour12: Int { (minutes / 60) % 12 == 0 ? 12 : (minutes / 60) % 12 }
        var time: String { "\(hour12):" + (minutes % 60 < 10 ? "0" : "") + "\(minutes % 60)" }
        var period: String { minutes / 60 < 12 ? "AM" : "PM" }

        /// "6:30" -> 6 * 60 + 30 (a morning time).
        static func minutes(of time: String) -> Int {
            let parts = time.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : 6 * 60 + 30
        }

        static let samples = [
            Alarm(id: 1, minutes: minutes(of: GooseWorld.alarm), label: "Honk at dawn", days: "Every day", honk: GooseWorld.honkLevel, isOn: true),
            Alarm(id: 2, minutes: 7 * 60 + 15, label: "Second honk", days: "Weekdays", honk: 6, isOn: true),
            Alarm(id: 3, minutes: 9 * 60, label: "Brunch, politely", days: "Sat, Sun", honk: 3, isOn: false),
            Alarm(id: 4, minutes: 12 * 60 + 30, label: "Lunch (bread)", days: "Weekdays", honk: 4, isOn: true),
            Alarm(id: 5, minutes: 21 * 60 + 45, label: "Bedtime, you goose", days: "Every day", honk: 2, isOn: true),
        ]
    }

    /// "Next honk in 20 h 49 min": the soonest enabled alarm after the fixed clock.
    func nextHonk(_ alarms: [Alarm]) -> String? {
        let waits = alarms.filter(\.isOn).map { alarm -> Int in
            let wait = (alarm.minutes - GooseWorld.now + 1440) % 1440
            return wait == 0 ? 1440 : wait
        }
        guard let soonest = waits.min() else { return nil }
        return "\(soonest / 60) h \(soonest % 60) min"
    }

    // MARK: Root

    struct RootView: View {
        @State private var alarms = Alarm.samples
        @State private var editing: Alarm?
        @State private var adding = false
        @State private var ringing = false

        var body: some View {
            TabView {
                Tab("Alarms", systemImage: "alarm.fill") {
                    AlarmsTab(alarms: $alarms, editing: $editing, adding: $adding)
                }
                Tab("Shame", systemImage: "bird.fill") {
                    ShameTab(replay: { ringing = true })
                }
            }
            .sheet(item: $editing) { alarm in
                AlarmEditor(alarm: alarm, isNew: false, onPreview: { editing = nil; ringing = true }) { saved in
                    if let index = alarms.firstIndex(where: { $0.id == saved.id }) { alarms[index] = saved }
                }
            }
            .sheet(isPresented: $adding) {
                AlarmEditor(alarm: Alarm(id: 99, minutes: 7 * 60, label: "New honk", days: "Once", honk: 5, isOn: true), isNew: true, onPreview: {}) { saved in
                    alarms.append(saved)
                    alarms.sort { $0.minutes < $1.minutes }
                }
            }
            .fullScreenCover(isPresented: $ringing) { RingingView(alarm: alarms[0]) { ringing = false } }
        }
    }

    // MARK: Alarms

    struct AlarmsTab: View {
        @Binding var alarms: [Alarm]
        @Binding var editing: Alarm?
        @Binding var adding: Bool

        var body: some View {
            NavigationStack {
                List {
                    Section {
                        HStack(spacing: 16) {
                            GooseView(mood: .happy).frame(width: 76, height: 76)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Next honk in").font(.subheadline).foregroundStyle(.secondary)
                                Text(nextHonk(alarms) ?? "never").font(.title2.weight(.bold)).foregroundStyle(Color.honk)
                                Text("The goose is already awake.").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    Section("Alarms") {
                        ForEach($alarms) { $alarm in
                            HStack {
                                Button { editing = alarm } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                                            Text(alarm.time).font(.system(size: 36, weight: .light, design: .rounded)).monospacedDigit()
                                            Text(alarm.period).font(.title3.weight(.medium))
                                        }
                                        Text("\(alarm.label), \(alarm.days)").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    .foregroundStyle(alarm.isOn ? Color.primary : Color.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Toggle("Enabled", isOn: $alarm.isOn).labelsHidden()
                            }
                        }
                        .onDelete { alarms.remove(atOffsets: $0) }
                    }
                }
                .navigationTitle("Alarms")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { EditButton() }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add alarm")
                    }
                }
            }
        }
    }

    struct AlarmEditor: View {
        @Environment(\.dismiss) private var dismiss
        @State var alarm: Alarm
        let isNew: Bool
        let onPreview: () -> Void
        let onSave: (Alarm) -> Void

        private var time: Binding<Date> {
            Binding {
                Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 1, hour: alarm.minutes / 60, minute: alarm.minutes % 60)) ?? Date(timeIntervalSince1970: 0)
            } set: { date in
                let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute], from: date)
                alarm.minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        }

        var body: some View {
            NavigationStack {
                Form {
                    Section {
                        DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.wheel).labelsHidden().frame(maxWidth: .infinity)
                    }
                    Section {
                        LabeledContent("Label") {
                            TextField("Label", text: $alarm.label).multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Repeat", value: alarm.days)
                    }
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Honk level", systemImage: "speaker.wave.3.fill")
                                Spacer()
                                Text("\(Int(alarm.honk)) of \(HonkEngine.maxHonk)").foregroundStyle(.secondary).monospacedDigit()
                            }
                            Slider(value: $alarm.honk, in: 0...Double(HonkEngine.maxHonk), step: 1)
                        }
                        .padding(.vertical, 4)
                    } footer: {
                        Text("Above 9 the goose will also use the neighbours.")
                    }
                    if !isNew {
                        Section {
                            Button { onPreview() } label: { Label("Preview the honk", systemImage: "play.fill") }
                        }
                    }
                }
                .navigationTitle(isNew ? "New alarm" : "Edit alarm")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") { onSave(alarm); dismiss() }.bold() }
                }
            }
            .presentationDetents([.large])
        }
    }

    // MARK: Ringing

    struct RingingView: View {
        enum Phase { case ringing, snoozed, awake }

        let alarm: Alarm
        let close: () -> Void
        @State private var phase = Phase.ringing

        var body: some View {
            ZStack {
                LinearGradient(colors: [Color.honk.opacity(0.28), Color(.systemBackground)], startPoint: .top, endPoint: .center)
                    .ignoresSafeArea()
                VStack(spacing: 22) {
                    switch phase {
                    case .ringing:
                        Spacer()
                        Text(alarm.label).font(.headline).foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(alarm.time).font(.system(size: 88, weight: .bold, design: .rounded)).monospacedDigit()
                            Text(alarm.period).font(.title.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        GooseView(mood: .happy).frame(width: 190, height: 190)
                        HonkMeter(level: Int(alarm.honk))
                        Spacer()
                        HStack(spacing: 14) {
                            Button { phase = .snoozed } label: {
                                Text(GooseWorld.snooze).font(.title3.weight(.semibold)).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            Button { phase = .awake } label: {
                                Text(GooseWorld.awake).font(.title3.weight(.semibold)).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .controlSize(.extraLarge).buttonBorderShape(.capsule).padding(.horizontal, 24)
                    case .snoozed:
                        Spacer()
                        GooseView(mood: .grumpy).frame(width: 220, height: 220)
                        Text("The goose is disappointed.").font(.largeTitle.bold()).multilineTextAlignment(.center)
                        Text("Snoozed for 9 minutes. The goose will remember this.").font(.callout).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).padding(.horizontal, 32)
                        Spacer()
                        Button { phase = .awake } label: { Text(GooseWorld.awake).font(.title3.weight(.semibold)).frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.extraLarge).padding(.horizontal, 24)
                    case .awake:
                        Spacer()
                        GooseView(mood: .happy).frame(width: 220, height: 220)
                        Text("Good morning.").font(.largeTitle.bold())
                        Text("Day 4 of being awake on time.").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button(action: close) { Text("Done").font(.title3.weight(.semibold)).frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.extraLarge).padding(.horizontal, 24)
                    }
                }
                .padding(.vertical, 24)
            }
        }
    }

    /// One bar per honk level, filled up to `level`.
    struct HonkMeter: View {
        let level: Int

        var body: some View {
            VStack(spacing: 8) {
                HStack(spacing: 5) {
                    ForEach(0..<HonkEngine.maxHonk, id: \.self) { index in
                        Capsule().fill(index < level ? Color.honk : Color.secondary.opacity(0.25)).frame(width: 14, height: 8 + CGFloat(index) * 2.2)
                    }
                }
                .frame(height: 8 + CGFloat(HonkEngine.maxHonk) * 2.2, alignment: .bottom)
                Label("Honk level \(level) of \(HonkEngine.maxHonk)", systemImage: "speaker.wave.3.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Shame

    struct ShameTab: View {
        let replay: () -> Void
        @State private var wristFlap = true
        private let week: [(day: String, snoozes: Int)] = [("M", 2), ("T", 0), ("W", 3), ("T", 1), ("F", 4), ("S", 0), ("S", 1)]

        var body: some View {
            NavigationStack {
                List {
                    Section {
                        VStack(spacing: 10) {
                            GooseView(mood: .grumpy).frame(width: 130, height: 130)
                            Text("11 snoozes this week").font(.title2.bold())
                            Text("The goose has been keeping a list.").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    Section("Snoozes per day") {
                        HStack(alignment: .bottom, spacing: 12) {
                            ForEach(Array(week.enumerated()), id: \.offset) { _, entry in
                                VStack(spacing: 6) {
                                    Text("\(entry.snoozes)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    RoundedRectangle(cornerRadius: 5).fill(entry.snoozes == 0 ? Color.secondary.opacity(0.25) : Color.honk)
                                        .frame(height: 8 + CGFloat(entry.snoozes) * 18)
                                    Text(entry.day).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(height: 130, alignment: .bottom).padding(.vertical, 6)
                    }
                    Section {
                        Toggle(isOn: $wristFlap) { Label("Flap on my wrist", systemImage: "applewatch.watchface") }
                        Label("Longest streak: 3 days", systemImage: "flame.fill").foregroundStyle(.primary, Color.honk)
                        Button(action: replay) { Label("Replay this morning's honk", systemImage: "play.circle.fill") }
                    } footer: {
                        Text("Wrist flaps arrive 2 seconds before the honk. The goose insists.")
                    }
                }
                .navigationTitle("Snooze shame")
            }
        }
    }

    // MARK: The goose

    /// A vector goose (white feathers, orange beak and feet) on a 100-point grid, y down.
    struct GooseView: View {
        enum Mood { case happy, grumpy }
        var mood = Mood.happy

        var body: some View {
            GeometryReader { proxy in
                let s = proxy.size.width / 100
                let outline = Color(red: 0.2, green: 0.2, blue: 0.25)
                ZStack(alignment: .topLeading) {
                    Group {
                        RoundedRectangle(cornerRadius: 2 * s).fill(Color.honk).frame(width: 6 * s, height: 14 * s).position(x: 41 * s, y: 85 * s)
                        RoundedRectangle(cornerRadius: 2 * s).fill(Color.honk).frame(width: 6 * s, height: 14 * s).position(x: 57 * s, y: 85 * s)
                        Capsule().fill(Color.honk).frame(width: 14 * s, height: 5 * s).position(x: 38 * s, y: 92 * s)
                        Capsule().fill(Color.honk).frame(width: 14 * s, height: 5 * s).position(x: 54 * s, y: 92 * s)
                    }
                    Group {
                        Ellipse().fill(Color.feather).overlay(Ellipse().stroke(outline, lineWidth: 2.5 * s))
                            .frame(width: 62 * s, height: 40 * s).position(x: 49 * s, y: 62 * s)
                        Ellipse().fill(Color.secondary.opacity(0.18)).frame(width: 30 * s, height: 20 * s).rotationEffect(.degrees(-14)).position(x: 44 * s, y: 62 * s)
                        Ellipse().fill(Color.feather).overlay(Ellipse().stroke(outline, lineWidth: 2.5 * s))
                            .frame(width: 12 * s, height: 34 * s).position(x: 64 * s, y: 43 * s)
                        Ellipse().fill(Color.feather).overlay(Ellipse().stroke(outline, lineWidth: 2.5 * s))
                            .frame(width: 24 * s, height: 22 * s).position(x: 66 * s, y: 21 * s)
                    }
                    Path { path in
                        path.move(to: CGPoint(x: 76 * s, y: 17 * s))
                        path.addLine(to: CGPoint(x: 94 * s, y: 22 * s))
                        path.addLine(to: CGPoint(x: 76 * s, y: 27 * s))
                        path.closeSubpath()
                    }
                    .fill(Color.honk)
                    Circle().fill(outline).frame(width: 4 * s, height: 4 * s).position(x: 68 * s, y: 19 * s)
                    if mood == .grumpy {
                        Capsule().fill(outline).frame(width: 9 * s, height: 2 * s).rotationEffect(.degrees(18)).position(x: 68 * s, y: 14.5 * s)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
        }
    }

    """#
}
