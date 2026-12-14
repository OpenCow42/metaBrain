import Foundation
import MetaBrainCore

private enum ServerStorePathHeaderError: Error, CustomStringConvertible {
    case invalidStorePathHeader

    var description: String {
        switch self {
        case .invalidStorePathHeader:
            return "\(MetaBrainStoreRegistry.storePathHeader) must be a base64-encoded UTF-8 store path"
        }
    }
}

public struct ServerRouter: Sendable {
    private let storeServer: MetaBrainStoreServer?
    private let storeRegistry: MetaBrainStoreRegistry?
    private let defaultStorePath: String
    private var accessToken: ServerAccessToken?

    public init(storeServer: MetaBrainStoreServer? = nil) {
        self.storeServer = storeServer
        self.storeRegistry = nil
        self.defaultStorePath = ServerServeConfiguration.defaultStorePath
    }

    /// Authenticate all routes against one already-open store, without a store registry.
    public init(sharing storeServer: MetaBrainStoreServer, accessToken: ServerAccessToken) {
        self.init(storeServer: storeServer)
        self.accessToken = accessToken
    }

    public init(
        storeRegistry: MetaBrainStoreRegistry,
        defaultStorePath: String = ServerServeConfiguration.defaultStorePath
    ) {
        self.storeServer = nil
        self.storeRegistry = storeRegistry
        self.defaultStorePath = defaultStorePath
    }

    public init(configuration: ServerServeConfiguration) {
        self.init(
            storeRegistry: MetaBrainStoreRegistry(
                idleTimeoutSeconds: configuration.storeIdleTimeoutSeconds
            ),
            defaultStorePath: configuration.storePath
        )
    }

