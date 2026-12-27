import Darwin
import Foundation
import SystemConfiguration

public actor CodexAppServerClient {
  private let explicitExecutableURL: URL?
  private let timeout: TimeInterval
  private var creditCache: ResetCreditCache?

  public init(executableURL: URL? = nil, timeout: TimeInterval = 45) {
    explicitExecutableURL = executableURL
    self.timeout = timeout
  }

  public func fetchUsage() async throws -> UsageSnapshot {
    try Task.checkCancellation()
    guard timeout > 0, timeout.isFinite else { throw CodexAppServerClientError.timeout }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    let executableURL = try explicitExecutableURL ?? CodexExecutableLocator.resolve()

    var lastError: Error?
    let configurations = CodexAppServerProbeConfiguration.candidates()

    for (index, configuration) in configurations.enumerated() {
      try Task.checkCancellation()
      let credentialIdentity = CredentialIdentity.current()
      if creditCache?.identity != credentialIdentity || creditCache?.isFresh != true {
        creditCache = nil
      }
      let cachedCount = creditCache?.summary.count

      // Reserve time for the next attempt instead of letting the first slow
      // connection consume the entire refresh deadline.
      let now = ProcessInfo.processInfo.systemUptime
      guard now < deadline else { break }
      let attemptDeadline = now + (deadline - now) / Double(configurations.count - index)
      do {
        let worker = Task.detached(priority: .utility) {
          try CodexAppServerProbe(
            executableURL: executableURL,
            arguments: configuration.arguments,
            environment: configuration.environment,
            cachedCreditCount: cachedCount
          ).run(deadline: attemptDeadline)
        }
        let responses = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        try Task.checkCancellation()

        let snapshot = try decodeUsage(
          from: responses,
          credentialIdentity: credentialIdentity
        )
        try Task.checkCancellation()
        return snapshot
      } catch {
        try Task.checkCancellation()
        lastError = error
        let canRetry =
          index + 1 < configurations.count
          && CodexAppServerProbeConfiguration.shouldRetry(after: error)
        if !canRetry {
          throw error
        }
      }
    }

    throw lastError ?? CodexAppServerClientError.timeout
  }

  private func decodeUsage(
    from responses: [Int: RPCResponse],
    credentialIdentity: CredentialIdentity?
  ) throws -> UsageSnapshot {
    guard let accountData = responses[1]?.data else {
      throw CodexAppServerClientError.missingResponse("account/read")
    }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let accountEnvelope = try decoder.decode(
      RPCEnvelope<AccountReadResult>.self,
      from: accountData
    )
    if let error = accountEnvelope.error {
      throw error
    }

    if accountEnvelope.result?.requiresOpenaiAuth == true,
      accountEnvelope.result?.account == nil
    {
      throw CodexAppServerClientError.notSignedIn
    }

    guard let rateLimitsResponse = responses[2] else {
      throw CodexAppServerClientError.missingResponse("account/rateLimits/read")
    }
    let rateLimitsData = rateLimitsResponse.data

    let rateLimitsEnvelope = try decoder.decode(
      RPCEnvelope<RateLimitsReadResult>.self,
      from: rateLimitsData
    )
    if let error = rateLimitsEnvelope.error {
      throw error
    }
    guard let rateLimits = rateLimitsEnvelope.result else {
      throw CodexAppServerClientError.missingResult("account/rateLimits/read")
    }

    var rawQuotaResult = parseRawQuotaResult(from: rateLimitsData)
    if let credentialIdentity, let rawQuotaResult {
      let accountIDValues = rawQuotaResult.accountIDValues
      if accountIDValues.compactMap({ $0 }).contains(where: {
        !credentialIdentity.matchesQuotaAccountID($0)
      }) {
        throw CredentialIdentityError.accountChanged
      }
    }
    if let credentialIdentity, rawQuotaResult?.matches(credentialIdentity) == true {
      let count = rawQuotaResult?.credits?.count
      if creditCache?.identity != credentialIdentity || creditCache?.summary.count != count {
        creditCache = nil
      }
      let details = responses[4].flatMap { parseRawQuotaResult(from: $0.data) }
      if let details, details.matches(credentialIdentity), details.credits?.count == count,
        details.credits?.hasDetails == true
      {
        rawQuotaResult?.credits = details.credits
      }
      if let summary = rawQuotaResult?.credits, summary.hasDetails {
        creditCache = ResetCreditCache(identity: credentialIdentity, summary: summary)
      } else if let creditCache, creditCache.isFresh {
        rawQuotaResult?.credits = creditCache.summary
      }
    }

    let selected = try WeeklyUsageSelector.select(
      from: rateLimits,
      accountPlanType: accountEnvelope.result?.account?.planType,
      observedAt: rateLimitsResponse.receivedAt
    )

    let tokenUsage: TokenUsage?
    if let usageData = responses[3]?.data,
      let usageEnvelope = try? decoder.decode(
        RPCEnvelope<AccountUsageReadResult>.self,
        from: usageData
      ),
      usageEnvelope.error == nil,
      let usage = usageEnvelope.result
    {
      tokenUsage = TokenUsage(
        lifetimeTokens: usage.summary?.lifetimeTokens,
        peakDailyTokens: usage.summary?.peakDailyTokens,
        currentStreakDays: usage.summary?.currentStreakDays,
        dailyBuckets: usage.dailyUsageBuckets?.map {
          DailyTokenUsage(startDate: $0.startDate, tokens: $0.tokens)
        }
      )
    } else {
      tokenUsage = nil
    }
    return try usageSnapshot(
      selected,
      tokenUsage: tokenUsage,
      credentialIdentity: credentialIdentity,
      rawQuotaResult: rawQuotaResult
    )
  }

  private func usageSnapshot(
    _ selected: UsageSnapshot,
    tokenUsage: TokenUsage?,
    credentialIdentity: CredentialIdentity?,
    rawQuotaResult: RawQuotaResult?
  ) throws -> UsageSnapshot {
    var snapshot = selected.attaching(tokenUsage: tokenUsage)

    if let credentialIdentity {
      if let rawQuotaResult,
        rawQuotaResult.matches(credentialIdentity),
        let sanitizedJSON = rawQuotaResult.sanitizedJSON(for: selected)
      {
        snapshot = snapshot.attaching(
          accountFingerprint: credentialIdentity.fingerprint,
          rateLimitsJSON: sanitizedJSON
        )
      }
    }
    guard CredentialIdentity.currentFingerprint() == credentialIdentity?.fingerprint else {
      throw CredentialIdentityError.accountChanged
    }
    return snapshot
  }
}

