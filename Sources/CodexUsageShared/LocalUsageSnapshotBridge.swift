import Foundation
import Network

public enum LocalUsageSnapshotBridgeConfiguration {
  public static let ports: [UInt16] = [51_872, 51_873, 51_874]
  public static let maximumPayloadSize = 64 * 1_024
  public static let maximumConcurrentConnections = 8
  public static let connectionTimeout: TimeInterval = 0.75
}

public struct LocalUsageSnapshotPayload: Codable, Equatable, Sendable {
  public let snapshot: SharedUsageSnapshot?
  public let languageCode: String?
  public let geminiQuota: GeminiQuotaSnapshot?

  public init(
    snapshot: SharedUsageSnapshot?,
    languageCode: String?,
    geminiQuota: GeminiQuotaSnapshot? = nil
  ) {
    self.snapshot = snapshot
    self.languageCode = languageCode
    self.geminiQuota = geminiQuota
  }

  private enum LegacyKeys: String, CodingKey { case usedPercent, updatedAt }
  private enum CodingKeys: String, CodingKey { case snapshot, languageCode, geminiQuota }

  public init(from decoder: Decoder) throws {
    let legacy = try decoder.container(keyedBy: LegacyKeys.self)
    if legacy.contains(.usedPercent) || legacy.contains(.updatedAt) {
      let snapshot = try SharedUsageSnapshot(from: decoder)
      self.init(snapshot: snapshot, languageCode: snapshot.languageCode)
      return
    }
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    let snapshot = try fields.decodeIfPresent(SharedUsageSnapshot.self, forKey: .snapshot)
    let language = try fields.decodeIfPresent(String.self, forKey: .languageCode)
    let gemini = try fields.decodeIfPresent(GeminiQuotaSnapshot.self, forKey: .geminiQuota)
    guard fields.contains(.snapshot) || language != nil || gemini != nil else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "Unrecognized Monitor snapshot"))
    }
    self.init(snapshot: snapshot, languageCode: language, geminiQuota: gemini)
  }

  public func encode(to encoder: Encoder) throws {
    var fields = encoder.container(keyedBy: CodingKeys.self)
    try fields.encode(snapshot, forKey: .snapshot)
    try fields.encodeIfPresent(languageCode, forKey: .languageCode)
    try fields.encodeIfPresent(geminiQuota, forKey: .geminiQuota)
  }
}

public final class LocalUsageSnapshotServer: @unchecked Sendable {
  private let ports: [NWEndpoint.Port]
  private let queue = DispatchQueue(
    label: "com.example.codexmonitor.snapshot-server"
  )
  private let snapshotLock = NSLock()

  private var snapshot: SharedUsageSnapshot?
  private var languageCode: String?
  private var geminiQuota: GeminiQuotaSnapshot?
  private var listener: NWListener?
  private var connections: [ObjectIdentifier: NWConnection] = [:]
  private var nextPortIndex = 0
  private var stopped = true
  private var listenerRetry: DispatchWorkItem?
  private var retryDelay: TimeInterval = 1

  public init(
    ports: [UInt16] = LocalUsageSnapshotBridgeConfiguration.ports
  ) {
    self.ports = ports.compactMap(NWEndpoint.Port.init(rawValue:))
  }

  public func start() {
    queue.async { [weak self] in
      guard let self, self.stopped else {
        return
      }
      self.stopped = false
      self.retryDelay = 1
      self.nextPortIndex = 0
      self.startNextListener()
    }
  }

  public func stop() {
    queue.async { [weak self] in
      guard let self else {
        return
      }
      self.stopped = true
      self.listenerRetry?.cancel()
      self.listenerRetry = nil
      self.listener?.cancel()
      self.listener = nil
      for connection in self.connections.values {
        connection.cancel()
      }
      self.connections.removeAll()
    }
  }

  public func update(_ snapshot: SharedUsageSnapshot) {
    snapshotLock.lock()
    self.snapshot = snapshot
    languageCode = snapshot.languageCode ?? languageCode
    snapshotLock.unlock()
  }

  public func invalidateSnapshot() {
    snapshotLock.lock()
    snapshot = nil
    snapshotLock.unlock()
  }

  public func updateLanguage(_ languageCode: String) {
    snapshotLock.lock()
    self.languageCode = languageCode
    snapshotLock.unlock()
  }

  public func updateGeminiQuota(_ quota: GeminiQuotaSnapshot?) {
    snapshotLock.lock()
    geminiQuota = quota
    snapshotLock.unlock()
  }

  private func startNextListener() {
    guard !stopped, !ports.isEmpty else { return }
    guard nextPortIndex < ports.count else {
      // Temporary contention must not disable widget and Badge delivery
      // until the next app launch. Only one retry may be pending.
      guard listenerRetry == nil else { return }
      let retry = DispatchWorkItem { [weak self] in
        guard let self, !self.stopped else { return }
        self.listenerRetry = nil
        self.nextPortIndex = 0
        self.startNextListener()
      }
      listenerRetry = retry
      queue.asyncAfter(deadline: .now() + retryDelay, execute: retry)
      retryDelay = min(30, retryDelay * 2)
      return
    }

    let port = ports[nextPortIndex]
    nextPortIndex += 1

    let parameters = NWParameters.tcp
    parameters.requiredInterfaceType = .loopback
    parameters.allowLocalEndpointReuse = true

    do {
      let listener = try NWListener(using: parameters, on: port)
      self.listener = listener
      listener.stateUpdateHandler = { [weak self, weak listener] state in
        guard let self, let listener, self.listener === listener, !self.stopped else {
          return
        }
        switch state {
        case .ready:
          self.retryDelay = 1
        case .failed:
          listener.cancel()
          self.listener = nil
          self.startNextListener()
        default:
          break
        }
      }
      listener.newConnectionHandler = { [weak self, weak listener] connection in
        guard let self, let listener, self.listener === listener, !self.stopped else {
          connection.cancel()
          return
        }
        self.accept(connection)
      }
      listener.start(queue: queue)
    } catch {
      startNextListener()
    }
  }

