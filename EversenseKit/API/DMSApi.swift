import Foundation
import LoopKit
import UIKit

/// Failure of a DMS/Now request that never produced a usable result, so
/// callers can tell it from a legitimately empty response.
enum DMSApiError: Error, LocalizedError {
    case notAuthenticated
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "Not authenticated - sign in to Eversense DMS first"
        case .invalidURL:
            return "Could not create request URL"
        }
    }
}

enum DMSUploadResult: Equatable {
    case success
    /// The server understood the request but did not accept the data (HTTP error or business error).
    case rejected(String)
    /// The request never reached the server (no network, auth failure, invalid URL, ...).
    case networkError(String)
    /// The request could not be build or something else is preventing upload
    case other(String)

    var isSuccess: Bool {
        self == .success
    }
}

enum DMSApi {
    private static let logger = EversenseLogger(category: "DMSApi")

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.timeZone = TimeZone(identifier: "GMT")!
        return formatter
    }()

    static func uploadAppValues(cgmManager: EversenseCGMManager) async -> DMSUploadResult {
        let hostApp = HostApp.current
        let body = await UploadAppValuesRequest(
            Active: true,
            AppOS: "iOS",
            AppOSVersion: UIDevice.current.systemVersion,
            AppName: hostApp.name,
            AppVersion: hostApp.version,
            AppReserveField1: Self.generateLocaleTimezone(),
            DeviceType: Self.getDeviceType(),
            AutoSync: 0
        )

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard let url = URL(string: "\(ecmsUrl)api/v1/App/Upsert") else {
                logger.error("Could not create URL...")
                return .other("Could not create URL")
            }

            let ecmsBody = await ECMSAppUpsertRequest(
                appData: .init(
                    appName: "MMA", // Server contract: first-party name, not the host app.
                    appOSVersion: UIDevice.current.systemVersion,
                    appOs: "iOS",
                    appReserveField1: Self.generateLocaleTimezone(),
                    appVersion: hostApp.version,
                    deviceType: Self.getDeviceType(),
                    isActive: true
                )
            )

            return await doUploadRequest(
                cgmManager: cgmManager,
                method: "PUT",
                url: url,
                body: ecmsBody,
                ecmsEnvelope: true
            )
        }

        guard let url = URL(string: "\(cgmManager.state.apiZone.careUrl)PutAppValues") else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        return await doUploadRequest(cgmManager: cgmManager, method: "POST", url: url, body: body, ecmsEnvelope: false)
    }

    static func uploadCurrentValues(cgmManager: EversenseCGMManager, reading: CGMReading) async -> DMSUploadResult {
        let body = UploadCurrentGlucoseRequest(
            CurrentGlucose: Int(reading.glucoseInMgDl),
            CGTime: dateFormatter.string(from: reading.datetime),
            GlucoseTrend: mapTrend(reading.trend),
            SignalStrength: Int(cgmManager.state.signalStrength.rawValue),
            BatteryStrength: cgmManager.state.batteryPercentage,
            IsTransmitterConnected: true
        )

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard let url = URL(string: "\(ecmsUrl)api/v1/CurrentGlucoseValues/Upsert") else {
                logger.error("Could not create URL...")
                return .other("Could not create URL")
            }

            let ecmsBody = ECMSCurrentGlucoseValuesUpsertRequest(
                currentGlucoseValuesData: .init(
                    currentGlucose: Int(reading.glucoseInMgDl),
                    cgTime: dateFormatter.string(from: reading.datetime),
                    glucoseTrend: mapTrend(reading.trend),
                    signalStrength: Int(cgmManager.state.signalStrength.rawValue),
                    batteryStrength: cgmManager.state.batteryPercentage,
                    unit: 1, // mg/dL
                    isTransmitterConnected: true
                )
            )

            return await doUploadRequest(
                cgmManager: cgmManager,
                method: "PUT",
                url: url,
                body: ecmsBody,
                ecmsEnvelope: true
            )
        }

        guard let url = URL(string: "\(cgmManager.state.apiZone.careUrl)PutCurrentValues") else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        return await doUploadRequest(cgmManager: cgmManager, method: "POST", url: url, body: body, ecmsEnvelope: false)
    }

    static func uploadDeviceEvents(
        cgmManager: EversenseCGMManager,
        readings: [CGMReading],
        calibrations: [CalibrationEvent],
        alerts: [ActiveAlarm]
    ) async -> DMSUploadResult {
        guard let transmitterId = cgmManager.state.transmitterId else {
            logger.error("transmitterId is nil")
            return .other("transmitterId is nil")
        }

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            return await uploadDeviceEventsViaECMS(
                cgmManager: cgmManager,
                ecmsUrl: ecmsUrl,
                transmitterId: transmitterId,
                readings: readings,
                calibrations: calibrations,
                alerts: alerts
            )
        }

        guard let url = URL(string: "\(cgmManager.state.apiZone.careUrl)PutDeviceEvents") else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        return await doUploadRequest(
            cgmManager: cgmManager,
            method: "POST",
            url: url,
            body: UploadDeviceEventRequest(
                deviceType: "SMSIMeter",
                deviceName: "Senseonics Transmitter",
                deviceID: transmitterId,
                offsetBytes: buildOffsetBytes(),
                sgBytes: buildSgBytes(readings: readings, sensorId: cgmManager.state.sensorId),
                mgBytes: buildEmptyMgBytes(calibrations: calibrations),
                patientBytes: buildEmptyPatientBytes(),
                alertBytes: buildAlertBytes(alerts: alerts, sensorId: cgmManager.state.sensorId),
                algorithmVersion: cgmManager.state.is365 ? "10" : "1"
            ),
            ecmsEnvelope: false
        )
    }

    private static func uploadDeviceEventsViaECMS(
        cgmManager: EversenseCGMManager,
        ecmsUrl: String,
        transmitterId: String,
        readings: [CGMReading],
        calibrations: [CalibrationEvent],
        alerts: [ActiveAlarm]
    ) async -> DMSUploadResult {
        guard
            let glucoseDataURL = URL(string: "\(ecmsUrl)api/v1/GlucoseData/Post"),
            let calibrationDataURL = URL(string: "\(ecmsUrl)api/v1/CalibrationData/Post"),
            let alertURL = URL(string: "\(ecmsUrl)api/v1/Alert/Post"),
            let transmitterInfoURL = URL(string: "\(ecmsUrl)api/v1/TransmitterInfo/Upsert"),
            let sensorInfoURL = URL(string: "\(ecmsUrl)api/v1/SensorInfo/Upsert")
        else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        guard let version = cgmManager.state.version else {
            logger.error("version is nil")
            return .other("version is nil")
        }

        var lastGlucoseRecordNumber: Int?
        var lastCalibrationRecordNumber: Int?

        if !transmitterId.isEmpty, !readings.isEmpty {
            let firstRecordNumber = ECMSRecordNumberStore.nextRecordNumber(transmitterId: transmitterId, logType: .glucose)
            lastGlucoseRecordNumber = firstRecordNumber + readings.count - 1
            let items: [[ECMSCanonicalField]] = readings.enumerated().map { index, reading in
                [
                    ("recordNumber", .int(firstRecordNumber + index)),
                    ("eventDate", .string(dateFormatter.string(from: reading.datetime))),
                    ("value", .int(Int(reading.glucoseInMgDl)))
                ]
            }

            for chunk in ECMSChunker.chunks(of: items) {
                let result = await doUploadRequest(
                    cgmManager: cgmManager,
                    method: "POST",
                    url: glucoseDataURL,
                    body: ecmsEventBody(arrayKey: "glucoseData", items: chunk, transmitterId: transmitterId),
                    ecmsEnvelope: true
                )
                if !result.isSuccess {
                    return result
                }
            }
        }

        if !transmitterId.isEmpty, !calibrations.isEmpty {
            let firstRecordNumber = ECMSRecordNumberStore.nextRecordNumber(transmitterId: transmitterId, logType: .calibration)
            lastCalibrationRecordNumber = firstRecordNumber + calibrations.count - 1
            let items: [[ECMSCanonicalField]] = calibrations.enumerated().map { index, calibration in
                [
                    ("recordNumber", .int(firstRecordNumber + index)),
                    ("eventDate", .string(dateFormatter.string(from: calibration.datetime))),
                    ("value", .int(Int(calibration.glucoseInMgDl))),
                    ("eventTypeId", .int(10)),
                    ("flags", .int(0)),            // app sends a stored event custom field; iOS has no equivalent, so 0 as the non-null default
                    ("meterIdentifier", .int(0))   // fixed 0 in app
                ]
            }

            for chunk in ECMSChunker.chunks(of: items) {
                let result = await doUploadRequest(
                    cgmManager: cgmManager,
                    method: "POST",
                    url: calibrationDataURL,
                    body: ecmsEventBody(arrayKey: "calibrationData", items: chunk, transmitterId: transmitterId),
                    ecmsEnvelope: true
                )
                if !result.isSuccess {
                    return result
                }
            }
        }

        if !alerts.isEmpty {
            // App ordering quirk: alerts are uploaded in reverse order.
            let items: [[ECMSCanonicalField]] = alerts.reversed().map { alert in
                [
                    ("alertName", .string(alert.code.title)),
                    ("alertNumber", .string(String(alert.code.dmsCode))),
                    ("metaData", .null),
                    ("dateTime", .string(dateFormatter.string(from: alert.datetime))),
                    ("currentPhase", .null),
                    ("rawTypeId", .null),
                    ("rawData", .null)
                ]
            }

            for chunk in ECMSChunker.chunks(of: items) {
                let result = await doUploadRequest(
                    cgmManager: cgmManager,
                    method: "POST",
                    url: alertURL,
                    body: ecmsBody(arrayKey: "alertData", items: chunk, transmitterId: transmitterId, sensorId: cgmManager.state.sensorId),
                    ecmsEnvelope: true
                )
                if !result.isSuccess {
                    return result
                }
            }
        }

        let transmitterInfoResult = await doUploadRequest(
            cgmManager: cgmManager,
            method: "PUT",
            url: transmitterInfoURL,
            body: ECMSTransmitterInfoUpsertRequest(
                transmitterInfoData: .init(
                    algorithmParameterFormatVersion: cgmManager.state.algorithmParameterFormatVersion ?? 0,
                    currentCalibrationPhase: cgmManager.state.dmsCalibrationPhase
                        ?? Self.calibrationPhaseName(cgmManager.state.calibrationPhase),
                    isActive: true,
                    lastFaultCritical: "",
                    samplingInterval: 300,
                    startCalibrationPhaseDt: cgmManager.state.calibrationPhaseStart.map { dateFormatter.string(from: $0) }
                        ?? Self.invalidGMTDate,
                    transmitterAddress: "",
                    transmitterModelNo: cgmManager.state.transmitterModelNumber ?? "",
                    transmitterName: cgmManager.state.bleNameString ?? "",
                    transmitterOperationStartDate: cgmManager.state.transmitterOperationStart
                        .map { dateFormatter.string(from: $0) },
                    transmitterSNo: transmitterId,
                    transmitterVersionExtnNo: "",
                    transmitterVersionNo: version
                )
            ),
            ecmsEnvelope: true
        )
        if !transmitterInfoResult.isSuccess {
            return transmitterInfoResult
        }

        let sensorSNo = Self.romeSensorId(cgmManager.state.sensorId)
        let activatedAt = cgmManager.state.activatedAt
        let sensorInfoResult = await doUploadRequest(
            cgmManager: cgmManager,
            method: "PUT",
            url: sensorInfoURL,
            body: ECMSSensorInfoUpsertRequest(
                sensorInfoData: .init(
                    linkedSensorId: sensorSNo,
                    isActive: true,
                    sensorSNo: sensorSNo,
                    insertionDateTime: activatedAt == .distantPast ? Self.invalidGMTDate : dateFormatter.string(from: activatedAt),
                    unlinkedSensorId: "",
                    timeZoneInfo: Self.generateLocaleTimezone()
                )
            ),
            ecmsEnvelope: true
        )
        if !sensorInfoResult.isSuccess {
            return sensorInfoResult
        }

        if let lastGlucoseRecordNumber {
            ECMSRecordNumberStore.commitRecordNumber(transmitterId: transmitterId, logType: .glucose, lastUsed: lastGlucoseRecordNumber)
        }
        if let lastCalibrationRecordNumber {
            ECMSRecordNumberStore.commitRecordNumber(transmitterId: transmitterId, logType: .calibration, lastUsed: lastCalibrationRecordNumber)
        }

        return .success
    }

    static func uploadBatteryLogs(
        cgmManager: EversenseCGMManager,
        batteryLogs: [BatteryReadings]
    ) async -> DMSUploadResult {
        guard let transmitterId = cgmManager.state.transmitterId else {
            logger.error("transmitterId is nil")
            return .other("transmitterId is nil")
        }

        guard let version = cgmManager.state.version else {
            logger.error("version is nil")
            return .other("version is nil")
        }

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard !transmitterId.isEmpty else {
                return .success
            }

            let items: [[ECMSCanonicalField]] = batteryLogs.map { log in
                [
                    ("recordNumber", .int(Int(log.recordId))),
                    ("fwVersion", .string(version)),
                    ("txTimestamp", .string(dateFormatter.string(from: log.datetime))),
                    ("mmaTimestamp", .string(dateFormatter.string(from: Date.now))),
                    ("batteryLogs", .string(log.value.base64EncodedString()))
                ]
            }

            for chunk in ECMSChunker.chunks(of: items) {
                let result = await uploadECMSDiagnosticLogs(
                    cgmManager: cgmManager,
                    ecmsUrl: ecmsUrl,
                    endpoint: "PostBatteryLogs",
                    body: ecmsBody(arrayKey: "batteryLogs", items: chunk, transmitterId: transmitterId, sensorId: cgmManager.state.sensorId)
                )
                if !result.isSuccess {
                    return result
                }
            }

            return .success
        }

        guard let url = URL(string: "\(cgmManager.state.apiZone.diagnosticUrl)PostBatteryLogs") else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        return await doUploadRequest(
            cgmManager: cgmManager,
            method: "POST",
            url: url,
            body: batteryLogs.map {
                UploadBatteryLogRequest(
                    MMATimestamp: dateFormatter.string(from: Date.now),
                    TransmitterId: transmitterId,
                    BatteryLogs: $0.value.base64EncodedString(),
                    RecordNumber: Int($0.recordId),
                    TxTimestamp: dateFormatter.string(from: $0.datetime),
                    SensorId: cgmManager.state.sensorId.base64EncodedString(),
                    FWVersion: version
                )
            },
            ecmsEnvelope: false
        )
    }

    static func uploadEssentailLogs(
        cgmManager: EversenseCGMManager,
        essentailLogs: [CGMReading]
    ) async -> DMSUploadResult {
        guard let transmitterId = cgmManager.state.transmitterId else {
            logger.error("transmitterId is nil")
            return .other("transmitterId is nil")
        }

        guard let version = cgmManager.state.version else {
            logger.error("version is nil")
            return .other("version is nil")
        }

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard !transmitterId.isEmpty else {
                return .success
            }

            let firstRecordNumber = ECMSRecordNumberStore.nextRecordNumber(transmitterId: transmitterId, logType: .essential)
            let items: [[ECMSCanonicalField]] = essentailLogs.enumerated().map { index, log in
                [
                    ("mmaTimestamp", .string(dateFormatter.string(from: Date.now))),
                    ("recordNumber", .int(firstRecordNumber + index)),
                    ("glucoseValue", .int(Int(log.glucoseInMgDl))),
                    ("glucoseDateTime", .string(dateFormatter.string(from: log.datetime))),
                    ("fwVersion", .string(version)),
                    ("essentialLog", .string(log.raw))
                ]
            }

            for chunk in ECMSChunker.chunks(of: items) {
                let result = await uploadECMSDiagnosticLogs(
                    cgmManager: cgmManager,
                    ecmsUrl: ecmsUrl,
                    endpoint: "PostEssentialLogs",
                    body: ecmsBody(arrayKey: "essentialLogs", items: chunk, transmitterId: transmitterId, sensorId: cgmManager.state.sensorId)
                )
                if !result.isSuccess {
                    return result
                }
            }

            ECMSRecordNumberStore.commitRecordNumber(
                transmitterId: transmitterId,
                logType: .essential,
                lastUsed: firstRecordNumber + essentailLogs.count - 1
            )
            return .success
        }

        guard let url = URL(string: "\(cgmManager.state.apiZone.diagnosticUrl)PostEssentialLogs") else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        return await doUploadRequest(
            cgmManager: cgmManager,
            method: "POST",
            url: url,
            body: essentailLogs.map {
                UploadEssentailLogRequest(
                    EssentialLog: $0.raw,
                    TransmitterId: transmitterId,
                    Timestamp: dateFormatter.string(from: Date.now),
                    CurrentGlucoseDateTime: dateFormatter.string(from: $0.datetime),
                    CurrentGlucoseValue: Int($0.glucoseInMgDl),
                    SensorId: "0000000000000000",
                    FWVersion: version
                )
            },
            ecmsEnvelope: false
        )
    }

    static func uploadAlgorithmLogs(
        cgmManager: EversenseCGMManager,
        rawGlucoseLogs: [RawGlucoseReading]
    ) async -> DMSUploadResult {
        guard let transmitterId = cgmManager.state.transmitterId else {
            logger.error("transmitterId is nil")
            return .other("transmitterId is nil")
        }

        guard let version = cgmManager.state.version else {
            logger.error("version is nil")
            return .other("version is nil")
        }

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard !transmitterId.isEmpty else {
                return .success
            }

            let items: [[ECMSCanonicalField]] = rawGlucoseLogs.map { log in
                [
                    ("recordNumber", .int(Int(log.recordId))),
                    ("mmaTimestamp", .string(dateFormatter.string(from: Date.now))),
                    ("glucoseValue", .int(0)),
                    ("glucoseDateTime", .string(dateFormatter.string(from: log.datetime))),
                    ("fwVersion", .string(version)),
                    ("algoLogs", .string(log.algoLog))
                ]
            }

            for chunk in ECMSChunker.chunks(of: items) {
                let result = await uploadECMSDiagnosticLogs(
                    cgmManager: cgmManager,
                    ecmsUrl: ecmsUrl,
                    endpoint: "PostAlgorithmLogs",
                    body: ecmsBody(arrayKey: "algorithmLogs", items: chunk, transmitterId: transmitterId, sensorId: cgmManager.state.sensorId)
                )
                if !result.isSuccess {
                    return result
                }
            }

            return .success
        }

        guard let url = URL(string: "\(cgmManager.state.apiZone.diagnosticUrl)PostAlgorithmLogs") else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        return await doUploadRequest(
            cgmManager: cgmManager,
            method: "POST",
            url: url,
            body: rawGlucoseLogs.map {
                UploadAlgorihmLogRequest(
                    AlgoLogHexString: $0.algoLog,
                    FWVersion: version,
                    GlucoseDateTime: dateFormatter.string(from: $0.datetime),
                    GlucoseValue: 0,
                    Timestamp: dateFormatter.string(from: Date.now),
                    RecordNumber: $0.recordId,
                    SensorId: cgmManager.state.sensorId.base64EncodedString(),
                    TransmitterId: transmitterId
                )
            },
            ecmsEnvelope: false
        )
    }

    private static func uploadECMSDiagnosticLogs(
        cgmManager: EversenseCGMManager,
        ecmsUrl: String,
        endpoint: String,
        body: Data
    ) async -> DMSUploadResult {
        guard let url = URL(string: "\(ecmsUrl)api/v1/DiagnosticLog/\(endpoint)") else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        return await doUploadRequest(
            cgmManager: cgmManager,
            method: "POST",
            url: url,
            body: body,
            ecmsEnvelope: true
        )
    }

    // Assembles an ECMS wrapper body; the item serialization is produced once and reused for both the wire body and mD5Hash.
    private static func ecmsBody(arrayKey: String, items: [[ECMSCanonicalField]], transmitterId: String, sensorId: Data) -> Data {
        let itemsJSON = ECMSCanonicalJSON.arrayString(items)
        let md5Hash = ECMSCanonicalJSON.md5Hex(itemsJSON)

        var json = "{\(ECMSCanonicalJSON.quotedString(arrayKey)):\(itemsJSON)"
        json += ",\"sensorSNo\":\(ECMSCanonicalJSON.quotedString(romeSensorId(sensorId)))"
        json += ",\"transmitterSNo\":\(ECMSCanonicalJSON.quotedString(transmitterId))"
        json += ",\"mD5Hash\":\"\(md5Hash)\"}"

        return Data(json.utf8)
    }

    private static func ecmsEventBody(arrayKey: String, items: [[ECMSCanonicalField]], transmitterId: String) -> Data {
        let itemsJSON = ECMSCanonicalJSON.arrayString(items)
        let md5Hash = ECMSCanonicalJSON.md5Hex(itemsJSON)

        var json = "{\(ECMSCanonicalJSON.quotedString(arrayKey)):\(itemsJSON)"
        json += ",\"unit\":0" // app sends 0; not derived from mg/dL vs mmol/L
        json += ",\"transmitterSNo\":\(ECMSCanonicalJSON.quotedString(transmitterId))"
        json += ",\"mD5Hash\":\"\(md5Hash)\"}"

        return Data(json.utf8)
    }

    private static func doUploadRequest(
        cgmManager: EversenseCGMManager,
        method: String,
        url: URL,
        body: any Codable,
        ecmsEnvelope: Bool
    ) async -> DMSUploadResult {
        do {
            return await doUploadRequest(
                cgmManager: cgmManager,
                method: method,
                url: url,
                body: try JSONEncoder().encode(body),
                ecmsEnvelope: ecmsEnvelope
            )
        } catch {
            logger.error("Failed to encode \(String(describing: url.pathComponents.last)) request: \(error.localizedDescription)")
            return .networkError(error.localizedDescription)
        }
    }

    private static func doUploadRequest(
        cgmManager: EversenseCGMManager,
        method: String,
        url: URL,
        body: Data,
        ecmsEnvelope: Bool
    ) async -> DMSUploadResult {
        guard let token = await getAccessToken(cgmManager: cgmManager) else {
            return .networkError("Not authenticated")
        }

        do {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.httpBody = body

            let (data, response) = try await URLSession.shared.data(for: request)
            logger
                .info(
                    "Server response \(String(describing: url.pathComponents.last)): \((response as? HTTPURLResponse)?.statusCode ?? -1), data: \(String(data: data, encoding: .utf8) ?? "No data")"
                )

            return evaluate(data: data, response: response, ecmsEnvelope: ecmsEnvelope)
        } catch {
            logger.error("Failed to \(String(describing: url.pathComponents.last)) logs: \(error.localizedDescription)")
            return .networkError(error.localizedDescription)
        }
    }

    /// Classifies a DMS response. Only an HTTP 2xx without an explicit failure flag is accepted;
    /// anything else keeps the caller's pending batch intact so it can be retried.
    private static func evaluate(data: Data, response: URLResponse, ecmsEnvelope: Bool) -> DMSUploadResult {
        guard let http = response as? HTTPURLResponse else {
            return .networkError("Invalid response type")
        }

        let body = String(data: data, encoding: .utf8) ?? "No data"
        guard (200 ..< 300).contains(http.statusCode) else {
            return .rejected("HTTP \(http.statusCode): \(body)")
        }

        guard ecmsEnvelope, let envelope = try? JSONDecoder().decode(ECMSEnvelopeStatus.self, from: data) else {
            return .success
        }

        guard envelope.success != false else {
            let reasons = (envelope.errors ?? []).map(\.summary).filter { !$0.isEmpty }
            let message = reasons.isEmpty ? "ECMS success=false" : reasons.joined(separator: "; ")
            logger.error("ECMS rejected request: \(message) (response: \(body))")
            return .rejected(message)
        }

        return .success
    }

    /// Fetches the follower lists. Throws when the request or decoding fails;
    /// an empty result means the account genuinely has no followers.
    public static func updateFollowers(cgmManager: EversenseCGMManager) async throws -> [NowFollowerUI] {
        guard let token = await getAccessToken(cgmManager: cgmManager) else {
            throw DMSApiError.notAuthenticated
        }

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            return try await getNowAppFollowers(token: token, ecmsUrl: ecmsUrl)
        }

        return try await getLegacyFollowers(cgmManager: cgmManager, token: token)
    }

    private static func getNowAppFollowers(token: String, ecmsUrl: String) async throws -> [NowFollowerUI] {
        guard
            let urlActive = URL(string: "\(ecmsUrl)api/v1/NowApp/GetActiveNowUserList"),
            let urlPending = URL(string: "\(ecmsUrl)api/v1/NowApp/GetPendingNowUserList")
        else {
            logger.error("Could not create NowApp URL...")
            throw DMSApiError.invalidURL
        }

        let activeData = try await authorizedGET(url: urlActive, token: token)
        let pendingData = try await authorizedGET(url: urlPending, token: token)

        // Lenient per record: one malformed entry must not wipe the list.
        let active = try LenientDecoding.decodeECMSArray(NowUser.self, from: activeData)
        let pending = try LenientDecoding.decodeECMSArray(NowUser.self, from: pendingData)
        if active.skipped + pending.skipped > 0 {
            logger.warning("NowApp follower list contained malformed records - skipped: \(active.skipped + pending.skipped)")
        }

        let followers = active.items.map {
            NowFollowerUI(
                FollowerEmail: $0.followerEmail,
                ReferenceName: $0.referenceName,
                isPending: false
            )
        }
        let pendingFollowers = pending.items.map {
            NowFollowerUI(
                FollowerEmail: $0.followerEmail,
                ReferenceName: $0.referenceName,
                isPending: true
            )
        }

        return followers + pendingFollowers
    }

    private static func getLegacyFollowers(cgmManager: EversenseCGMManager, token: String) async throws -> [NowFollowerUI] {
        guard let urlFollowers = URL(string: "\(cgmManager.state.apiZone.careUrl)GetMyFollowerPatientList") else {
            logger.error("Could not create follower URL...")
            throw DMSApiError.invalidURL
        }

        guard let urlPending = URL(string: "\(cgmManager.state.apiZone.careUrl)GetMyPendingFollowerPatientList")
        else {
            logger.error("Could not create URL...")
            throw DMSApiError.invalidURL
        }

        let dataFollower = try await authorizedGET(url: urlFollowers, token: token)
        let dataPending = try await authorizedGET(url: urlPending, token: token)

        // Lenient per record: one malformed entry must not wipe the list.
        let followersData = try LenientDecoding.decodeArray(NowFollower.self, from: dataFollower)
        let pendingData = try LenientDecoding.decodeArray(NowFollower.self, from: dataPending)
        if followersData.skipped + pendingData.skipped > 0 {
            logger.warning("Follower list contained malformed records - skipped: \(followersData.skipped + pendingData.skipped)")
        }

        let followers = followersData.items.map {
            NowFollowerUI(
                FollowerEmail: $0.FollowerEmail,
                ReferenceName: $0.ReferenceName,
                isPending: false
            )
        }
        let pending = pendingData.items.map {
            NowFollowerUI(
                FollowerEmail: $0.FollowerEmail,
                ReferenceName: $0.ReferenceName,
                isPending: true
            )
        }

        return followers + pending
    }

    /// Invites a follower. Throws when the invite was not accepted, so the
    /// caller can surface the failure instead of closing as if it succeeded.
    public static func inviteFollower(cgmManager: EversenseCGMManager, fullName: String, email: String) async throws {
        guard let token = await getAccessToken(cgmManager: cgmManager) else {
            throw DMSApiError.notAuthenticated
        }

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard let url = URL(string: "\(ecmsUrl)api/v1/NowApp/Invite") else {
                logger.error("Could not create URL...")
                throw DMSApiError.invalidURL
            }

            try await doAuthorizedRequest(
                method: "PUT",
                url: url,
                token: token,
                body: NowAppInviteRequest(
                    InviteNowSubscribersUser: .init(
                        LangCode: "en",
                        ReferenceName: fullName,
                        SenderEmail: email
                    )
                ),
                errorContext: "NowApp/Invite"
            )
            return
        }

        guard let url =
            URL(
                string: "\(cgmManager.state.apiZone.careUrl)PutVerificationCode_V2?SenderEmail=\(email)&ReferenceName=\(fullName)&LangCode=en"
            )
        else {
            logger.error("Could not create URL...")
            throw DMSApiError.invalidURL
        }

        try await doAuthorizedRequest(method: "POST", url: url, token: token, body: nil, errorContext: "PutVerificationCode_V2")
    }

    /// Removes a follower. Throws when the request was not accepted, so the
    /// caller can surface the failure instead of reporting false success.
    public static func removeFollower(cgmManager: EversenseCGMManager, email: String) async throws {
        guard let token = await getAccessToken(cgmManager: cgmManager) else {
            throw DMSApiError.notAuthenticated
        }

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard let url = URL(string: "\(ecmsUrl)api/v1/NowApp/UpdateStatus") else {
                logger.error("Could not create URL...")
                throw DMSApiError.invalidURL
            }

            try await doAuthorizedRequest(
                method: "PUT",
                url: url,
                token: token,
                body: NowAppUpdateStatusRequest(status: 2, followerEmail: email),
                errorContext: "NowApp/UpdateStatus"
            )
            return
        }

        guard let url = URL(string: "\(cgmManager.state.apiZone.careUrl)UpdateStatus?FollowerEmail=\(email)&Status=2")
        else {
            logger.error("Could not create URL...")
            throw DMSApiError.invalidURL
        }

        try await doAuthorizedRequest(method: "POST", url: url, token: token, body: nil, errorContext: "UpdateStatus")
    }

    private static func authorizedGET(url: URL, token: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            let message =
                "Got invalid response from \(url.lastPathComponent): \((response as? HTTPURLResponse)?.statusCode ?? -1) \(String(data: data, encoding: .utf8) ?? "No data")"

            logger.error(message)
            throw URLError(.badServerResponse)
        }

        return data
    }

    /// Performs an authorized request. Throws when the request fails or the
    /// server rejects it, so callers never mistake a failure for success.
    private static func doAuthorizedRequest(method: String, url: URL, token: String, body: (any Encodable)?, errorContext: String) async throws {
        do {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            if let body {
                request.httpBody = try JSONEncoder().encode(body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode < 400 else {
                let message =
                    "Got invalid response from \(errorContext): \((response as? HTTPURLResponse)?.statusCode ?? -1) \(String(data: data, encoding: .utf8) ?? "No data")"

                logger.error(message)
                throw URLError(.badServerResponse)
            }

        } catch {
            logger.error("Failed to \(errorContext): \(error.localizedDescription)")
            throw error
        }
    }

    private static let tokenRefreshLock = NSLock()
    private static var tokenRefreshTask: (id: UUID, task: Task<String?, Never>)?

    private struct TokenRefreshRegistration {
        let id: UUID
        let task: Task<String?, Never>
    }

    private static func getAccessToken(cgmManager: EversenseCGMManager) async -> String? {
        if let token = validCachedToken(cgmManager: cgmManager) {
            return token
        }

        let (cachedToken, registration) = beginTokenRefresh(cgmManager: cgmManager)
        guard let registration else {
            return cachedToken
        }

        let result = await registration.task.value
        finishTokenRefresh(registration)

        return result
    }

    private static func beginTokenRefresh(
        cgmManager: EversenseCGMManager
    ) -> (cachedToken: String?, registration: TokenRefreshRegistration?) {
        tokenRefreshLock.lock()
        defer { tokenRefreshLock.unlock() }

        if let token = validCachedToken(cgmManager: cgmManager) {
            return (token, nil)
        }

        if let existing = tokenRefreshTask {
            return (nil, TokenRefreshRegistration(id: existing.id, task: existing.task))
        }

        let id = UUID()
        let task = Task<String?, Never> {
            await Self.performTokenRefresh(cgmManager: cgmManager)
        }
        tokenRefreshTask = (id, task)

        return (nil, TokenRefreshRegistration(id: id, task: task))
    }

    private static func finishTokenRefresh(_ registration: TokenRefreshRegistration) {
        tokenRefreshLock.lock()
        if tokenRefreshTask?.id == registration.id {
            tokenRefreshTask = nil
        }
        tokenRefreshLock.unlock()
    }

    private static func validCachedToken(cgmManager: EversenseCGMManager) -> String? {
        guard let accessToken = cgmManager.state.accessToken,
              let expiration = cgmManager.state.accessTokenExpiration,
              expiration.timeIntervalSinceNow > 0
        else {
            return nil
        }

        return accessToken
    }

    private static func performTokenRefresh(cgmManager: EversenseCGMManager) async -> String? {
        guard let credentials = cgmManager.keychain.getEversenseCredentials() else {
            logger.error("User not logged in...")
            return nil
        }

        do {
            let response = try await AuthenticationApi.login(
                cgmManager: cgmManager,
                username: credentials.username,
                password: credentials.password
            )

            // A non-positive expires_in means the token is already expired;
            // caching it would trigger a refresh storm.
            guard let expiration = response.tokenExpiration else {
                logger.error("Auth response had a non-positive expires_in - not caching token")
                return nil
            }

            cgmManager.updateState {
                $0.accessToken = response.accessToken
                $0.accessTokenExpiration = expiration
            }

            return response.accessToken
        } catch {
            logger.error("Failed to re-authenticate: \(error.localizedDescription)")
            return nil
        }
    }

    private static let invalidGMTDate = "2000-01-01T00:00:00"

    private static func romeSensorId(_ sensorId: Data) -> String {
        guard sensorId.count == 8, sensorId.contains(where: { $0 != 0 }) else {
            return "0000000000000000"
        }
        return sensorId.map { String(format: "%02X", $0) }.joined()
    }

    private static func calibrationPhaseName(_ phase: CalibrationPhase) -> String {
        switch phase {
        case .WARM_UP: return "Warm Up"
        case .DAILY_CALIBRATION: return "Daily Calibration"
        case .INITIALIZATION: return "Initialization"
        case .SUSPICIOUS: return "Suspicious Fingerstick"
        case .UNKNOWN: return "Unknown"
        case .DEBUG: return "Debug/Test"
        case .DROPOUT: return "Dropout"
        }
    }

    private static func mapTrend(_ trend: GlucoseTrend?) -> Int {
        guard let trend else {
            return 0
        }

        // STALE=0, FALLING_FAST=1, FALLING=2, FLAT=3, RISING=4, RISING_FAST=5
        switch trend {
        case .downDown,
             .downDownDown:
            return 1
        case .down:
            return 2
        case .flat:
            return 3
        case .up:
            return 4
        case .upUp,
             .upUpUp:
            return 5
        }
    }

    private static func buildOffsetBytes() -> String {
        let tzOffsetSec = TimeZone.current.secondsFromGMT()
        return Int64(tzOffsetSec)
            .toData(length: 4)
            .base64EncodedString()
    }

    private static func buildEmptyPatientBytes() -> String {
        // Header: 9E 01 00 + count(2 bytes LE)  → 0 events
        let data = Data([0x9E, 0x01, 0x00, 0x00, 0x00])
        return data.base64EncodedString()
    }

    private static func buildEmptyMgBytes(calibrations: [CalibrationEvent]) -> String {
        // Header: 98 01 00 + count(2 bytes LE) + 00
        var data = Data([0x98, 0x01, 0x00])
        data.append(Int64(calibrations.count).toData(length: 2))
        data.append(0x00)

        let zeroInt16 = Int64(0).toData(length: 2)
        for (idx, r) in calibrations.enumerated() {
            data.append(Int64(idx + 1).toData(length: 2)) // record number (1-based)
            data.append(calcDateBytes(date: r.datetime)) // date
            data.append(calcTimeBytes(date: r.datetime)) // time
            data.append(Int64(r.glucoseInMgDl).toData(length: 2)) // glucose
            data.append(zeroInt16) // Padding
            data.append(Data([1, 0, 0, 0])) // Custom field
        }

        return data.base64EncodedString()
    }

    private static func buildAlertBytes(alerts: [ActiveAlarm], sensorId: Data) -> String {
        // Header: 93 01 00 + count(2 bytes LE) + sensorIdBytes + 00
        var data = Data([0x93, 0x01, 0x00])
        data.append(Int64(alerts.count).toData(length: 2))
        data.append(sensorId)
        data.append(0x00)

        let zeroInt16 = Int64(0).toData(length: 2)
        for (idx, r) in alerts.enumerated() {
            data.append(Int64(idx + 1).toData(length: 2)) // record number (1-based)
            data.append(calcDateBytes(date: r.datetime)) // date
            data.append(calcTimeBytes(date: r.datetime)) // time
            data.append(Data([r.code.dmsCode]))
            data.append(Int64(r.glucoseInMgDl).toData(length: 2)) // glucose
            data.append(zeroInt16) // Padding
            data.append(zeroInt16) // Padding
        }

        return data.base64EncodedString()
    }

    private static func buildSgBytes(readings: [CGMReading], sensorId: Data) -> String {
        // Header: 8C 00 01 00 00 + count (3 bytes LE)
        var data = Data([0x8C, 0x00, 0x01, 0x00, 0x00])
        data.append(Int64(readings.count).toData(length: 3))

        let zeroInt16 = Int64(0).toData(length: 2)
        for (idx, r) in readings.enumerated() {
            data.append(Int64(idx + 1).toData(length: 3)) // record number (1-based)
            data.append(calcDateBytes(date: r.datetime)) // date
            data.append(calcTimeBytes(date: r.datetime)) // time
            data.append(Int64(r.glucoseInMgDl).toData(length: 2)) // glucose
            data.append(0x00) // padding
            data.append(sensorId) // sensor ID

            // RAW_DATA_INDEX 1, 2, 3, 7, 8 (no raw ADC data available)
            for _ in 0 ..< 5 {
                data.append(zeroInt16)
            }

            // Accel values (2 bytes)
            data.append(zeroInt16)

            // AccelTemp (1 byte)
            data.append(0x00)

            // RAW_DATA_INDEX 4, 5, 6
            for _ in 0 ..< 3 {
                data.append(zeroInt16)
            }
        }

        return data.base64EncodedString()
    }

    private static func calcDateBytes(date: Date) -> Data {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "GMT")!
        let year = cal.component(.year, from: date)
        let month = cal.component(.month, from: date) // 1-12
        let day = cal.component(.day, from: date)
        var b1 = (year - 2000) << 1
        if month > 7 { b1 += 1 }
        let b0 = ((month & 7) << 5) | day
        return Data([UInt8(truncatingIfNeeded: b0), UInt8(truncatingIfNeeded: b1)])
    }

    private static func calcTimeBytes(date: Date) -> Data {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "GMT")!
        let hour = cal.component(.hour, from: date)
        let minute = cal.component(.minute, from: date)
        let second = cal.component(.second, from: date)
        let b0 = ((minute & 7) << 5) | (second / 2)
        let b1 = (hour << 3) | ((minute & 56) >> 3)
        return Data([UInt8(truncatingIfNeeded: b0), UInt8(truncatingIfNeeded: b1)])
    }

    private static func getDeviceType() -> String {
        var sys = utsname()
        uname(&sys)
        let mirror = Mirror(reflecting: sys.machine)
        let machine = mirror.children.reduce(into: "") { acc, child in
            guard let v = child.value as? Int8, v != 0 else { return }
            acc.append(Character(UnicodeScalar(UInt8(v))))
        }
        return machine.isEmpty ? "Unknown" : machine
    }

    private static func generateLocaleTimezone() -> String {
        let locale = Locale.current
        let timezone = TimeZone.current

        // Language/region identifier (e.g., "en-US")
        let languageCode = locale.language.languageCode?.identifier ?? "en"
        let regionCode = locale.region?.identifier ?? "US"
        let localeString = "\(languageCode)-\(regionCode)"

        // Timezone identifier (e.g., "America/Chicago")
        let timezoneIdentifier = timezone.identifier

        // UTC offset in minutes (e.g., -300 for UTC-5)
        let offsetSeconds = timezone.secondsFromGMT()
        let offsetMinutes = offsetSeconds / 60

        return "\(localeString)|\(timezoneIdentifier)|\(offsetMinutes)"
    }
}
