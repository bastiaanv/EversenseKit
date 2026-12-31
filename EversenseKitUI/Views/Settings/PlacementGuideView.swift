import Charts
import SwiftUI

@available(iOS 16.0, *) struct PlacementGuideView: View {
    @ObservedObject var viewModel: PlacementGuideViewModel

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .center) {
                Text(String(
                    localized: "Signal strength: %@", comment: "transmitter implant signal strength"
                ).replacingOccurrences(of: "%@", with: viewModel.strength.title))
                    .font(.headline)

                Text(String(
                    localized: "Last update: %@", comment: "label for last update"
                ).replacingOccurrences(of: "%@", with: viewModel.lastUpdate))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 50)

                Chart {
                    if viewModel.strengthRaw > 0 {
                        BarMark(
                            y: .value("Strength", viewModel.strengthRaw)
                        )
                    }
                }
                .foregroundStyle(.blue)
                .chartYScale(domain: [0, 100])
                .chartYAxis {
                    AxisMarks(values: [0, 25, 50, 75, 100])
                }
                .frame(width: 150, height: 400)
            }
        }
        .onDisappear {
            viewModel.stop()
        }
    }
}

// Used for iOS 15 or lower
struct PlacementGuideEmpty: View {
    var body: some View {
        VStack {}
    }
}