  private func accept(_ connection: NWConnection) {
    guard
      connections.count
        < LocalUsageSnapshotBridgeConfiguration.maximumConcurrentConnections
    else {
      connection.cancel()
      return
    }

    let identifier = ObjectIdentifier(connection)
    connections[identifier] = connection
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      guard let self, let connection else {
        return
      }
      switch state {
      case .ready:
        self.sendSnapshot(over: connection, identifier: identifier)
      case .failed, .cancelled:
        self.finish(connection, identifier: identifier)
      default:
        break
      }
    }
    connection.start(queue: queue)
    queue.asyncAfter(deadline: .now() + 2) { [weak self, weak connection] in
      guard
        let self,
        let connection,
        self.connections[identifier] != nil
      else {
        return
      }
      self.finish(connection, identifier: identifier)
    }
  }

  private func sendSnapshot(
    over connection: NWConnection,
    identifier: ObjectIdentifier
  ) {
    snapshotLock.lock()
    let snapshot = self.snapshot
    let languageCode = self.languageCode
    let geminiQuota = self.geminiQuota
    snapshotLock.unlock()

    let data: Data?
    if let geminiQuota, !geminiQuota.isStale(),
      let combined = try? JSONEncoder().encode(
        LocalUsageSnapshotPayload(
          snapshot: snapshot, languageCode: languageCode, geminiQuota: geminiQuota)
      ),
      combined.count <= LocalUsageSnapshotBridgeConfiguration.maximumPayloadSize
    {
      data = combined
    } else if let snapshot {
      data = try? JSONEncoder().encode(snapshot)
    } else if let languageCode {
      data = try? JSONEncoder().encode(
        LocalUsageSnapshotPayload(
          snapshot: nil,
          languageCode: languageCode
        )
      )
    } else {
      data = nil
    }

    guard
      let data,
      data.count <= LocalUsageSnapshotBridgeConfiguration.maximumPayloadSize
    else {
      finish(connection, identifier: identifier)
      return
    }

    connection.send(
      content: data,
      contentContext: .defaultMessage,
      isComplete: true,
      completion: .contentProcessed { [weak self, weak connection] _ in
        guard let self, let connection else {
          return
        }
        self.queue.async {
          self.finish(connection, identifier: identifier)
        }
      }
    )
  }

  private func finish(
    _ connection: NWConnection,
    identifier: ObjectIdentifier
  ) {
    connections.removeValue(forKey: identifier)
    connection.stateUpdateHandler = nil
    connection.cancel()
  }
}

public final class LocalUsageSnapshotClient: @unchecked Sendable {
  private let ports: [NWEndpoint.Port]
  private let timeout: TimeInterval
  private let queue = DispatchQueue(
    label: "com.example.codexmonitor.snapshot-client"
  )

  public init(
    ports: [UInt16] = LocalUsageSnapshotBridgeConfiguration.ports,
    timeout: TimeInterval =
      LocalUsageSnapshotBridgeConfiguration.connectionTimeout
  ) {
    self.ports = ports.compactMap(NWEndpoint.Port.init(rawValue:))
    self.timeout = max(0.1, timeout)
  }

  public func load(
    completion: @escaping (SharedUsageSnapshot?) -> Void
  ) {
    loadPayload { payload in
      completion(payload?.snapshot)
    }
  }

  public func loadPayload(
    completion: @escaping (LocalUsageSnapshotPayload?) -> Void
  ) {
    queue.async {
      self.attempt(portIndex: 0, completion: completion)
    }
  }

  private func attempt(
    portIndex: Int,
    completion: @escaping (LocalUsageSnapshotPayload?) -> Void
  ) {
    guard portIndex < ports.count else {
      completion(nil)
      return
    }

    let parameters = NWParameters.tcp
    parameters.requiredInterfaceType = .loopback
    let connection = NWConnection(
      host: .ipv4(.loopback),
      port: ports[portIndex],
      using: parameters
    )
    var completed = false

    func finish(_ payload: LocalUsageSnapshotPayload?) {
      guard !completed else {
        return
      }
      completed = true
      connection.stateUpdateHandler = nil
      connection.cancel()
      if let payload {
        completion(payload)
      } else {
        attempt(portIndex: portIndex + 1, completion: completion)
      }
    }

    var buffer = Data()
    let limit = LocalUsageSnapshotBridgeConfiguration.maximumPayloadSize
    func receiveNextChunk() {
      connection.receive(minimumIncompleteLength: 1, maximumLength: limit + 1 - buffer.count) {
        data, _, isComplete, error in
        guard !completed else { return }
        if let data { buffer.append(data) }
        guard error == nil, buffer.count <= limit else {
          finish(nil)
          return
        }
        if isComplete {
          finish(try? JSONDecoder().decode(LocalUsageSnapshotPayload.self, from: buffer))
        } else {
          receiveNextChunk()
        }
      }
    }

    connection.stateUpdateHandler = { state in
      switch state {
      case .ready:
        receiveNextChunk()
      case .failed, .cancelled:
        finish(nil)
      default:
        break
      }
    }

    queue.asyncAfter(deadline: .now() + timeout) {
      finish(nil)
    }
    connection.start(queue: queue)
  }
}
