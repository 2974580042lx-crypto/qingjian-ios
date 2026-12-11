import Foundation
import UIKit
import CryptoKit

extension AppStore {
    func refreshIdleTimerLock() {
        guard !isPreview else { return }
        let keepsAwake = activeFileJobKeepsAwakeCount > 0 || (live.messageID != nil && BackgroundExecutionSettings.keepAwakeEnabled)
        if UIApplication.shared.isIdleTimerDisabled != keepsAwake { UIApplication.shared.isIdleTimerDisabled = keepsAwake }
    }

    func handleBackgroundTaskExpiration() {
        flushPending(force: true)
        persistNow()
        agentRunStore.flushToDisk()
        // Expiry ends only this process's stream. A stored Responses job survives.
        cancelLocalGeneration()
    }

    func responseFingerprint(_ provider: AIProvider) -> String {
        let value: String
        if provider == .compatible {
            value = ((try? compatible.configuration.validatedURL().absoluteString) ?? "") + "|" + compatible.configuration.activeModel + "|" + compatible.activeAPIKey
        } else { value = subscription.accountLabel }
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func availablePendingResponse(releaseLocked: Bool = false) -> PendingBackgroundResponse? {
        guard let pending = PendingBackgroundResponseStore.load() else { return nil }
        let owner = threads.first { $0.id == pending.threadID }
        let unavailable = owner.map { isHidden($0) || (project($0.projectID)?.isLocked == true && activeThread?.projectID != $0.projectID) } ?? true
        guard pending.isCurrent(fingerprint: responseFingerprint(pending.provider)),
              owner?.messages.last?.id == pending.messageID, !(releaseLocked && unavailable) else {
            if activeRemoteResponse?.messageID == pending.messageID { activeRemoteResponse = nil }
            PendingBackgroundResponseStore.clear()
            noticeMessage = "先前云端任务已过期、账户已变更或项目已锁定。本地已保留的回答可继续生成。"
            return nil
        }
        return pending
    }

    func abandonPendingResponse() {
        guard let pending = PendingBackgroundResponseStore.load() else { return }
        if generatingThreadID == pending.threadID { stopGeneration() }
        else {
            clearRemoteResponse(for: pending.messageID)
            cancelRemoteResponse(pending)
        }
        noticeMessage = "已移除本地恢复任务，并尝试取消对应的云端请求。"
    }

    func clearRemoteResponse(for id: UUID) {
        guard activeRemoteResponse?.messageID == id || (activeRemoteResponse == nil && PendingBackgroundResponseStore.load()?.messageID == id) else { return }
        activeRemoteResponse = nil
        PendingBackgroundResponseStore.clear()
    }

    func cancelRemoteResponse(_ pending: PendingBackgroundResponse) {
        Task { @MainActor in
            guard pending.endpointFingerprint == responseFingerprint(pending.provider) else { return }
            if pending.provider == .chatGPT { await subscription.cancelResponse(id: pending.responseID) }
            if pending.provider == .compatible { await compatible.cancelResponse(id: pending.responseID) }
        }
    }

    func isRecoverableStreamDisconnect(_ error: Error) -> Bool {
        if case ChatError.incompleteStream = error { return true }
        if error is ChatConnectionFailure || error as? CompatibleEndpointError == .offline { return true }
        if let error = error as? SubscriptionError {
            if case .service(_, let status) = error { return status == 429 || status >= 500 }
            return error == .incomplete || error == .timeout
        }
        if let error = error as? CompatibleEndpointError {
            if case .http(let status) = error { return status == 429 || status >= 500 }
            if error == .rateLimited { return true }
        }
        if let error = error as? URLError {
            return [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost,
                    .cannotFindHost, .dnsLookupFailed, .cancelled, .dataNotAllowed].contains(error.code)
        }
        return false
    }

    func continueInterruptedAnswer(threadID: UUID, messageID: UUID) {
        guard !isPreview, !isGenerating, canPersist,
              let thread = threads.first(where: { $0.id == threadID }), !isHidden(thread),
              let answer = thread.messages.last, answer.id == messageID, answer.role == .assistant,
              answer.canResume
        else { return }
        if let pending = availablePendingResponse(), pending.messageID == messageID,
           pending.endpointFingerprint == responseFingerprint(pending.provider) {
            resumePendingBackgroundResponseIfNeeded()
            return
        }
        let service = answer.provider ?? provider(for: thread)
        guard isReady(service) else { errorMessage = "请先连接原回答使用的服务。"; return }
        _ = startGeneration(threadID: threadID, providerOverride: service, continuing: answer)
    }

    func resumePendingBackgroundResponseIfNeeded() {
        guard !isPreview, canPersist, !isGenerating, backgroundRecoveryTask == nil,
              UIApplication.shared.applicationState == .active, let pending = availablePendingResponse() else { return }
        let tid = pending.threadID, mid = pending.messageID
        guard let ti = threads.firstIndex(where: { $0.id == tid }),
              let answer = threads[ti].messages.last, answer.id == mid, answer.role == .assistant,
              answer.state != .complete, answer.provider == pending.provider else {
            PendingBackgroundResponseStore.clear()
            activeRemoteResponse = nil
            return
        }
        guard !isHidden(threads[ti]), project(threads[ti].projectID)?.isLocked != true || activeThread?.projectID == threads[ti].projectID,
              pending.endpointFingerprint == responseFingerprint(pending.provider),
              isReady(pending.provider) else { return }
        let prefix = String(decoding: answer.content.utf8.prefix(max(0, pending.prefixContentBytes ?? 0)), as: UTF8.self)
        let reasoningPrefix = String(decoding: answer.reasoning.utf8.prefix(max(0, pending.prefixReasoningBytes ?? 0)), as: UTF8.self)
        activeRemoteResponse = pending
        toolRoundState = pending.roundState ?? ToolRoundState()
        progressTracker.startedAt = Date()
        countedUsageBeforeContinuation = pending.countedUsage
        generatingThreadID = tid
        let mi = threads[ti].messages.count - 1
        threads[ti].messages[mi].state = .streaming
        restartColabOutput(threadID: tid, messageID: mid, content: answer.content, reasoning: answer.reasoning)
        refreshIdleTimerLock()
        generationProgress = ChatStreamProgress(phase: .waiting, elapsedSeconds: 0, receivedBytes: 0, httpStatus: nil)
        backgroundRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var state: MessageState = .stopped
            var note: String? = "云端任务尚未完成，回到前台或点「继续生成」可再次同步。"
            var toolEvents: [StreamEvent]?
            var consecutiveErrors = 0
            do {
                for attempt in 0..<180 {
                    if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
                    try Task.checkCancellation()
                    guard UIApplication.shared.applicationState == .active,
                          self.responseFingerprint(pending.provider) == pending.endpointFingerprint,
                          let current = self.threads.first(where: { $0.id == tid }), !self.isHidden(current) else { break }
                    let data: Data
                    do {
                        if pending.provider == .compatible { data = try await self.compatible.fetchResponse(id: pending.responseID) }
                        else { data = try await self.subscription.fetchResponse(id: pending.responseID) }
                        consecutiveErrors = 0
                    } catch {
                        consecutiveErrors += 1
                        if self.isRecoverableStreamDisconnect(error), consecutiveErrors < 5 { continue }
                        throw error
                    }
                    let parsed = try await Task.detached(priority: .userInitiated) {
                        try ResponsesStreamDecoder.parseCompletedResponse(data)
                    }.value
                    try Task.checkCancellation()
                    guard self.activeRemoteResponse?.responseID == pending.responseID, UIApplication.shared.applicationState == .active,
                          self.responseFingerprint(pending.provider) == pending.endpointFingerprint,
                          let chat = self.threads.first(where: { $0.id == tid }), chat.messages.last?.id == mid, !self.isHidden(chat) else { break }
                    if let error = parsed.errorMessage {
                        self.clearRemoteResponse(for: mid)
                        note = SermoGovernanceTools.redactSecrets(in: error)
                        break
                    }
                    let done = parsed.status == "completed" || parsed.status == "incomplete"
                    let body = parsed.events.map(\.content).joined()
                    let thought = parsed.events.map(\.reasoning).joined()
                    let text = body.isEmpty ? self.live.content : prefix + body
                    let reasoning = thought.isEmpty ? self.live.reasoning : reasoningPrefix + thought
                    if done || text.utf8.count > self.live.content.utf8.count || reasoning.utf8.count > self.live.reasoning.utf8.count {
                        self.restartColabOutput(threadID: tid, messageID: mid,
                            content: done || text.utf8.count >= self.live.content.utf8.count ? text : self.live.content,
                            reasoning: done || reasoning.utf8.count >= self.live.reasoning.utf8.count ? reasoning : self.live.reasoning)
                    }
                    guard done else { continue }
                    let existingImageCount = self.generatedImages[mid]?.count ?? 0
                    var imageIndex = 0
                    for var event in parsed.events {
                        event.content = ""
                        event.reasoning = ""
                        if !event.generatedImageBase64.isEmpty {
                            let images = event.generatedImageBase64
                            event.generatedImageBase64 = Array(images.dropFirst(max(0, existingImageCount - imageIndex)))
                            imageIndex += images.count
                        }
                        self.receive(event, threadID: tid, messageID: mid)
                    }
                    self.flushPending(force: true)
                    if parsed.status == "completed", parsed.events.contains(where: { !$0.toolCalls.isEmpty }) {
                        toolEvents = parsed.events
                    } else {
                        self.storeUsage(TokenUsage.combined(pending.previousUsage, parsed.events.compactMap(\.usage).last), threadID: tid, answerID: mid)
                        state = parsed.status == "completed" ? .complete : .stopped
                        note = state == .complete ? nil : "回答未完成，可以继续生成。"
                    }
                    if toolEvents == nil { self.clearRemoteResponse(for: mid) }
                    break
                }
            } catch {
                if Task.isCancelled { note = "已停止生成。" }
                else if self.isRecoverableStreamDisconnect(error) { note = "网络暂不可用，稍后点「继续生成」同步云端进度。" }
                else {
                    self.clearRemoteResponse(for: mid)
                    note = "云端结果无法同步，已保留现有内容，可以继续生成。"
                }
            }
            self.backgroundRecoveryTask = nil
            self.generationProgress = nil
            if let events = toolEvents, !Task.isCancelled,
               var current = self.threads.first(where: { $0.id == tid })?.messages.last, current.id == mid {
                current.usage = pending.previousUsage
                current.interruptedRound = self.toolRoundState
                if self.startGeneration(threadID: tid, providerOverride: pending.provider, continuing: current, recoveredEvents: events) {
                    return
                }
                note = "工具步骤暂未执行，可继续生成。"
            }
            self.finish(threadID: tid, messageID: mid, state: state, note: note)
            self.generatingThreadID = nil
            self.persistNow()
            if state == .complete { self.updateMemoryAfterAnswer(threadID: tid) }
        }
    }
}