private struct ResetCreditCache: Sendable {
  let identity: CredentialIdentity
  let summary: ResetCreditSummary
  let fetchedAt = Date()

  var isFresh: Bool {
    let now = Date()
    return (0..<300).contains(now.timeIntervalSince(fetchedAt))
      && (summary.nextExpiry.map { $0 > now.timeIntervalSince1970 } ?? true)
  }
}

// The server can cap the list. Its count is authoritative even for a partial list.
private struct ResetCreditSummary: Sendable {
  let count: Int
  let nextExpiry: TimeInterval?
  let complete: Bool
  var hasDetails: Bool { nextExpiry != nil || complete }

  init?(_ raw: Any?) {
    guard let data = raw as? [String: Any], let count = data["availableCount"] as? Int,
      count >= 0
    else { return nil }
    self.count = count
    let now = Date().timeIntervalSince1970
    var earliest: TimeInterval?
    var known = 0
    for row in data["credits"] as? [[String: Any]] ?? [] {
      guard row["status"] as? String == "available",
        row["resetType"] as? String == "codexRateLimits"
      else { continue }
      if row["expiresAt"] is NSNull {
        known += 1
      } else if let expiry = row["expiresAt"] as? TimeInterval, expiry > now,
        expiry <= 253_402_300_799
      {
        known += 1
        earliest = min(earliest ?? expiry, expiry)
      }
    }
    nextExpiry = count > 0 ? earliest : nil
    complete = known == count
  }

  var sharedValue: [String: Any] {
    var result: [String: Any] = ["availableCount": count, "detailsComplete": complete]
    result["nextExpiresAt"] = nextExpiry
    return result
  }
}

private struct RawQuotaResult {
  let accountIDValues: [String?]
  let resetCount: Int?
  let resetCredits: [String: Int]
  var credits: ResetCreditSummary?

