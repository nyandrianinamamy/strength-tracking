import CloudKit
import Flutter
import Foundation

/// Stores the app state as a single CloudKit record and serves it to Dart
/// over the `dev.mamy_r.kotrana/cloudkit` method channel.
///
/// CloudKit work runs off the main thread; `lastRecord` is only touched on
/// `queue`; replies to Flutter are sent on the main thread.
final class CloudKitStore {
  static let channelName = "dev.mamy_r.kotrana/cloudkit"

  private let container = CKContainer(identifier: "iCloud.dev.mamy-r.kotrana")
  private let zoneID = CKRecordZone.ID(
    zoneName: "KotranaZone", ownerName: CKCurrentUserDefaultName)
  private let queue = DispatchQueue(label: "dev.mamy_r.kotrana.cloudkit")
  private var lastRecord: CKRecord?

  private var database: CKDatabase { container.privateCloudDatabase }
  private var recordID: CKRecord.ID { CKRecord.ID(recordName: "state", zoneID: zoneID) }

  private enum Resolved {
    case record(CKRecord)
    case conflict(CKRecord)
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: CloudKitStore.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [self] call, result in
      let reply: (Any?) -> Void = { value in DispatchQueue.main.async { result(value) } }
      queue.async { self.handle(call, reply: reply) }
    }
  }

  private func handle(_ call: FlutterMethodCall, reply: @escaping (Any?) -> Void) {
    switch call.method {
    case "accountStatus":
      accountStatus(reply: reply)
    case "fetch":
      fetch(reply: reply)
    case "save":
      guard let args = call.arguments as? [String: Any], let json = args["json"] as? String else {
        reply(FlutterError(code: "invalid_args", message: "Missing json", details: nil))
        return
      }
      save(json: json, changeTag: args["changeTag"] as? String, reply: reply)
    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  // MARK: - accountStatus

  private func accountStatus(reply: @escaping (Any?) -> Void) {
    container.accountStatus { status, _ in
      switch status {
      case .available: reply("available")
      case .noAccount: reply("noAccount")
      case .restricted: reply("restricted")
      default:
        if #available(iOS 15.0, *), status == .temporarilyUnavailable {
          reply("temporarilyUnavailable")
        } else {
          reply("couldNotDetermine")
        }
      }
    }
  }

  // MARK: - fetch

  private func fetch(reply: @escaping (Any?) -> Void) {
    fetchServerRecord { record, error in
      if let error = error {
        reply(self.flutterError(error))
      } else if let record = record {
        reply(self.snapshot(of: record) ?? self.unreadablePayloadError())
      } else {
        reply(nil)
      }
    }
  }

  /// Fetches the record and caches it. Calls back on `queue` with
  /// (nil, nil) when the record or zone does not exist.
  private func fetchServerRecord(completion: @escaping (CKRecord?, Error?) -> Void) {
    database.fetch(withRecordID: recordID) { record, error in
      self.queue.async {
        if let error = error {
          if CloudKitStore.isMissing(error) {
            self.lastRecord = nil
            completion(nil, nil)
          } else {
            completion(nil, error)
          }
          return
        }
        self.lastRecord = record
        completion(record, nil)
      }
    }
  }

  // MARK: - save

  private func save(json: String, changeTag: String?, reply: @escaping (Any?) -> Void) {
    resolveRecord(changeTag: changeTag) { resolved, error in
      if let error = error {
        reply(self.flutterError(error))
        return
      }
      switch resolved {
      case .conflict(let server):
        self.replyConflict(server, reply: reply)
      case .record(let record):
        self.write(json: json, to: record, retried: false, reply: reply)
      case .none:
        reply(self.unreadablePayloadError())
      }
    }
  }

  /// Picks the record to mutate for `changeTag`. A tag whose record no
  /// longer exists gets a new record rather than a conflict.
  private func resolveRecord(changeTag: String?, completion: @escaping (Resolved?, Error?) -> Void) {
    guard let changeTag = changeTag else {
      completion(.record(newRecord()), nil)
      return
    }
    if let cached = lastRecord, cached.recordChangeTag == changeTag {
      completion(.record(cached), nil)
      return
    }
    fetchServerRecord { record, error in
      if let error = error {
        completion(nil, error)
      } else if let record = record {
        completion(record.recordChangeTag == changeTag ? .record(record) : .conflict(record), nil)
      } else {
        completion(.record(self.newRecord()), nil)
      }
    }
  }

  private func write(json: String, to record: CKRecord, retried: Bool, reply: @escaping (Any?) -> Void) {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("kotrana-state-\(UUID().uuidString).json")
    do {
      try json.write(to: fileURL, atomically: true, encoding: .utf8)
    } catch {
      reply(flutterError(error))
      return
    }
    record["payload"] = CKAsset(fileURL: fileURL)
    record["schemaVersion"] = NSNumber(value: Int64(1))

    let operation = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
    operation.savePolicy = .ifServerRecordUnchanged
    operation.qualityOfService = .userInitiated
    operation.modifyRecordsCompletionBlock = { saved, _, error in
      self.queue.async {
        try? FileManager.default.removeItem(at: fileURL)
        if let saved = saved?.first, error == nil {
          self.lastRecord = saved
          reply(["changeTag": saved.recordChangeTag ?? ""])
          return
        }
        let ckError = self.recordError(error)
        if ckError?.code == .serverRecordChanged, let server = ckError?.serverRecord {
          self.lastRecord = server
          self.replyConflict(server, reply: reply)
        } else if ckError?.code == .unknownItem, !retried {
          // The cached record was deleted remotely: save a fresh one.
          self.lastRecord = nil
          self.write(json: json, to: self.newRecord(), retried: true, reply: reply)
        } else if ckError?.code == .zoneNotFound, !retried {
          self.lastRecord = nil
          self.createZone { zoneError in
            if let zoneError = zoneError {
              reply(self.flutterError(zoneError))
            } else {
              self.write(json: json, to: self.newRecord(), retried: true, reply: reply)
            }
          }
        } else {
          reply(self.flutterError(ckError ?? error ?? CKError(.internalError)))
        }
      }
    }
    database.add(operation)
  }

  private func createZone(completion: @escaping (Error?) -> Void) {
    database.save(CKRecordZone(zoneID: zoneID)) { _, error in
      self.queue.async { completion(error) }
    }
  }

  private func newRecord() -> CKRecord {
    CKRecord(recordType: "AppState", recordID: recordID)
  }

  // MARK: - helpers

  /// Unwraps the per-record error from a partial failure.
  private func recordError(_ error: Error?) -> CKError? {
    guard let ckError = error as? CKError else { return nil }
    if ckError.code == .partialFailure,
      let inner = ckError.partialErrorsByItemID?[recordID] as? CKError
    {
      return inner
    }
    return ckError
  }

  private static func isMissing(_ error: Error) -> Bool {
    guard let ckError = error as? CKError else { return false }
    return ckError.code == .unknownItem || ckError.code == .zoneNotFound
  }

  private func snapshot(of record: CKRecord) -> [String: String]? {
    guard
      let asset = record["payload"] as? CKAsset,
      let url = asset.fileURL,
      let json = try? String(contentsOf: url, encoding: .utf8)
    else { return nil }
    return ["json": json, "changeTag": record.recordChangeTag ?? ""]
  }

  /// Replies with a conflict carrying the server record. If the record
  /// from the error has no readable asset, it is fetched again.
  private func replyConflict(_ server: CKRecord, reply: @escaping (Any?) -> Void) {
    if let details = snapshot(of: server) {
      reply(FlutterError(code: "conflict", message: "Server record changed", details: details))
      return
    }
    fetchServerRecord { record, error in
      if let error = error {
        reply(self.flutterError(error))
      } else if let record = record, let details = self.snapshot(of: record) {
        reply(FlutterError(code: "conflict", message: "Server record changed", details: details))
      } else {
        reply(self.unreadablePayloadError())
      }
    }
  }

  private func unreadablePayloadError() -> FlutterError {
    FlutterError(code: "cloudkit_error", message: "Could not read the iCloud payload", details: nil)
  }

  private func flutterError(_ error: Error) -> FlutterError {
    FlutterError(code: "cloudkit_error", message: error.localizedDescription, details: nil)
  }
}
