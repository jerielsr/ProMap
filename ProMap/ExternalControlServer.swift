import Darwin
import Foundation
import Network

@MainActor
final class ExternalControlServer: ObservableObject {
    @Published private(set) var status = "HTTP control is off"
    @Published private(set) var isRunning = false

    private let project: ProjectStore
    private var listener: NWListener?
    private var listenerGeneration: UInt64 = 0
    private var pendingListener: (generation: UInt64, port: UInt16, bindAddress: String)?
    private var waitingForListenerCancellation = false
    private var retryWorkItem: DispatchWorkItem?
    private var retryAttempt = 0
    private let maximumRetryAttempts = 5

    init(project: ProjectStore) { self.project = project }

    func configure() {
        if project.document.settings.httpEnabled { start() } else { stop() }
    }

    func start() {
        let settings = project.document.settings
        guard NWEndpoint.Port(rawValue: settings.httpPort) != nil else {
            status = "Invalid HTTP port"
            return
        }

        retryWorkItem?.cancel()
        retryWorkItem = nil
        retryAttempt = 0
        listenerGeneration &+= 1
        let generation = listenerGeneration
        isRunning = false
        status = "Starting HTTP control…"

        if waitingForListenerCancellation {
            pendingListener = (generation, settings.httpPort, settings.httpBindAddress)
            return
        }
        if let previousListener = listener {
            listener = nil
            pendingListener = (generation, settings.httpPort, settings.httpBindAddress)
            waitingForListenerCancellation = true
            previousListener.cancel()
            return
        }
        startListener(port: settings.httpPort, bindAddress: settings.httpBindAddress, generation: generation)
    }