    public func route(_ request: ServerHTTPRequest) async -> ServerHTTPResponse {
        let path = normalizedPath(request.path)
        if let accessToken {
            let credentials = request.headers.filter { $0.key.lowercased() == "authorization" }
            guard credentials.count == 1, accessToken.accepts(authorization: credentials.first?.value) else {
                return jsonResponse(
                    statusCode: 401,
                    payload: ServerErrorPayload(error: "unauthorized", message: "A valid access token is required."),
                    additionalHeaders: ["WWW-Authenticate": "Bearer"]
                )
            }
            let storeHeader = MetaBrainStoreRegistry.storePathHeader.lowercased()
            guard path != "/v1/init", !request.headers.keys.contains(where: { $0.lowercased() == storeHeader }) else {
                return jsonResponse(
                    statusCode: 403,
                    payload: ServerErrorPayload(error: "forbidden", message: "Cannot select or initialize a shared store.")
                )
            }
        }

        switch (request.method, path) {
        case (.get, "/health"):
            return jsonResponse(statusCode: 200, payload: ServerHealthPayload())
        case (_, "/health"):
            return methodNotAllowed(request, allowedMethod: "GET")
        case (.get, "/v1/version"):
            return routeVersion()
        case (_, "/v1/version"):
            return methodNotAllowed(request, allowedMethod: "GET")
        case (.post, "/v1/init"):
            do {
                let options = try decode(ServerInitializeRequest.self, from: request)
                return await routeStoreOperation(request, createIfMissing: true, initializingEmpty: options.empty ?? false) { storeServer in
                    await storeServer.initialize()
                }
            } catch {
                return errorResponse(for: error)
            }
        case (_, "/v1/init"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/ensure-guide"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.ensureAgentGuide()
            }
        case (_, "/v1/ensure-guide"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/put"):
            return await routeStoreOperation(request, createIfMissing: true) { storeServer in
                let decoded = try decode(ServerPutRequest.self, from: request)
                return try await storeServer.put(decoded)
            }
        case (_, "/v1/put"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/put-conditional"):
            do {
                let decoded = try decode(ServerConditionalPutRequest.self, from: request)
                let input = try decoded.documentInput()
                return await routeStoreOperation(request, createIfMissing: decoded.ifVersion == 0) { storeServer in
                    try await storeServer.put(input, ifVersion: decoded.ifVersion, bodyOnly: decoded.bodyOnly)
                }
            } catch {
                return errorResponse(for: error)
            }
        case (_, "/v1/put-conditional"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/put-markdown"):
            do {
                let decoded = try decode(ServerMarkdownPutRequest.self, from: request)
                let input = try decoded.documentInput()
                let createIfMissing = decoded.ifVersion == nil || decoded.ifVersion == 0
                return await routeStoreOperation(request, createIfMissing: createIfMissing) { storeServer in
                    try await storeServer.put(input, ifVersion: decoded.ifVersion)
                }
            } catch {
                return errorResponse(for: error)
            }
        case (_, "/v1/put-markdown"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/patch"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerPatchRequest.self, from: request)
                return try await storeServer.patch(decoded)
            }
        case (_, "/v1/patch"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/operation-undo"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.previewUndo(decode(OperationSelection.self, from: request))
            }
        case (.post, "/v1/wiki-changes"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.wikiChanges(decode(WikiChangeQuery.self, from: request))
            }
        case (.post, "/v1/operation-review"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.reviewOperation(decode(OperationSelection.self, from: request))
            }
        case (.post, "/v1/operation-history"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.operationHistory(decode(DocumentPath.self, from: request))
            }
        case (.post, "/v1/operation-inspect"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.inspectOperation(decode(ProjectOperation.self, from: request))
            }
        case (.post, "/v1/operation-check-citations"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.inspectOperation(decode(ProjectOperation.self, from: request), checkCitations: true)
            }
        case (.post, "/v1/operation-apply"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.applyOperation(decode(OperationPreview.self, from: request))
            }
        case (_, "/v1/wiki-changes"), (_, "/v1/operation-review"), (_, "/v1/operation-history"), (_, "/v1/operation-undo"),
             (_, "/v1/operation-inspect"), (_, "/v1/operation-check-citations"), (_, "/v1/operation-apply"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/source-stage-chunk"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.stageSourceChunk(decode(ServerSourceChunk.self, from: request))
            }
        case (.post, "/v1/source-finish-blob"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.finishSourceBlob(decode(ServerSourceFinishRequest.self, from: request))
            }
        case (.post, "/v1/source-descriptor"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.sourceDescriptor(decode(ServerSourceDescriptorRequest.self, from: request))
            }
        case (.post, "/v1/source-chunk"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.sourceChunk(decode(ServerSourceReadRequest.self, from: request))
            }
        case (_, "/v1/source-stage-chunk"), (_, "/v1/source-finish-blob"),
             (_, "/v1/source-descriptor"), (_, "/v1/source-chunk"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/move"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerMoveRequest.self, from: request)
                return try await storeServer.move(decoded)
            }
        case (_, "/v1/move"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/get"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerGetRequest.self, from: request)
                return try await storeServer.get(decoded)
            }
        case (_, "/v1/get"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/get-version"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerGetDocumentVersionRequest.self, from: request)
                return try await storeServer.getVersion(decoded)
            }
        case (_, "/v1/get-version"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/get-passage"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.getPassage(decode(ServerGetPassageRequest.self, from: request))
            }
        case (_, "/v1/get-passage"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/get-ref"):
            return await routeStoreOperation(request, encoding: { try $0.jsonData() }) { storeServer in
                try await storeServer.getEvidence(decode(ServerGetEvidenceRequest.self, from: request))
            }
        case (_, "/v1/get-ref"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/links"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.links(decode(ServerLinksRequest.self, from: request))
            }
        case (_, "/v1/links"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/graph"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.graph(decode(DocumentGraphQuery.self, from: request))
            }
        case (_, "/v1/graph"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/lint"):
            return await routeStoreOperation(request) { storeServer in
                try await storeServer.lint(decode(ServerLintRequest.self, from: request))
            }
        case (_, "/v1/lint"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/list"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerListRequest.self, from: request)
                return try await storeServer.list(decoded)
            }
        case (_, "/v1/list"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/tree"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerTreeRequest.self, from: request)
                return try await storeServer.tree(decoded)
            }
        case (_, "/v1/tree"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/search"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerSearchRequest.self, from: request)
                return try await storeServer.search(decoded)
            }
        case (_, "/v1/search"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/search-evidence"):
            return await routeStoreOperation(request, encoding: { try $0.jsonData() }) { storeServer in
                try await storeServer.searchEvidence(decode(ServerEvidenceSearchRequest.self, from: request))
            }
        case (_, "/v1/search-evidence"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/recall"):
            do {
                let decoded = try decode(ServerRecallRequest.self, from: request)
                let query = try decoded.searchQuery()
                let maxBytes = try decoded.validatedMaxBytes()
                return await routeStoreOperation(request) { storeServer in
                    try await storeServer.recall(query, maxBytes: maxBytes)
                }
            } catch {
                return errorResponse(for: error)
            }
        case (_, "/v1/recall"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/dump"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerDumpRequest.self, from: request)
                return try await storeServer.dump(decoded)
            }
        case (_, "/v1/dump"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/versions"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerVersionsRequest.self, from: request)
                return try await storeServer.versions(decoded)
            }
        case (_, "/v1/versions"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/prune"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerPruneRequest.self, from: request)
                return try await storeServer.prune(decoded)
            }
        case (_, "/v1/prune"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/delete"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerDeleteRequest.self, from: request)
                return try await storeServer.delete(decoded)
            }
        case (_, "/v1/delete"):
            return methodNotAllowed(request, allowedMethod: "POST")
        case (.post, "/v1/remove-version"):
            return await routeStoreOperation(request) { storeServer in
                let decoded = try decode(ServerRemoveVersionRequest.self, from: request)
                return try await storeServer.removeVersion(decoded)
            }
        case (_, "/v1/remove-version"):
            return methodNotAllowed(request, allowedMethod: "POST")
        default:
            return jsonResponse(
                statusCode: 404,
                payload: ServerErrorPayload(
                    error: "not_found",
                    message: "No server route exists for \(request.method.rawValue) \(request.path)."
                )
            )
        }
    }

    public func routeBlocking(_ request: ServerHTTPRequest) -> ServerHTTPResponse {
        try! ServerAsyncBridge.run {
            await route(request)
        }
    }

    private func normalizedPath(_ path: String) -> String {
        guard let questionMark = path.firstIndex(of: "?") else {
            return path
        }
        return String(path[..<questionMark])
    }

    private func routeVersion() -> ServerHTTPResponse {
        jsonResponse(
            statusCode: 200,
            payload: VersionOutput(
                currentTag: MetaBrainVersion.currentSoftwareTag(),
                releaseCheck: nil
            )
        )
    }

    private func routeStoreOperation<T: Encodable & Sendable>(
        _ request: ServerHTTPRequest,
        createIfMissing: Bool = false,
        initializingEmpty: Bool? = nil,
        encoding: (T) throws -> Data = { try MetaBrainJSON.encoder().encode($0) },
        _ operation: @escaping @Sendable (MetaBrainStoreServer) async throws -> T
    ) async -> ServerHTTPResponse {
        if let storeServer {
            do {
                let payload = try await operation(storeServer)
                return jsonResponse(statusCode: 200, body: try encoding(payload))
            } catch {
                return errorResponse(for: error)
            }
        }

        guard let storeRegistry else {
            return jsonResponse(
                statusCode: 500,
                payload: ServerErrorPayload(
                    error: "server_not_configured",
                    message: "The daemon store is not available."
                )
            )
        }

        do {
            let payload = try await storeRegistry.withStore(
                at: try storePath(for: request),
                createIfMissing: createIfMissing,
                initializingEmpty: initializingEmpty,
                operation: operation
            )
            return jsonResponse(statusCode: 200, body: try encoding(payload))
        } catch {
            return errorResponse(for: error)
        }
    }

    private func storePath(for request: ServerHTTPRequest) throws -> String {
        guard let value = request.headers.first(where: {
            $0.key.lowercased() == MetaBrainStoreRegistry.storePathHeader.lowercased()
        })?.value else {
            return defaultStorePath
        }

        guard let storePath = MetaBrainStoreRegistry.storePath(fromHeaderValue: value) else {
            throw ServerStorePathHeaderError.invalidStorePathHeader
        }
        return storePath
    }

    private func methodNotAllowed(_ request: ServerHTTPRequest, allowedMethod: String) -> ServerHTTPResponse {
        jsonResponse(
            statusCode: 405,
            payload: ServerErrorPayload(
                error: "method_not_allowed",
                message: "\(request.method.rawValue) is not supported for \(normalizedPath(request.path))."
            ),
            additionalHeaders: ["Allow": allowedMethod]
        )
    }

    private func decode<T: Decodable>(_ type: T.Type, from request: ServerHTTPRequest) throws -> T {
        let body = request.body.isEmpty ? Data("{}".utf8) : request.body
        return try MetaBrainJSON.decoder().decode(type, from: body)
    }

    private func errorResponse(for error: Error) -> ServerHTTPResponse {
        if let storeError = error as? MetaBrainStoreError {
            return storeErrorResponse(storeError)
        }

        if let patchError = error as? MetaBrainPatchError {
            return patchErrorResponse(patchError)
        }

        if case ProjectOperationError.conflict(let message) = error {
            return jsonResponse(
                statusCode: 409,
                payload: ServerErrorPayload(error: "conflict", message: message)
            )
        }

        if error as? ServerPassageError == .passageNotFound {
            return jsonResponse(
                statusCode: 404,
                payload: ServerErrorPayload(error: "passage_not_found", message: String(describing: error))
            )
        }

        if let evidenceError = error as? EvidenceError, case .blockNotFound = evidenceError {
            return jsonResponse(
                statusCode: 404,
                payload: ServerErrorPayload(error: "evidence_block_not_found", message: evidenceError.description)
            )
        }

        return jsonResponse(
            statusCode: 400,
            payload: ServerErrorPayload(
                error: "invalid_request",
                message: String(describing: error)
            )
        )
    }

    private func storeErrorResponse(_ error: MetaBrainStoreError) -> ServerHTTPResponse {
        switch error {
        case .storeNotFound:
            return jsonResponse(
                statusCode: 404,
                payload: ServerErrorPayload(
                    error: "store_not_found",
                    message: error.description
                )
            )
        case .documentNotFound:
            return jsonResponse(
                statusCode: 404,
                payload: ServerErrorPayload(
                    error: "document_not_found",
                    message: error.description
                )
            )
        case .lintScopeNotFound:
            return jsonResponse(
                statusCode: 404,
                payload: ServerErrorPayload(error: "lint_scope_not_found", message: error.description)
            )
        case .documentVersionNotFound:
            return jsonResponse(
                statusCode: 404,
                payload: ServerErrorPayload(
                    error: "document_version_not_found",
                    message: error.description
                )
            )
        case .invalidDocumentVersion:
            return jsonResponse(
                statusCode: 400,
                payload: ServerErrorPayload(
                    error: "invalid_request",
                    message: error.description
                )
            )
        case .documentVersionConflict, .documentVersionExhausted, .pathAlreadyExists, .currentVersionCannotBeRemoved:
            return jsonResponse(
                statusCode: 409,
                payload: ServerErrorPayload(
                    error: "conflict",
                    message: error.description
                )
            )
        default:
            return jsonResponse(
                statusCode: 500,
                payload: ServerErrorPayload(
                    error: "store_error",
                    message: error.description
                )
            )
        }
    }

    private func patchErrorResponse(_ error: MetaBrainPatchError) -> ServerHTTPResponse {
        switch error {
        case .documentNotFound:
            return jsonResponse(
                statusCode: 404,
                payload: ServerErrorPayload(
                    error: "document_not_found",
                    message: error.description
                )
            )
        default:
            return jsonResponse(
                statusCode: 400,
                payload: ServerErrorPayload(
                    error: "invalid_patch",
                    message: error.description
                )
            )
        }
    }

    private func jsonResponse<T: Encodable>(
        statusCode: Int,
        payload: T,
        additionalHeaders: [String: String] = [:]
    ) -> ServerHTTPResponse {
        jsonResponse(
            statusCode: statusCode,
            body: try! MetaBrainJSON.encoder().encode(payload),
            additionalHeaders: additionalHeaders
        )
    }

    private func jsonResponse(
        statusCode: Int,
        body: Data,
        additionalHeaders: [String: String] = [:]
    ) -> ServerHTTPResponse {
        var headers = [
            "Cache-Control": "no-store",
            "Content-Type": "application/json; charset=utf-8",
        ]
        for (name, value) in additionalHeaders {
            headers[name] = value
        }

        return ServerHTTPResponse(
            statusCode: statusCode,
            headers: headers,
            body: body
        )
    }
}