  func matches(_ identity: CredentialIdentity) -> Bool {
    !accountIDValues.isEmpty
      && accountIDValues.allSatisfy {
        $0.map(identity.matchesQuotaAccountID) ?? false
      }
  }

  // Construct the loopback payload from the same validated, normalized
  // windows that the menu shows. Never forward unknown fields from the CLI.
  func sanitizedJSON(for selected: UsageSnapshot) -> String? {
    func window(_ used: Double, _ duration: Int, _ reset: Date?) -> [String: Any] {
      var fields: [String: Any] = ["usedPercent": used, "windowDurationMins": duration]
      fields["resetsAt"] = reset?.timeIntervalSince1970
      return fields
    }

    var group: [String: Any] = [
      "limitId": "codex",
      "primary": window(selected.usedPercent, selected.windowDurationMinutes, selected.resetsAt),
    ]
    group["planType"] = selected.sharedPlanType
    if let secondary = selected.additionalWindows.first {
      group["secondary"] = window(
        secondary.usedPercent, secondary.windowDurationMinutes, secondary.resetsAt)
    }
    var result: [String: Any] = ["rateLimits": group]
    if !resetCredits.isEmpty { result["resetCredits"] = resetCredits }
    result["resetCount"] = resetCount
    result["rateLimitResetCredits"] = credits?.sharedValue
    guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    else { return nil }
    return String(data: data, encoding: .utf8)
  }
}

private func parseRawQuotaResult(from responseData: Data) -> RawQuotaResult? {
  guard
    let response = try? JSONSerialization.jsonObject(with: responseData)
      as? [String: Any],
    let result = response["result"] as? [String: Any]
  else {
    return nil
  }

  let accountIDKeys = ["accountId", "account_id"].filter {
    result[$0] != nil
  }
  let accountIDValues = accountIDKeys.map { result[$0] as? String }
  var legacyCredits: [String: Int] = [:]
  if let fields = result["resetCredits"] as? [String: Any] {
    if let total = fields["total"] as? Int, total >= 0 { legacyCredits["total"] = total }
    if let reset = fields["resetsAt"] as? Int, (1...253_402_300_799).contains(reset) {
      legacyCredits["resetsAt"] = reset
    }
  }
  return RawQuotaResult(
    accountIDValues: accountIDValues,
    resetCount: (result["resetCount"] as? Int).flatMap { $0 >= 0 ? $0 : nil },
    resetCredits: legacyCredits,
    credits: ResetCreditSummary(result["rateLimitResetCredits"])
  )
}

private struct CodexAppServerProbeConfiguration: Sendable {
  let arguments: [String]
  let environment: [String: String]

  static func candidates() -> [Self] {
    // Finder/login-item launches do not inherit shell proxy variables. Read
    // the current macOS proxy on every refresh so Clash port changes apply
    // without hard-coding a port or changing the user's global routing.
    let environment = CodexAppServerProcessEnvironment.resolve()
    // Keep the current flag first, then support the equivalent transport form
    // used by newer Codex CLI builds.
    let argumentVariants = [
      ["app-server", "--stdio"],
      ["app-server", "--listen", "stdio://"],
    ]

    return argumentVariants.map { arguments in
      Self(arguments: arguments, environment: environment)
    }
  }

  static func shouldRetry(after error: Error) -> Bool {
    if let rpcError = error as? RPCErrorPayload {
      let message = rpcError.message.lowercased()
      if ["unauthorized", "forbidden", "not signed in", "401", "403"]
        .contains(where: message.contains)
      {
        return false
      }
      // -32603 is the app-server's usual upstream transport wrapper. The
      // -320xx range includes transient server overload responses.
      return rpcError.code == -32603
        || (-32099...(-32000)).contains(rpcError.code)
    }

    switch error {
    case CodexAppServerClientError.timeout,
      CodexAppServerClientError.terminated,
      CodexAppServerClientError.invalidProtocol:
      return true
    case CredentialIdentityError.accountChanged:
      return true
    default:
      return false
    }
  }
}

