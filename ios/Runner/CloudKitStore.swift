import CloudKit
import Flutter
import Foundation
import UIKit

/// Stores the app state as a single CloudKit record and serves it to Dart
/// over the `dev.mamy_r.kotrana/cloudkit` method channel.
///
/// CloudKit work runs off the main thread; `container` and `lastRecord` are
/// only touched on `queue`; replies to Flutter are sent on the main thread.
/// Asset files are read inside CloudKit callbacks, while they still exist.
final class CloudKitStore {
  static let channelName = "dev.mamy_r.kotrana/cloudkit"

  /// Lazy so nothing CloudKit is created before the first channel call.
  private lazy var container = CKContainer(identifier: "iCloud.dev.mamy-r.kotrana")
  private let zoneID = CKRecordZone.ID(
    zoneName: "KotranaZone", ownerName: CKCurrentUserDefaultName)
  private let queue = DispatchQueue(label: "dev.mamy_r.kotrana.cloudkit")
  private var lastRecord: CKRecord?

  private var database: CKDatabase { container.privateCloudDatabase }
  private var recordID: CKRecord.ID { CKRecord.ID(recordName: "state", zoneID: zoneID) }

  private typealias Snapshot = [String: String]

  private enum Resolved {
    case record(CKRecord)
    case conflict(CKRecord, Snapshot?)
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: CloudKitStore.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [self] call, result in
      // A save keeps running for a short while after the app is backgrounded,
      // so edits pushed on the way out reach iCloud. Every save path replies
      // exactly once, so the reply ends the background task.
      let task = call.method == "save" ? BackgroundTask(name: "CloudKit save") : nil
      let reply: (Any?) -> Void = { value in
        DispatchQueue.main.async {
          result(value)
          task?.end()
        }
      }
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
    fetchServerRecord { record, snapshot, error in
      if let error = error {
        reply(self.flutterError(error))
      } else if record != nil {
        reply(snapshot ?? self.unreadablePayloadError())
      } else {
        reply(nil)
      }
    }
  }

  /// Fetches the record, reads its payload and caches it. Calls back on
  /// `queue` with all nils when the record or zone does not exist.
  private func fetchServerRecord(
    completion: @escaping (CKRecord?, Snapshot?, Error?) -> Void
  ) {
    database.fetch(withRecordID: recordID) { record, error in
      let snapshot = record.flatMap(CloudKitStore.snapshot(of:))
      self.queue.async {
        if let error = error {
          self.lastRecord = nil
          if CloudKitStore.isMissing(error) {
            completion(nil, nil, nil)
          } else {
            completion(nil, nil, error)
          }
          return
        }
        self.lastRecord = record
        completion(record, snapshot, nil)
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
      case .conflict(_, let snapshot):
        self.replyConflict(snapshot, reply: reply)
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
    fetchServerRecord { record, snapshot, error in
      if let error = error {
        completion(nil, error)
      } else if let record = record {
        let matches = record.recordChangeTag == changeTag
        completion(matches ? .record(record) : .conflict(record, snapshot), nil)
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
      let ckError = self.recordError(error)
      let serverSnapshot = ckError?.serverRecord.flatMap(CloudKitStore.snapshot(of:))
      self.queue.async {
        try? FileManager.default.removeItem(at: fileURL)
        if let saved = saved?.first, error == nil {
          self.lastRecord = saved
          reply(["changeTag": saved.recordChangeTag ?? ""])
          return
        }
        // The failed record points at the deleted temp file; refetch next time.
        self.lastRecord = nil
        let code = ckError?.code
        if code == .serverRecordChanged, ckError?.serverRecord != nil {
          self.replyConflict(serverSnapshot, reply: reply)
        } else if code == .unknownItem, !retried {
          // The cached record was deleted remotely: save a fresh one.
          self.write(json: json, to: self.newRecord(), retried: true, reply: reply)
        } else if code == .zoneNotFound || code == .userDeletedZone, !retried {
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
    return [.unknownItem, .zoneNotFound, .userDeletedZone].contains(ckError.code)
  }

  private static func snapshot(of record: CKRecord) -> Snapshot? {
    guard
      let asset = record["payload"] as? CKAsset,
      let url = asset.fileURL,
      let json = try? String(contentsOf: url, encoding: .utf8)
    else { return nil }
    return ["json": json, "changeTag": record.recordChangeTag ?? ""]
  }

  /// Replies with a conflict carrying the server snapshot. If the server
  /// record had no readable asset, it is fetched again.
  private func replyConflict(_ snapshot: Snapshot?, reply: @escaping (Any?) -> Void) {
    if let details = snapshot {
      reply(FlutterError(code: "conflict", message: "Server record changed", details: details))
      return
    }
    fetchServerRecord { record, fetched, error in
      if let error = error {
        reply(self.flutterError(error))
      } else if record != nil, let details = fetched {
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

/// A UIKit background task that ends exactly once: on `end()` or when iOS
/// says time is up, whichever comes first. Only used on the main thread.
private final class BackgroundTask {
  private var id: UIBackgroundTaskIdentifier = .invalid

  init(name: String) {
    // Strong capture: the task must still end on expiry if nothing else holds it.
    id = UIApplication.shared.beginBackgroundTask(withName: name) { self.end() }
  }

  func end() {
    guard id != .invalid else { return }
    UIApplication.shared.endBackgroundTask(id)
    id = .invalid
  }
}
