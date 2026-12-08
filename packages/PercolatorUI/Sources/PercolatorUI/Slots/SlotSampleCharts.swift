import Charts
import PercolatorProtocol
import SwiftUI

/// CPU (blue) and memory in GB (orange) over time, side by side, 80 pt tall: a job's (#707) and a booted simulator's
/// (#1308). With a `window` the time axis spans exactly it, and each chart is titled over a tinted plot.
public struct SlotSampleCharts: View {
    private let samples: [SlotTimelineSample]
    private let summary: SlotSampleSummary
    private let window: ClosedRange<Date>?

    public init(samples: [SlotTimelineSample], summary: SlotSampleSummary, window: ClosedRange<Date>? = nil) {
        self.samples = samples
        self.summary = summary
        self.window = window
    }

    public var body: some View {
        HStack(spacing: Spacing.l) {
            plot(title: "CPU %") {
                Chart(shown, id: \.at) { LineMark(x: .value("Time", $0.at), y: .value("CPU %", $0.cpuPercent)) }
            }
            plot(title: "GB") {
                Chart(shown, id: \.at) {
                    LineMark(x: .value("Time", $0.at), y: .value("GB", Double($0.footprintBytes) / 1_000_000_000))
                        .foregroundStyle(.orange)
                }
            }
        }
        .frame(height: 80)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("CPU \(summary.cpu), memory \(summary.memory)", bundle: #bundle))
    }

    /// Without what lies before the window: a mark outside its domain would draw past the plot.
    private var shown: [SlotTimelineSample] {
        window.map { window in samples.filter { $0.at >= window.lowerBound } } ?? samples
    }

    @ViewBuilder private func plot(title: String, @ViewBuilder chart: () -> some View) -> some View {
        if let window {
            // A sample newer than the clock that set the window still fits.
            chart()
                .chartXScale(domain: window.lowerBound...max(window.upperBound, samples.last?.at ?? window.upperBound))
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .padding(.top, Spacing.l)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
                .overlay(alignment: .topLeading) {
                    Text(verbatim: title).font(.caption2).foregroundStyle(.tertiary).padding(Spacing.xs)
                }
        } else {
            chart().chartXAxis(.hidden)
        }
    }
}