public enum CodexAppServerProcessEnvironment {
  public static func resolve(
    base: [String: String] = ProcessInfo.processInfo.environment,
    systemProxies: [String: Any]? = nil
  ) -> [String: String] {
    let settings =
      systemProxies
      ?? (SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:])
    var updated = base
    for key in ["http_proxy", "https_proxy", "all_proxy", "no_proxy"] {
      // reqwest/curl-style clients prefer lowercase. Keep both forms equal
      // so subprocesses cannot accidentally select conflicting routes.
      if let value = base[key] ?? base[key.uppercased()] {
        updated[key] = value
        updated[key.uppercased()] = value
      }
    }

    if updated["all_proxy"] == nil {
      for (key, prefix) in [("http_proxy", "HTTP"), ("https_proxy", "HTTPS")] {
        if updated[key] == nil,
          let proxy = proxyURL(prefix: prefix, scheme: "http", settings: settings)
        {
          updated[key] = proxy
          updated[key.uppercased()] = proxy
        }
      }
      if updated["http_proxy"] == nil, updated["https_proxy"] == nil,
        let proxy = proxyURL(prefix: "SOCKS", scheme: "socks5h", settings: settings)
      {
        updated["all_proxy"] = proxy
        updated["ALL_PROXY"] = proxy
      }
    }

    if ["http_proxy", "https_proxy", "all_proxy"].contains(where: {
      !(updated[$0] ?? "").isEmpty
    }) {
      var exceptions = (updated["no_proxy"] ?? "")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      let systemExceptions = (settings["ExceptionsList"] as? [String] ?? [])
        .filter { $0 != "<local>" }
        .map { $0.hasPrefix("*.") ? String($0.dropFirst()) : $0 }
      for host in ["localhost", "127.0.0.1", "::1"] + systemExceptions
      where !exceptions.contains(host) {
        exceptions.append(host)
      }
      updated["no_proxy"] = exceptions.joined(separator: ",")
      updated["NO_PROXY"] = updated["no_proxy"]
    }
    return updated
  }

  private static func proxyURL(
    prefix: String, scheme: String, settings: [String: Any]
  ) -> String? {
    guard (settings["\(prefix)Enable"] as? NSNumber)?.intValue == 1,
      let rawHost = settings["\(prefix)Proxy"] as? String,
      let port = (settings["\(prefix)Port"] as? NSNumber)?.intValue,
      (1...65_535).contains(port)
    else { return nil }
    let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !host.isEmpty,
      host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
      host.rangeOfCharacter(from: CharacterSet(charactersIn: "/@?#")) == nil
    else { return nil }
    var components = URLComponents()
    components.scheme = scheme
    components.host = host
    components.port = port
    return components.url?.absoluteString
  }
}

enum CodexAppServerClientError: LocalizedError {
  case launchFailed(String)
  case timeout
  case terminated(Int32)
  case missingResponse(String)
  case missingResult(String)
  case notSignedIn
  case invalidProtocol

  var errorDescription: String? {
    switch self {
    case .launchFailed(let message):
      return "启动 Codex app-server 失败：\(message)"
    case .timeout:
      return "读取 Codex 限额超时"
    case .terminated(let status):
      return "Codex app-server 已退出，状态码：\(status)"
    case .missingResponse(let method):
      return "Codex app-server 未返回 \(method)"
    case .missingResult(let method):
      return "Codex app-server 的 \(method) 响应缺少结果"
    case .notSignedIn:
      return "Codex 当前未登录 ChatGPT"
    case .invalidProtocol:
      return "Codex app-server 返回了无法解析的数据"
    }
  }
}

private struct RPCResponseHeader: Decodable {
  let id: Int?
  let error: RPCErrorPayload?
}

private struct RPCResponse: Sendable {
  let data: Data
  let receivedAt: Date
  let receivedUptime: TimeInterval
}

private struct CodexAppServerProbe: Sendable {
  let executableURL: URL
  let arguments: [String]
  let environment: [String: String]
  let cachedCreditCount: Int?

