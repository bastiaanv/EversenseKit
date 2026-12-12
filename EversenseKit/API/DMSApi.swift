import CryptoKit
import Foundation
import LoopKit
import UIKit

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

        // US uses the ECMS App Upsert endpoint; OUS keeps the legacy care endpoint
        // until its ECMS migration is available (see EversenseApiZone.ecmsUrl).
        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard let url = URL(string: "\(ecmsUrl)api/v1/App/Upsert") else {
                logger.error("Could not create URL...")
                return .other("Could not create URL")
            }

            return await doUploadRequest(
                cgmManager: cgmManager,
                method: "PUT",
                url: url,
                body: UploadAppDataRequest(AppData: [body]),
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

        // US uses the ECMS CurrentGlucoseValues Upsert endpoint; OUS keeps the legacy
        // care endpoint until its ECMS migration is available (see EversenseApiZone.ecmsUrl).
        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard let url = URL(string: "\(ecmsUrl)api/v1/CurrentGlucoseValues/Upsert") else {
                logger.error("Could not create URL...")
                return .other("Could not create URL")
            }

            return await doUploadRequest(
                cgmManager: cgmManager,
                method: "PUT",
                url: url,
                body: UploadCurrentGlucoseValuesRequest(CurrentGlucoseValuesData: [body]),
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

        // US: ECMS splits device events into per-type JSON endpoints. OUS keeps the
        // legacy PutDeviceEvents byte-packet endpoint until its ECMS migration is
        // available (see EversenseApiZone.ecmsUrl).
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

    /// Issues the ECMS per-type upload endpoints for a device-events batch. Succeeds
    /// only if every sub-request succeeds; the first failure is returned so the caller
    /// keeps its pending batch for retry. Sub-requests without data are skipped: iOS
    /// does not collect patient events, thresholds/user settings or sensor metrics for
    /// DMS upload, so PatientEvents/Post, UserSettings/Upsert and SensorMetrics/Upsert
    /// are intentionally not called. The legacy offsetBytes (timezone offset) has no
    /// ECMS destination and is dropped; transmitter timestamps are GMT.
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

        let sensorId = cgmManager.state.sensorId.base64EncodedString()

        if !readings.isEmpty {
            let entries = readings.map {
                UploadGlucoseDataRequest.GlucoseDataEntry(
                    EventDate: dateFormatter.string(from: $0.datetime),
                    GlucoseValue: Int($0.glucoseInMgDl),
                    SensorId: sensorId
                )
            }

            guard let md5Hash = try? md5Hex(of: entries) else {
                logger.error("Could not hash glucose data...")
                return .other("Could not hash glucose data")
            }

            let body = UploadGlucoseDataRequest(GlucoseData: entries, TransmitterSNo: transmitterId, MD5Hash: md5Hash)

            let result = await doUploadRequest(cgmManager: cgmManager, method: "POST", url: glucoseDataURL, body: body, ecmsEnvelope: true)
            if !result.isSuccess {
                return result
            }
        }

        if !calibrations.isEmpty {
            let entries = calibrations.map {
                UploadCalibrationDataRequest.CalibrationDataEntry(
                    EventDate: dateFormatter.string(from: $0.datetime),
                    GlucoseValue: Int($0.glucoseInMgDl),
                    EventTypeId: 10 // Calibration; the model has no manual-vs-automatic distinction
                )
            }

            guard let md5Hash = try? md5Hex(of: entries) else {
                logger.error("Could not hash calibration data...")
                return .other("Could not hash calibration data")
            }

            let body = UploadCalibrationDataRequest(CalibrationData: entries, MD5Hash: md5Hash)

            let result = await doUploadRequest(cgmManager: cgmManager, method: "POST", url: calibrationDataURL, body: body, ecmsEnvelope: true)
            if !result.isSuccess {
                return result
            }
        }

        if !alerts.isEmpty {
            let entries = alerts.map {
                UploadAlertRequest.AlertEntry(
                    AlertName: $0.code.title,
                    DateTime: dateFormatter.string(from: $0.datetime),
                    AlertNumber: Int($0.code.dmsCode),
                    GlucoseValue: Int($0.glucoseInMgDl)
                )
            }

            guard let md5Hash = try? md5Hex(of: entries) else {
                logger.error("Could not hash alert data...")
                return .other("Could not hash alert data")
            }

            let body = UploadAlertRequest(AlertData: entries, MD5Hash: md5Hash)

            let result = await doUploadRequest(cgmManager: cgmManager, method: "POST", url: alertURL, body: body, ecmsEnvelope: true)
            if !result.isSuccess {
                return result
            }
        }

        let transmitterInfoResult = await doUploadRequest(
            cgmManager: cgmManager,
            method: "PUT",
            url: transmitterInfoURL,
            body: UploadTransmitterInfoRequest(
                TransmitterInfoData: [
                    UploadTransmitterInfoRequest.TransmitterInfoEntry(
                        deviceType: "SMSIMeter",
                        deviceName: "Senseonics Transmitter",
                        deviceID: transmitterId,
                        FWVersion: version
                    )
                ]
            ),
            ecmsEnvelope: true
        )
        if !transmitterInfoResult.isSuccess {
            return transmitterInfoResult
        }

        let sensorInfoResult = await doUploadRequest(
            cgmManager: cgmManager,
            method: "PUT",
            url: sensorInfoURL,
            body: UploadSensorInfoRequest(
                SensorInfoData: [
                    UploadSensorInfoRequest.SensorInfoEntry(
                        SensorId: sensorId,
                        AlgorithmVersion: cgmManager.state.is365 ? "10" : "1"
                    )
                ]
            ),
            ecmsEnvelope: true
        )
        if !sensorInfoResult.isSuccess {
            return sensorInfoResult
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

        // US wraps the log array with TransmitterSNo/MD5Hash per the ECMS schema;
        // OUS keeps the legacy bare-array body on the legacy diagnostic host.
        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            let entries = batteryLogs.map {
                BatteryLogEntry(
                    BatteryLogs: $0.value.base64EncodedString(),
                    FWVersion: version,
                    TransmitterId: transmitterId,
                    Timestamp: dateFormatter.string(from: $0.datetime),
                    CurrentGlucoseDateTime: nil,
                    CurrentGlucoseValue: nil,
                    SensorId: cgmManager.state.sensorId.base64EncodedString()
                )
            }

            return await uploadECMSDiagnosticLogs(
                cgmManager: cgmManager,
                ecmsUrl: ecmsUrl,
                endpoint: "PostBatteryLogs",
                entries: entries
            ) { md5Hash in
                BatteryLogsRequest(BatteryLogs: entries, TransmitterSNo: transmitterId, MD5Hash: md5Hash)
            }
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

        // US wraps the log array with TransmitterSNo/MD5Hash per the ECMS schema;
        // OUS keeps the legacy bare-array body on the legacy diagnostic host.
        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            let entries = essentailLogs.map {
                EssentialLogEntry(
                    EssentialLog: $0.raw,
                    FWVersion: version,
                    TransmitterId: transmitterId,
                    Timestamp: dateFormatter.string(from: Date.now),
                    CurrentGlucoseDateTime: dateFormatter.string(from: $0.datetime),
                    CurrentGlucoseValue: Int($0.glucoseInMgDl),
                    SensorId: "0000000000000000"
                )
            }

            return await uploadECMSDiagnosticLogs(
                cgmManager: cgmManager,
                ecmsUrl: ecmsUrl,
                endpoint: "PostEssentialLogs",
                entries: entries
            ) { md5Hash in
                EssentialLogsRequest(EssentialLogs: entries, TransmitterSNo: transmitterId, MD5Hash: md5Hash)
            }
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

        // US wraps the log array with TransmitterSNo/MD5Hash per the ECMS schema;
        // OUS keeps the legacy bare-array body on the legacy diagnostic host.
        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            let entries = rawGlucoseLogs.map {
                AlgorithmLogEntry(
                    AlgoLogs: $0.algoLog,
                    FWVersion: version,
                    TransmitterId: transmitterId,
                    Timestamp: dateFormatter.string(from: Date.now),
                    CurrentGlucoseDateTime: dateFormatter.string(from: $0.datetime),
                    CurrentGlucoseValue: 0, // the legacy algorithm log carried a fixed 0
                    SensorId: cgmManager.state.sensorId.base64EncodedString()
                )
            }

            return await uploadECMSDiagnosticLogs(
                cgmManager: cgmManager,
                ecmsUrl: ecmsUrl,
                endpoint: "PostAlgorithmLogs",
                entries: entries
            ) { md5Hash in
                AlgorithmLogsRequest(AlgorithmLogs: entries, TransmitterSNo: transmitterId, MD5Hash: md5Hash)
            }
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

    /// POSTs an ECMS diagnostic log batch (US only). The wrapper's MD5Hash is the MD5
    /// hex digest of the compact JSON of the log array.
    ///
    /// TODO(UNVERIFIED): the MD5Hash recipe (also used for GlucoseData, CalibrationData
    /// and Alert bodies) is a best guess — recipe unverified; the server rejects all
    /// MD5-gated uploads until confirmed (production probe: 25+ variants failed, so it
    /// likely canonicalizes differently). Field-level validation on the clinical
    /// endpoints only runs after the hash check, so their item schemas are UNVERIFIED
    /// as well. Rejections surface as .rejected instead of being masked.
    private static func uploadECMSDiagnosticLogs<Entry: Encodable, Body: Codable>(
        cgmManager: EversenseCGMManager,
        ecmsUrl: String,
        endpoint: String,
        entries: [Entry],
        makeBody: (String) -> Body
    ) async -> DMSUploadResult {
        guard let url = URL(string: "\(ecmsUrl)api/v1/DiagnosticLog/\(endpoint)") else {
            logger.error("Could not create URL...")
            return .other("Could not create URL")
        }

        let md5Hash: String
        do {
            md5Hash = try md5Hex(of: entries)
        } catch {
            logger.error("Failed to encode diagnostic logs for hashing: \(error.localizedDescription)")
            return .other(error.localizedDescription)
        }

        return await doUploadRequest(
            cgmManager: cgmManager,
            method: "POST",
            url: url,
            body: makeBody(md5Hash),
            ecmsEnvelope: true
        )
    }

    /// Lowercase-hex MD5 of the compact JSON encoding of `value`.
    private static func md5Hex(of value: any Encodable) throws -> String {
        Insecure.MD5.hash(data: try JSONEncoder().encode(value))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func doUploadRequest(
        cgmManager: EversenseCGMManager,
        method: String,
        url: URL,
        body: any Codable,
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
            request.httpBody = try JSONEncoder().encode(body)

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

    /// Classifies a DMS response. Non-2xx is always rejected. ECMS calls additionally
    /// honor the envelope's `success` flag: a 2xx carrying `success: false` is a
    /// business rejection and must not be masked as success. Legacy responses use
    /// plain HTTP status only. Failures keep the caller's pending batch intact so it
    /// can be retried.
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

    public static func updateFollowers(cgmManager: EversenseCGMManager) async -> [NowFollowerUI] {
        guard let token = await getAccessToken(cgmManager: cgmManager) else {
            return []
        }

        // US lists peers through the ECMS NowApp endpoints; OUS keeps the legacy care
        // endpoints until its ECMS migration is available (see EversenseApiZone.ecmsUrl).
        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            return await getNowAppFollowers(token: token, ecmsUrl: ecmsUrl)
        }

        return await getLegacyFollowers(cgmManager: cgmManager, token: token)
    }

    private static func getNowAppFollowers(token: String, ecmsUrl: String) async -> [NowFollowerUI] {
        do {
            guard
                let urlActive = URL(string: "\(ecmsUrl)api/v1/NowApp/GetActiveNowUserList"),
                let urlPending = URL(string: "\(ecmsUrl)api/v1/NowApp/GetPendingNowUserList")
            else {
                logger.error("Could not create NowApp URL...")
                return []
            }

            // ECMS responses are envelope-wrapped; the peer list is in the payload.
            let activeData = try await authorizedGET(url: urlActive, token: token)
            let pendingData = try await authorizedGET(url: urlPending, token: token)

            let active = try JSONDecoder().decode(ECMSResponse<[NowUser]>.self, from: activeData)
            let pending = try JSONDecoder().decode(ECMSResponse<[NowUser]>.self, from: pendingData)

            let followers = (active.data ?? []).map {
                NowFollowerUI(
                    FollowerEmail: $0.followerEmail,
                    ReferenceName: $0.referenceName,
                    isPending: false
                )
            }
            let pendingFollowers = (pending.data ?? []).map {
                NowFollowerUI(
                    FollowerEmail: $0.followerEmail,
                    ReferenceName: $0.referenceName,
                    isPending: true
                )
            }

            return followers + pendingFollowers
        } catch {
            logger.error("Failed to get NowApp followers: \(error.localizedDescription)")
            return []
        }
    }

    private static func getLegacyFollowers(cgmManager: EversenseCGMManager, token: String) async -> [NowFollowerUI] {
        do {
            guard let urlFollowers = URL(string: "\(cgmManager.state.apiZone.careUrl)GetMyFollowerPatientList") else {
                logger.error("Could not create follower URL...")
                return []
            }

            guard let urlPending = URL(string: "\(cgmManager.state.apiZone.careUrl)GetMyPendingFollowerPatientList")
            else {
                logger.error("Could not create URL...")
                return []
            }

            let dataFollower = try await authorizedGET(url: urlFollowers, token: token)
            let dataPending = try await authorizedGET(url: urlPending, token: token)

            let followers = (try JSONDecoder().decode([NowFollower].self, from: dataFollower)).map {
                NowFollowerUI(
                    FollowerEmail: $0.FollowerEmail,
                    ReferenceName: $0.ReferenceName,
                    isPending: false
                )
            }
            let pending = (try JSONDecoder().decode([NowFollower].self, from: dataPending)).map {
                NowFollowerUI(
                    FollowerEmail: $0.FollowerEmail,
                    ReferenceName: $0.ReferenceName,
                    isPending: true
                )
            }

            return followers + pending
        } catch {
            logger.error("Failed to get patient followers: \(error.localizedDescription)")
            return []
        }
    }

    public static func inviteFollower(cgmManager: EversenseCGMManager, fullName: String, email: String) async {
        guard let token = await getAccessToken(cgmManager: cgmManager) else {
            return
        }

        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard let url = URL(string: "\(ecmsUrl)api/v1/NowApp/Invite") else {
                logger.error("Could not create URL...")
                return
            }

            await doAuthorizedRequest(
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

        // OUS: legacy care endpoint (see EversenseApiZone.ecmsUrl).
        guard let url =
            URL(
                string: "\(cgmManager.state.apiZone.careUrl)PutVerificationCode_V2?SenderEmail=\(email)&ReferenceName=\(fullName)&LangCode=en"
            )
        else {
            logger.error("Could not create URL...")
            return
        }

        await doAuthorizedRequest(method: "POST", url: url, token: token, body: nil, errorContext: "PutVerificationCode_V2")
    }

    public static func removeFollower(cgmManager: EversenseCGMManager, email: String) async {
        guard let token = await getAccessToken(cgmManager: cgmManager) else {
            return
        }

        // Removing a peer is an UpdateStatus with status = 2, on both the legacy and
        // the ECMS NowApp API.
        if let ecmsUrl = cgmManager.state.apiZone.ecmsUrl {
            guard let url = URL(string: "\(ecmsUrl)api/v1/NowApp/UpdateStatus") else {
                logger.error("Could not create URL...")
                return
            }

            await doAuthorizedRequest(
                method: "PUT",
                url: url,
                token: token,
                body: NowAppUpdateStatusRequest(Status: 2, FollowerEmail: email),
                errorContext: "NowApp/UpdateStatus"
            )
            return
        }

        // OUS: legacy care endpoint (see EversenseApiZone.ecmsUrl).
        guard let url = URL(string: "\(cgmManager.state.apiZone.careUrl)UpdateStatus?FollowerEmail=\(email)&Status=2")
        else {
            logger.error("Could not create URL...")
            return
        }

        await doAuthorizedRequest(method: "POST", url: url, token: token, body: nil, errorContext: "UpdateStatus")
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

    private static func doAuthorizedRequest(method: String, url: URL, token: String, body: (any Encodable)?, errorContext: String) async {
        do {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(body)
            }

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode < 400 else {
                let message =
                    "Got invalid response from \(errorContext): \((response as? HTTPURLResponse)?.statusCode ?? -1) \(String(data: data, encoding: .utf8) ?? "No data")"

                logger.error(message)
                return
            }

        } catch {
            logger.error("Failed to \(errorContext): \(error.localizedDescription)")
        }
    }

    private static func getAccessToken(cgmManager: EversenseCGMManager) async -> String? {
        let accessToken = cgmManager.state.accessToken
        let expiration = cgmManager.state.accessTokenExpiration

        if let accessToken, let expiration, expiration.timeIntervalSinceNow > 0 {
            return accessToken
        }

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
            cgmManager.updateState {
                $0.accessToken = response.accessToken
                $0.accessTokenExpiration = Date.now.addingTimeInterval(.seconds(Double(response.expiresIn)))
            }

            return response.accessToken
        } catch {
            logger.error("Failed to re-authenticate: \(error.localizedDescription)")
            return nil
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
