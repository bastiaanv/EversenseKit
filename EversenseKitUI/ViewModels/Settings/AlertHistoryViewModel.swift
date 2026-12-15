import HealthKit
import LoopKitUI
import SwiftUI

struct AlertGroup: Identifiable {
    let id = UUID()
    let date: String
    var items: [AlertHistoryItem]
}

struct AlertHistoryItem: Identifiable {
    let id = UUID()
    let time: String
    let alarmTitle: String
}

class AlertHistoryViewModel: ObservableObject {
    @Published var isLoading = true
    @Published var history: [AlertGroup] = []

    private var fetchTask: Task<Void, Never>?

    private let logger = EversenseLogger(category: "AlertHistoryViewModel")
    private let cgmManager: EversenseCGMManager
    init(cgmManager: EversenseCGMManager) {
        self.cgmManager = cgmManager
    }

    deinit {
        fetchTask?.cancel()
    }

    func start() {
        // Task-local: DateFormatter is not thread-safe across concurrent fetches.
        let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            return formatter
        }()

        let timeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            return formatter
        }()

        fetchTask?.cancel()
        fetchTask = Task { [weak self] in
            guard let self else {
                return
            }

            await MainActor.run {
                self.isLoading = true
                self.history = []
            }

            do {
                if cgmManager.state.is365 {
                    logger.info("[365] sending GetLogRangePacket...")

                    let packet = Eversense365.GetLogRangePacket(
                        communicationVersion: cgmManager.state.communicationProtocol,
                        logType: .Alerts
                    )
                    let rangeResponse: Eversense365.GetLogRangeResponse = try cgmManager.bluetoothManager.write(packet)

                    logger.info("[365] Got range - from: \(rangeResponse.rangeFrom), to: \(rangeResponse.rangeTo)")
                    let range = RangeCalculator.calculateRange(rangeFrom: rangeResponse.rangeFrom, rangeTo: rangeResponse.rangeTo)

                    guard range.from <= range.to else {
                        logger.warning("[365] No pages to fetch...")
                        await MainActor.run {
                            self.isLoading = false
                            self.history = []
                        }
                        return
                    }

                    logger.info("[365] Fetching range - from: \(range.from), to: \(range.to)")
                    let packet2 = Eversense365.GetAlertLogPacket(from: range.from, to: range.to)
                    let historyResponse: Eversense365.GetAlertLogResponse = try cgmManager.bluetoothManager.write(
                        packet2,
                        timeout: .seconds(15)
                    )

                    var tempHistory: [AlertGroup] = []
                    for item in historyResponse.alertHistory {
                        let historyItem = AlertHistoryItem(
                            time: timeFormatter.string(from: item.datetime),
                            alarmTitle: item.code.title
                        )

                        let date = dateFormatter.string(from: item.datetime)
                        if let index = tempHistory.firstIndex(where: { $0.date == date }) {
                            tempHistory[index].items.append(historyItem)
                        } else {
                            tempHistory.append(AlertGroup(
                                date: date,
                                items: [historyItem]
                            ))
                        }
                    }

                    await MainActor.run { [tempHistory] in
                        self.isLoading = false
                        self.history = tempHistory
                    }

                } else {
                    logger.info("[E3] sending GetLogRangePacket...")
                    let rangeResponse: EversenseE3.GetLogRangeResponse = try cgmManager.bluetoothManager
                        .write(EversenseE3.GetLogRangePacket(type: .calibration))

                    logger.info("[E3] Got range - from: \(rangeResponse.rangeFrom), to: \(rangeResponse.rangeTo)")
                    let range = RangeCalculator.calculateRange(rangeFrom: rangeResponse.rangeFrom, rangeTo: rangeResponse.rangeTo)

                    guard range.from <= range.to else {
                        logger.warning("[E3] No pages to fetch...")
                        await MainActor.run {
                            self.isLoading = false
                            self.history = []
                        }
                        return
                    }

                    logger.info("[E3] Fetching range - from: \(range.from), to: \(range.to)")
                    var tempHistory: [AlertGroup] = []
                    for index in range.from ... range.to {
                        let item: EversenseE3.GetAlertLogResponse = try cgmManager.bluetoothManager
                            .write(EversenseE3.GetAlertLogPacket(index: UInt16(index)))

                        let historyItem = AlertHistoryItem(
                            time: timeFormatter.string(from: item.datetime),
                            alarmTitle: item.alarm.title
                        )

                        let date = dateFormatter.string(from: item.datetime)
                        if let groupIndex = tempHistory.firstIndex(where: { $0.date == date }) {
                            tempHistory[groupIndex].items.append(historyItem)
                        } else {
                            tempHistory.append(AlertGroup(
                                date: date,
                                items: [historyItem]
                            ))
                        }
                    }

                    await MainActor.run { [tempHistory] in
                        self.isLoading = false
                        self.history = tempHistory
                    }
                }
            } catch {
                logger.error("Failed to fetch alert history: \(error)")
                await MainActor.run {
                    self.isLoading = false
                }
            }
        }
    }
}