  func run(deadline: TimeInterval) throws -> [Int: RPCResponse] {
    try Task.checkCancellation()
    guard ProcessInfo.processInfo.systemUptime < deadline else {
      throw CodexAppServerClientError.timeout
    }
    let process = Process()
    let standardInput = Pipe()
    let standardOutput = Pipe()

    process.executableURL = executableURL
    process.arguments = arguments
    process.environment = environment
    process.standardInput = standardInput
    process.standardOutput = standardOutput
    process.standardError = FileHandle.nullDevice

    do {
      try process.run()
    } catch {
      throw CodexAppServerClientError.launchFailed(error.localizedDescription)
    }

    let inputHandle = standardInput.fileHandleForWriting
    let outputHandle = standardOutput.fileHandleForReading

    defer {
      try? inputHandle.close()
      try? outputHandle.close()
      stop(process, deadline: deadline)
    }

    // A helper can close stdin before its last response reaches us. Keep
    // EPIPE local to this descriptor without changing process-wide signals.
    guard fcntl(inputHandle.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
      throw CodexAppServerClientError.invalidProtocol
    }

    write(
      "{\"method\":\"initialize\",\"id\":0,\"params\":{\"clientInfo\":{\"name\":\"codex-monitor\",\"title\":\"Codex Monitor\",\"version\":\"0.1.0\"}}}\n",
      to: inputHandle
    )

    var frame = Data()
    var discardingLine = false
    var bytes = [UInt8](repeating: 0, count: 16_384)
    var responses: [Int: RPCResponse] = [:]
    let outputDescriptor = outputHandle.fileDescriptor
    let currentFlags = fcntl(outputDescriptor, F_GETFL)
    guard currentFlags >= 0,
      fcntl(outputDescriptor, F_SETFL, currentFlags | O_NONBLOCK) >= 0
    else {
      throw CodexAppServerClientError.invalidProtocol
    }
    var descriptor = pollfd(
      fd: outputDescriptor,
      events: Int16(POLLIN | POLLHUP | POLLERR),
      revents: 0
    )
    var didSendInitialized = false
    var didSendAccountDataRequests = false
    var rateLimitsReceivedAt: TimeInterval?
    var waitingForCredits = false
    var didRetryRateLimitParameters = false

    while ProcessInfo.processInfo.systemUptime < deadline {
      try Task.checkCancellation()
      let remainingMilliseconds = max(
        1,
        Int(min(100, (deadline - ProcessInfo.processInfo.systemUptime) * 1_000))
      )
      descriptor.revents = 0
      let pollResult = Darwin.poll(&descriptor, 1, Int32(remainingMilliseconds))

      if pollResult < 0 {
        if errno == EINTR {
          continue
        }
        throw CodexAppServerClientError.invalidProtocol
      }

      if pollResult > 0,
        descriptor.revents & Int16(POLLIN | POLLHUP) != 0
      {
        let byteCount = bytes.withUnsafeMutableBytes {
          Darwin.read(outputDescriptor, $0.baseAddress, $0.count)
        }
        if byteCount > 0 {
          try consumeLines(
            bytes.prefix(byteCount), frame: &frame, discardingLine: &discardingLine,
            receivedAt: Date(), receivedUptime: ProcessInfo.processInfo.systemUptime,
            into: &responses)
        } else if byteCount == 0 {
          // EOF is permanent even if the child is still running.
          if responses[1] != nil, responses[2] != nil { return responses }
          throw CodexAppServerClientError.invalidProtocol
        } else if byteCount < 0, errno != EAGAIN, errno != EWOULDBLOCK,
          errno != EINTR
        {
          throw CodexAppServerClientError.invalidProtocol
        }
      }

      if responses[0] != nil, !didSendInitialized {
        write(
          "{\"method\":\"initialized\",\"params\":{}}\n"
            + "{\"method\":\"account/read\",\"id\":1,\"params\":{\"refreshToken\":false}}\n",
          to: inputHandle
        )
        didSendInitialized = true
      }

      if let accountData = responses[1]?.data, !didSendAccountDataRequests {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let account = try decoder.decode(RPCEnvelope<AccountReadResult>.self, from: accountData)
        if let error = account.error { throw error }
        if account.result?.requiresOpenaiAuth == true, account.result?.account == nil {
          throw CodexAppServerClientError.notSignedIn
        }
        write(
          // Get the quota and count first. Card details are optional and bounded.
          "{\"method\":\"account/rateLimits/read\",\"id\":2,\"params\":{\"excludeResetCreditDetails\":true}}\n"
            + "{\"method\":\"account/usage/read\",\"id\":3}\n",
          to: inputHandle
        )
        didSendAccountDataRequests = true
      }

      if rateLimitsReceivedAt == nil, let response = responses[2] {
        let header = try JSONDecoder().decode(RPCResponseHeader.self, from: response.data)
        if let error = header.error {
          if error.code == -32602, !didRetryRateLimitParameters {
            // Older CLI builds may not accept the background-poll parameter.
            didRetryRateLimitParameters = true
            responses.removeValue(forKey: 2)
            write("{\"method\":\"account/rateLimits/read\",\"id\":2}\n", to: inputHandle)
          } else {
            throw error
          }
        } else {
          rateLimitsReceivedAt = response.receivedUptime
          if let credits = parseRawQuotaResult(from: response.data)?.credits,
            credits.count > 0, !credits.hasDetails, credits.count != cachedCreditCount
          {
            waitingForCredits = true
            write("{\"method\":\"account/rateLimits/read\",\"id\":4}\n", to: inputHandle)
          }
        }
      }

      if let rateLimitsReceivedAt {
        let elapsed = ProcessInfo.processInfo.systemUptime - rateLimitsReceivedAt
        let tokenReady = responses[3] != nil || elapsed >= 2
        let creditsReady = !waitingForCredits || responses[4] != nil || elapsed >= 4
        if tokenReady && creditsReady {
          return responses
        }
      }

      // A short-lived helper may have exited with a final response still
      // queued in the pipe. Read through EOF before reporting termination.
      if pollResult == 0, !process.isRunning {
        if responses[1] != nil, responses[2] != nil {
          return responses
        }
        throw CodexAppServerClientError.terminated(process.terminationStatus)
      }
    }

    // Token activity is optional; a slow optional request must not discard a
    // valid quota response that arrived just before the deadline.
    if responses[1] != nil, responses[2] != nil {
      return responses
    }
    throw CodexAppServerClientError.timeout
  }