    private func startListener(port rawPort: UInt16, bindAddress: String, generation: UInt64) {
        guard generation == listenerGeneration,
              let port = NWEndpoint.Port(rawValue: rawPort) else { return }
        do {
            let parameters = NWParameters.tcp
            let host: NWEndpoint.Host = bindAddress == "0.0.0.0"
                ? .ipv4(.any) : NWEndpoint.Host(bindAddress)
            parameters.requiredLocalEndpoint = .hostPort(host: host, port: port)
            let server = try NWListener(using: parameters)
            server.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .main)
                Task { @MainActor [weak self] in
                    self?.receiveRequest(on: connection, buffer: Data())
                }
            }
            server.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.handleListenerState(state, generation: generation, port: rawPort)
                }
            }
            listener = server
            server.start(queue: .main)
        } catch {
            isRunning = false
            scheduleRetry(port: rawPort, bindAddress: bindAddress, generation: generation,
                          message: error.localizedDescription)
        }
    }

    private func handleListenerState(_ state: NWListener.State, generation: UInt64, port: UInt16) {
        if case .cancelled = state, waitingForListenerCancellation {
            waitingForListenerCancellation = false
            guard let pendingListener else { return }
            self.pendingListener = nil
            guard pendingListener.generation == listenerGeneration else { return }
            startListener(port: pendingListener.port,
                          bindAddress: pendingListener.bindAddress,
                          generation: pendingListener.generation)
            return
        }
        guard generation == listenerGeneration else { return }
        switch state {
        case .ready:
            retryWorkItem?.cancel()
            retryWorkItem = nil
            retryAttempt = 0
            isRunning = true
            status = "Listening on port \(port)"
        case .failed(let error):
            isRunning = false
            let failedListener = listener
            listener = nil
            failedListener?.cancel()
            scheduleRetry(port: port,
                          bindAddress: project.document.settings.httpBindAddress,
                          generation: generation,
                          message: error.localizedDescription)
        case .cancelled:
            isRunning = false
        default:
            break
        }
    }

    private func scheduleRetry(port: UInt16, bindAddress: String, generation: UInt64, message: String) {
        guard generation == listenerGeneration,
              project.document.settings.httpEnabled,
              project.document.settings.httpPort == port,
              project.document.settings.httpBindAddress == bindAddress else { return }
        guard retryAttempt < maximumRetryAttempts else {
            status = "HTTP error: \(message) · automatic retries exhausted"
            return
        }

        retryAttempt += 1
        let delay = pow(2.0, Double(retryAttempt - 1))
        status = "HTTP error: \(message) · retrying in \(Int(delay))s (\(retryAttempt)/\(maximumRetryAttempts))"
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  generation == self.listenerGeneration,
                  self.project.document.settings.httpEnabled,
                  self.project.document.settings.httpPort == port,
                  self.project.document.settings.httpBindAddress == bindAddress else { return }
            self.retryWorkItem = nil
            self.startListener(port: port, bindAddress: bindAddress, generation: generation)
        }
        retryWorkItem?.cancel()
        retryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func stop() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
        retryAttempt = 0
        listenerGeneration &+= 1
        pendingListener = nil
        if let listener {
            self.listener = nil
            waitingForListenerCancellation = true
            listener.cancel()
        }
        isRunning = false
        if !project.document.settings.httpEnabled { status = "HTTP control is off" }
    }

    func universalURL() -> String {
        let bindAddress = project.document.settings.httpBindAddress
        let host = bindAddress == "127.0.0.1" ? bindAddress : (bindAddress == "0.0.0.0" ? Self.localIPv4Address() ?? "<Mac-IP>" : bindAddress)
        return "http://\(host):\(project.document.settings.httpPort)/api/v1/"
    }

    func companionURL(for token: String) -> String {
        let bindAddress = project.document.settings.httpBindAddress
        let host = bindAddress == "127.0.0.1" ? bindAddress : (bindAddress == "0.0.0.0" ? Self.localIPv4Address() ?? "<Mac-IP>" : bindAddress)
        return "http://\(host):\(project.document.settings.httpPort)/trigger/\(token)"
    }

    func triggerPayload(for token: String) -> String {
        "{\"triggerToken\":\"\(token)\"}"
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            Task { @MainActor [weak self] in
                var requestData = buffer
                if let data { requestData.append(data) }
                if let headerRange = requestData.range(of: Data("\r\n\r\n".utf8)) {
                    let bodyLength = Self.contentLength(in: requestData) ?? 0
                    let bodyReceived = requestData.count - headerRange.upperBound
                    if bodyLength > 32_768 {
                        let response = Self.json(status: 413, ["ok": false, "error": "Request body is too large"])
                        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                    } else if bodyReceived >= bodyLength {
                        let response = self?.handle(request: requestData) ?? Self.response(status: 500, body: "Server unavailable")
                        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                    } else if isComplete || error != nil || requestData.count > 32_768 {
                        connection.cancel()
                    } else {
                        self?.receiveRequest(on: connection, buffer: requestData)
                    }
                } else if isComplete || error != nil || requestData.count > 32_768 {
                    connection.cancel()
                } else {
                    self?.receiveRequest(on: connection, buffer: requestData)
                }
            }
        }
    }

    private func handle(request data: Data) -> Data {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)),
              let headerText = String(data: data[..<separator.lowerBound], encoding: .utf8),
              let requestLine = headerText.components(separatedBy: "\r\n").first else {
            return Self.json(status: 400, ["ok": false, "error": "Malformed request"])
        }
        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count >= 2,
              let rawPath = requestParts.dropFirst().first,
              let components = URLComponents(string: "http://localhost\(rawPath)") else {
            return Self.json(status: 400, ["ok": false, "error": "Malformed request"])
        }
        let method = requestParts[0].uppercased()
        let path = components.path
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let headers = Self.parseHeaders(headerText)
        let body = Data(data[separator.upperBound...])

        if method == "OPTIONS" {
            return Self.response(status: 200, bodyData: Data(), contentType: "application/json")
        }

        if path == "/api/v1" || path == "/api/v1/" {
            guard method == "POST" else { return Self.json(status: 405, ["ok": false, "error": "Use POST for the shared trigger URL"]) }
            guard let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let triggerToken = payload["triggerToken"] as? String,
                  !triggerToken.isEmpty,
                  Set(payload.keys).isSubset(of: ["triggerToken", "fadeMs"]) else {
                return Self.json(status: 400, ["ok": false, "error": "Expected JSON containing triggerToken and optional fadeMs"])
            }
            var fadeDuration: Double?
            if let fadeValue = payload["fadeMs"] {
                let milliseconds: Double?
                if let number = fadeValue as? NSNumber {
                    milliseconds = number.doubleValue
                } else if let string = fadeValue as? String {
                    milliseconds = Double(string)
                } else {
                    milliseconds = nil
                }
                guard let milliseconds, milliseconds.isFinite, (0...60_000).contains(milliseconds) else {
                    return Self.json(status: 400, ["ok": false, "error": "fadeMs must be between 0 and 60000"])
                }
                fadeDuration = milliseconds / 1_000
            }
            guard project.trigger(token: triggerToken, fadeDuration: fadeDuration) else {
                return Self.json(status: 401, ["ok": false, "error": "Invalid or revoked triggerToken"])
            }
            return Self.json(status: 200, ["ok": true, "triggerToken": triggerToken])
        }

        if path.hasPrefix("/trigger/") {
            guard method == "GET" else { return Self.json(status: 405, ["ok": false, "error": "Use GET for direct trigger URLs"]) }
            let token = String(path.dropFirst("/trigger/".count))
            return project.trigger(token: token)
                ? Self.json(status: 200, ["ok": true, "triggerToken": token])
                : Self.json(status: 404, ["ok": false, "error": "Unknown trigger token"])
        }
        if path == "/api/activate", let token = query["triggerToken"] {
            guard method == "GET" else { return Self.json(status: 405, ["ok": false, "error": "Use GET for this route"]) }
            return project.trigger(token: token)
                ? Self.json(status: 200, ["ok": true])
                : Self.json(status: 404, ["ok": false, "error": "Unknown trigger token"])
        }

        guard method == "GET" else { return Self.json(status: 405, ["ok": false, "error": "Use GET for this route"]) }
        let suppliedToken = query["token"] ?? headers["x-promap-token"] ?? ""
        guard suppliedToken == project.document.settings.httpToken else {
            return Self.json(status: 401, ["ok": false, "error": "Provide the API token"])
        }

        switch path {
        case "/api/status":
            return Self.json(status: 200, [
                "ok": true,
                "blackout": project.isBlackout,
                "frozen": project.isFrozen,
                "surfaces": project.document.surfaces.count,
                "media": project.document.media.count,
                "scenes": project.document.scenes.count
            ])
        case "/api/blackout":
            let value = query["state"]?.lowercased() ?? "toggle"
            project.setBlackout(value == "toggle" ? !project.isBlackout : ["1", "true", "on"].contains(value))
            return Self.json(status: 200, ["ok": true, "blackout": project.isBlackout])
        case "/api/clear":
            project.clearOutput()
            return Self.json(status: 200, ["ok": true, "cleared": true])
        case "/api/freeze":
            let value = query["state"]?.lowercased() ?? "toggle"
            project.isFrozen = value == "toggle" ? !project.isFrozen : ["1", "true", "on"].contains(value)
            return Self.json(status: 200, ["ok": true, "frozen": project.isFrozen])
        case "/api/next-cue":
            project.nextCue()
            return Self.json(status: 200, ["ok": true, "cueIndex": project.cueIndex])
        case "/api/previous-cue":
            project.previousCue()
            return Self.json(status: 200, ["ok": true, "cueIndex": project.cueIndex])
        default:
            break
        }

        let parts = path.split(separator: "/").map(String.init)
        if parts.count == 4, parts[0] == "api", parts[1] == "surface",
           let surfaceID = UUID(uuidString: parts[2]), parts[3] == "visible",
           let index = project.document.surfaces.firstIndex(where: { $0.id == surfaceID }) {
            let state = query["state"]?.lowercased() ?? "toggle"
            project.updateSurface(surfaceID) { surface in
                surface.isVisible = state == "toggle" ? !surface.isVisible : ["1", "true", "on"].contains(state)
            }
            return Self.json(status: 200, ["ok": true, "visible": project.document.surfaces[index].isVisible])
        }
        if parts.count == 5, parts[0] == "api", parts[1] == "surface", parts[3] == "source",
           let surfaceID = UUID(uuidString: parts[2]), let sourceID = UUID(uuidString: parts[4]),
           project.document.media.contains(where: { $0.id == sourceID }) {
            project.updateSurface(surfaceID) { $0.sourceID = sourceID; $0.isVisible = true }
            project.setBlackout(false)
            return Self.json(status: 200, ["ok": true])
        }
        if parts.count == 4, parts[0] == "api", parts[1] == "scene", parts[3] == "take",
           let sceneID = UUID(uuidString: parts[2]), project.document.scenes.contains(where: { $0.id == sceneID }) {
            project.recallScene(sceneID)
            return Self.json(status: 200, ["ok": true])
        }
        if parts.count == 4, parts[0] == "api", parts[1] == "mask",
           let maskID = UUID(uuidString: parts[2]) {
            if parts[3] == "fade" {
                let enabled = !["0", "false", "off"].contains(query["state"]?.lowercased() ?? "on")
                let duration = Double(query["duration"] ?? "0.5") ?? 0.5
                project.fadeMask(maskID, enabled: enabled, duration: duration)
                return Self.json(status: 200, ["ok": true, "enabled": enabled, "duration": duration])
            }
            guard parts[3] == "toggle" else { return Self.json(status: 404, ["ok": false, "error": "Unknown endpoint"]) }
            for surface in project.document.surfaces {
                guard let mask = surface.masks.first(where: { $0.id == maskID }) else { continue }
                project.updateSurface(surface.id) { target in
                    if let index = target.masks.firstIndex(where: { $0.id == mask.id }) {
                        target.masks[index].isEnabled.toggle()
                    }
                }
                return Self.json(status: 200, ["ok": true])
            }
            if let index = project.document.globalExclusions.firstIndex(where: { $0.id == maskID }) {
                project.document.globalExclusions[index].isEnabled.toggle()
                return Self.json(status: 200, ["ok": true])
            }
        }
        return Self.json(status: 404, ["ok": false, "error": "Unknown endpoint"])
    }

    private static func parseHeaders(_ request: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in request.components(separatedBy: "\r\n").dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            result[String(line[..<separator]).lowercased()] = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    private static func contentLength(in data: Data) -> Int? {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)),
              let headerText = String(data: data[..<separator.lowerBound], encoding: .utf8) else { return nil }
        let value = parseHeaders(headerText)["content-length"]
        guard let value, let length = Int(value), length >= 0 else { return nil }
        return length
    }

    private static func json(status: Int, _ object: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return response(status: status, bodyData: body, contentType: "application/json")
    }

    private static func response(status: Int, body: String) -> Data {
        response(status: status, bodyData: Data(body.utf8), contentType: "text/plain; charset=utf-8")
    }

    private static func response(status: Int, bodyData: Data, contentType: String) -> Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 413: reason = "Payload Too Large"
        default: reason = "Internal Server Error"
        }
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type, X-ProMap-Token\r\nAccess-Control-Max-Age: 600\r\n\r\n"
        var response = Data(header.utf8)
        response.append(bodyData)
        return response
    }

    private static func localIPv4Address() -> String? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let firstAddress = addresses else { return nil }
        defer { freeifaddrs(addresses) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = firstAddress
        while let item = pointer {
            let interface = item.pointee
            if let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
               (interface.ifa_flags & UInt32(IFF_UP)) != 0, (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let length = socklen_t(address.pointee.sa_len)
                if getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    return String(cString: host)
                }
            }
            pointer = interface.ifa_next
        }
        return nil
    }
}
