import Foundation

/// Загрузка пакета Стено/Кадр в папку проекта Server Hub
/// (`POST /portal-auth/api/external-projects/files/upload`).
public final class HubPortalClient: StenoCloudClient {
    public let destination: StenoCloudDestination = .hub

    private let session: URLSession
    private var cancelled = false
    private let projectIdOverride: String?

    /// Ответ приходит только после того, как портал дочитал всё тело.
    /// Для видео созвона это минуты, дефолтные 60 с URLSession обрывают загрузку.
    private static let uploadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60 * 60
        config.timeoutIntervalForResource = 3 * 60 * 60
        return URLSession(configuration: config)
    }()

    /// Лимит файла на стороне Hub (`MAX_FILE_BYTES` в `ext_project_files.py`).
    static let maxHubFileBytes = HubUploadFit.maxHubFileBytes

    public init(projectIdOverride: String? = nil, session: URLSession? = nil) {
        self.projectIdOverride = projectIdOverride
        self.session = session ?? Self.uploadSession
    }

    public func cancel() {
        cancelled = true
    }

    public func testConnection() async throws {
        guard StenoCloudSettings.hubEnabled else { throw StenoCloudError.destinationDisabled }
        let base = try baseURL()
        var req = URLRequest(url: base.appendingPathComponent("portal-auth/api/external-projects"))
        req.httpMethod = "GET"
        try applyAuth(to: &req)
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw StenoCloudError.network("no response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw StenoCloudError.authRequired
        }
        guard (200..<300).contains(http.statusCode) else {
            throw StenoCloudError.server(status: http.statusCode, message: "projects list")
        }
    }

    public func uploadPackage(localProjectURL: URL) async throws {
        guard StenoCloudSettings.hubEnabled else { throw StenoCloudError.destinationDisabled }
        cancelled = false

        let projectId = try resolveProjectId(in: localProjectURL)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localProjectURL.path, isDirectory: &isDir),
              isDir.boolValue
        else { throw StenoCloudError.notAPackage }

        let files = try collectUploadFiles(in: localProjectURL)
        guard !files.isEmpty else {
            throw StenoCloudError.network("нет файлов для загрузки в Hub")
        }

        StenoCloudLog.log("Hub upload → project=\(projectId) files=\(files.count) from \(localProjectURL.lastPathComponent)")

        // По одному файлу: портал читает тело целиком, пачка из видео и микрофона
        // не укладывается в лимит, а общий таймаут рвёт весь пакет.
        for file in files {
            if cancelled { throw StenoCloudError.cancelled }
            let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            StenoCloudLog.log("Hub file \(file.uploadName) \(size) bytes")
            switch HubUploadFit.plan(byteCount: size, mime: file.mime, maxBytes: Self.maxHubFileBytes) {
            case .uploadAsIs:
                try await post(file, projectId: projectId)
            case .reject:
                throw StenoCloudError.network("файл \(file.uploadName) больше 512 МБ")
            case .shrink:
                // Сервер Hub принимает до 512 МБ на файл. Длинное видео и звук
                // перекодируем, оригинал на диске не трогаем.
                let fitted: HubFittedMedia
                do {
                    fitted = try await HubMediaShrinker.fit(file.url, maxBytes: Self.maxHubFileBytes)
                } catch {
                    StenoCloudLog.log("Hub shrink fail \(file.uploadName): \(error)")
                    throw StenoCloudError.network("файл \(file.uploadName) больше 512 МБ и после перекодирования")
                }
                defer { try? FileManager.default.removeItem(at: fitted.url) }
                let fittedSize = (try? fitted.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                StenoCloudLog.log("Hub shrink \(file.uploadName) \(size) → \(fittedSize) bytes")
                guard fittedSize <= Self.maxHubFileBytes else {
                    throw StenoCloudError.network("файл \(file.uploadName) больше 512 МБ и после перекодирования")
                }
                let reduced = UploadFile(url: fitted.url, uploadName: file.uploadName, mime: fitted.mime)
                try await post(reduced, projectId: projectId)
            }
        }
        StenoCloudLog.log("Hub upload OK project=\(projectId)")
    }

    private func post(_ file: UploadFile, projectId: String) async throws {
        let boundary = "Boundary-\(UUID().uuidString)"
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("hub-upload-\(UUID().uuidString).body")
        defer { try? FileManager.default.removeItem(at: temp) }

        let headerText = "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"id\"\r\n\r\n"
            + "\(projectId)\r\n"
            + "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"files\"; filename=\"\(file.uploadName)\"\r\n"
            + "Content-Type: \(file.mime)\r\n\r\n"
        let header = Data(headerText.utf8)
        let footer = Data("\r\n--\(boundary)--\r\n".utf8)
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        let out = try FileHandle(forWritingTo: temp)
        try out.write(contentsOf: header)
        let input = try FileHandle(forReadingFrom: file.url)
        while true {
            if cancelled { throw StenoCloudError.cancelled }
            let chunk = try input.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            try out.write(contentsOf: chunk)
        }
        try input.close()
        try out.write(contentsOf: footer)
        try out.close()

        let base = try baseURL()
        var req = URLRequest(url: base.appendingPathComponent("portal-auth/api/external-projects/files/upload"))
        req.httpMethod = "POST"
        req.timeoutInterval = 60 * 60
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        try applyAuth(to: &req)

        let (respData, response) = try await uploadWithTransientRetry(req, fromFile: temp)
        guard let http = response as? HTTPURLResponse else {
            throw StenoCloudError.network("no response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw StenoCloudError.authRequired
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: respData, encoding: .utf8) ?? ""
            throw StenoCloudError.server(status: http.statusCode, message: String(msg.prefix(240)))
        }
    }

    /// Один повтор на обрыв канала (−1005 и соседние). Очередь и так ждёт минуты.
    private func uploadWithTransientRetry(_ request: URLRequest, fromFile file: URL) async throws -> (Data, URLResponse) {
        do {
            return try await session.upload(for: request, fromFile: file)
        } catch let error as URLError where Self.isTransientUpload(error) {
            if cancelled { throw StenoCloudError.cancelled }
            StenoCloudLog.log("Hub upload retry after \(error.code.rawValue)")
            try await Task.sleep(nanoseconds: 2_000_000_000)
            if cancelled { throw StenoCloudError.cancelled }
            return try await session.upload(for: request, fromFile: file)
        }
    }

    private static func isTransientUpload(_ error: URLError) -> Bool {
        switch error.code {
        case .networkConnectionLost, .timedOut, .cannotConnectToHost, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    // MARK: - Internals

    private struct UploadFile {
        var url: URL
        var uploadName: String
        var mime: String
    }

    private func resolveProjectId(in package: URL) throws -> String {
        if let projectIdOverride, !projectIdOverride.isEmpty {
            return projectIdOverride
        }
        // 1) Id, записанный в пакет пока звонок ещё шёл.
        if let id = Self.packageHubProjectId(package) {
            return id
        }
        // 2) Живой контекст, если выгрузка успела до конца созвона.
        if let ctx = AutoFocusCallContext.load(), let id = ctx.resolvedHubProjectId, !id.isEmpty {
            return id
        }
        if StenoCloudSettings.hubOnlyWithAutoFocusProject {
            throw StenoCloudError.hubProjectMissing
        }
        // 3) Ручной ID — работа без AutoFocus.
        let manual = StenoCloudSettings.hubManualProjectId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty {
            return manual
        }
        throw StenoCloudError.hubProjectMissing
    }

    private static func packageHubProjectId(_ package: URL) -> String? {
        let url = package.appendingPathComponent("steno.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["hubProjectId"] as? String
        else { return nil }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    private func baseURL() throws -> URL {
        let raw = StenoCloudSettings.hubBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), !raw.isEmpty else {
            throw StenoCloudError.network("Hub URL не задан")
        }
        return url
    }

    private func applyAuth(to request: inout URLRequest) throws {
        let cookie = StenoCloudSettings.hubSessionCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            return
        }
        // Fallback: cookies из общей jar для домена Hub.
        if let host = request.url?.host {
            let cookies = HTTPCookieStorage.shared.cookies ?? []
            let matched = cookies.filter { ($0.domain as NSString).contains(host) || host.contains($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
            if !matched.isEmpty {
                let header = matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                request.setValue(header, forHTTPHeaderField: "Cookie")
                return
            }
        }
        throw StenoCloudError.authRequired
    }

    /// Видео + текстовые артефакты Стено; имя с префиксом пакета.
    private func collectUploadFiles(in root: URL) throws -> [UploadFile] {
        let fm = FileManager.default
        let prefix = root.lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
        var out: [UploadFile] = []

        let preferred = [
            "recording",
            "recording.mp4",
            "recording.mov",
            "steno.json",
            "meta.json",
            "project.json",
            "digest.md",
            "transcript.md",
            "notes.md",
        ]
        for name in preferred {
            let url = root.appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                out.append(UploadFile(url: url, uploadName: "\(prefix)-\(name)", mime: mime(for: url)))
            }
        }

        // recording/ может быть каталогом с дорожками
        let recordingDir = root.appendingPathComponent("recording", isDirectory: true)
        if fm.fileExists(atPath: recordingDir.path) {
            if let enumr = fm.enumerator(at: recordingDir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
                while let item = enumr.nextObject() as? URL {
                    let vals = try item.resourceValues(forKeys: [.isDirectoryKey])
                    if vals.isDirectory == true { continue }
                    let ext = item.pathExtension.lowercased()
                    guard ["mp4", "mov", "m4a", "wav", "webm", "mkv"].contains(ext) else { continue }
                    let rel = item.lastPathComponent
                    out.append(UploadFile(url: item, uploadName: "\(prefix)-\(rel)", mime: mime(for: item)))
                }
            }
        }

        // Dedup by uploadName
        var seen = Set<String>()
        return out.filter { seen.insert($0.uploadName).inserted }
    }

    private func mime(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "json": return "application/json"
        case "md": return "text/markdown"
        default: return "application/octet-stream"
        }
    }
}