  private func write(
    _ payload: String,
    to handle: FileHandle
  ) {
    do {
      try handle.write(contentsOf: Data(payload.utf8))
    } catch {
      // The read loop will surface the process termination or timeout with a
      // more useful app-server error if the child exits while writing.
    }
  }

  private func consumeLines(
    _ bytes: ArraySlice<UInt8>,
    frame: inout Data,
    discardingLine: inout Bool,
    receivedAt: Date,
    receivedUptime: TimeInterval,
    into responses: inout [Int: RPCResponse]
  ) throws {
    // Search only new bytes, even for fragmented replies. Bound an
    // unterminated frame independent of the process timeout.
    var rest = bytes
    while !rest.isEmpty {
      let newline = rest.firstIndex(of: 0x0A)
      let end = newline ?? rest.endIndex
      if discardingLine || frame.count + (end - rest.startIndex) > 4 * 1_024 * 1_024 {
        // Discard through the delimiter. Never parse a tail as a new RPC
        // reply, or lose a valid quota to a huge optional usage message.
        frame = Data()
        discardingLine = newline == nil
        guard let newline else { return }
        rest = rest[(newline + 1)...]
        continue
      }
      frame.append(contentsOf: rest[..<end])
      guard let newline else { return }
      rest = rest[(newline + 1)...]
      let line = frame
      frame = Data()
      guard !line.isEmpty else { continue }

      let header: RPCResponseHeader
      do {
        header = try JSONDecoder().decode(RPCResponseHeader.self, from: line)
      } catch {
        continue
      }

      if header.id == 0, let error = header.error {
        throw error
      }
      if let id = header.id, (0...4).contains(id), responses[id] == nil {
        responses[id] = RPCResponse(
          data: line, receivedAt: receivedAt, receivedUptime: receivedUptime)
      }
    }
  }

  private func stop(_ process: Process, deadline: TimeInterval) {
    guard process.isRunning else {
      return
    }

    process.terminate()
    let gracefulDeadline = min(deadline, ProcessInfo.processInfo.systemUptime + 0.15)
    while process.isRunning, ProcessInfo.processInfo.systemUptime < gracefulDeadline {
      usleep(10_000)
    }
    if process.isRunning {
      kill(process.processIdentifier, SIGKILL)
    }
    process.waitUntilExit()
  }
}
