import SwiftUI
import AppKit

// MARK: - Appcast

/// Une entrée de l'appcast décrivant la dernière version disponible.
/// Même forme que le feed d'AlphaSUB/AlphaDCP, pour rester cohérent.
struct UpdateInfo: Decodable, Equatable {
    let version: String
    let build: String?
    let notes: String?
    let url: String
    let minimumSystemVersion: String?
}

// MARK: - Progress downloader

/// Téléchargement en une fois, écrit sur disque (pas tout en RAM) et rapporte
/// une fraction 0...1 au fur et à mesure des octets reçus.
private final class ProgressDownloader: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double) -> Void
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var session: URLSession!

    init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    func download(_ request: URLRequest) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let response = downloadTask.response ?? URLResponse()
        let stable = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlphaNoteUpdate-\(UUID().uuidString).zip")
        do {
            try? FileManager.default.removeItem(at: stable)
            try FileManager.default.moveItem(at: location, to: stable)
            continuation?.resume(returning: (stable, response))
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        continuation?.resume(throwing: error)
        continuation = nil
        session.finishTasksAndInvalidate()
    }
}

// MARK: - Update manager

@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateInfo)
        case downloading(Double)
        case installing
        /// Installation à la main : la page de la version est ouverte dans le
        /// navigateur, et la raison est affichée (app en cours non signée
        /// Developer ID, ou impossible à remplacer là où elle tourne).
        case manualInstall(URL, reason: String)
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var showingSheet = false
    @Published var feedConfigurationError: String?

    private var didAutoCheck = false

    /// Identité Developer ID de l'app en cours, que toute mise à jour doit
    /// reproduire. Nil pour un build signé ad hoc ou lancé par `swift run` :
    /// il ne peut rien vérifier, donc n'installe rien lui-même et ouvre la
    /// page de la version. (Les 0.6.2 et antérieures, ad hoc elles aussi,
    /// n'ont pas ce code : leur ancien updater installe sans vérifier.)
    private lazy var runningIdentity: UpdateSigningIdentity? = UpdateSignature.runningIdentity()

    static let notDeveloperIDReason = "Cette copie d'AlphaNote n'est pas signée Developer ID : elle ne peut pas vérifier une mise à jour ni l'installer elle-même. Téléchargez le zip sur la page de la version, puis remplacez AlphaNote dans le dossier Applications ; les versions signées Developer ID se mettent ensuite à jour seules, après vérification de leur signature."

    /// Pourquoi la mise à jour doit s'installer à la main, ou nil si l'app
    /// peut se remplacer et se relancer elle-même.
    var manualInstallReason: String? {
        if runningIdentity == nil { return Self.notDeveloperIDReason }
        return UpdateInstallLocation.problem(bundlePath: Bundle.main.bundlePath)?.message
    }

    /// La mise à jour peut-elle s'installer et relancer l'app d'elle-même ?
    var installsInPlace: Bool { manualInstallReason == nil }

    private func openReleasePage(for url: URL, reason: String) {
        let page = UpdateSource.releasePage(for: url)
        NSWorkspace.shared.open(page)
        phase = .manualInstall(page, reason: reason)
    }

    private init() {
        refreshFeedConfiguration()
    }

    var currentVersion: String { AppVersion.current }

    private var appcastURLString: String {
        (UserDefaults.standard.string(forKey: AISettingsKeys.updateAppcastURL) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func refreshFeedConfiguration() {
        if appcastURLString.isEmpty {
            feedConfigurationError = "Aucun canal de mise à jour configuré. Renseignez une Appcast URL."
        } else {
            feedConfigurationError = nil
        }
    }

    // MARK: Check

    /// Vérification silencieuse au lancement : ne fait rien si aucun canal n'est
    /// configuré, et ne montre l'interface que si une mise à jour existe.
    func checkOnLaunch() {
        guard !didAutoCheck else { return }
        didAutoCheck = true
        guard !appcastURLString.isEmpty else { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool) {
        refreshFeedConfiguration()
        guard !appcastURLString.isEmpty, let url = URL(string: appcastURLString) else {
            if userInitiated {
                phase = .failed(feedConfigurationError ?? "Appcast URL invalide.")
                showingSheet = true
            }
            return
        }

        phase = .checking
        if userInitiated { showingSheet = true }

        Task {
            do {
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    phase = .failed("Vérification impossible : le canal répond HTTP \(http.statusCode).")
                    return
                }
                // Une page de connexion (dépôt privé, Gitea) au lieu du JSON.
                if String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
                    phase = .failed("Vérification impossible : le canal renvoie une page web (connexion requise ?), pas un appcast.")
                    return
                }
                guard let info = try? JSONDecoder().decode(UpdateInfo.self, from: data) else {
                    phase = .failed("Vérification impossible : l'appcast est illisible.")
                    return
                }

                let candidate = (info.build?.isEmpty == false ? info.build! : info.version)
                if VersionComparator.isNewer(candidate, than: currentVersion) {
                    phase = .available(info)
                    showingSheet = true
                } else {
                    phase = .upToDate
                }
            } catch {
                phase = .failed("Vérification impossible : \(error.localizedDescription)")
            }
        }
    }

    // MARK: Download + install

    /// Télécharge, vérifie la signature, remplace l'app et relance. Seules les
    /// releases de github.com/cobaltfilms/AlphaNote sont acceptées, et seul un
    /// paquet signé Developer ID par la même équipe, sous le même identifiant,
    /// et notarisé, est installé (UpdateSignature), s'il est plus récent que
    /// l'app en cours (UpdateVersionGate).
    func downloadAndInstall(_ info: UpdateInfo) {
        guard let url = URL(string: info.url), UpdateSource.isAllowedDownload(url) else {
            phase = .failed("Adresse de mise à jour refusée : AlphaNote ne s'installe que depuis les versions publiées sur github.com/cobaltfilms/AlphaNote.")
            return
        }
        if let reason = manualInstallReason {
            openReleasePage(for: url, reason: reason)
            return
        }
        guard let identity = runningIdentity else { return }  // couvert par manualInstallReason
        phase = .downloading(0)

        Task {
            do {
                let zipURL = try await download(from: url)
                phase = .installing
                let unzipped = Result { try unzipApp(at: zipURL) }
                try? FileManager.default.removeItem(at: zipURL)
                let appURL = try unzipped.get()
                do {
                    try UpdateSignature.verify(bundleAt: appURL, expected: identity)
                    // Signé par nous ne suffit pas : pas de retour à une version antérieure.
                    try UpdateVersionGate.check(bundleVersion: UpdateVersionGate.version(ofBundleAt: appURL),
                                                runningVersion: currentVersion)
                } catch {
                    try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent())
                    throw error
                }
                // Dernier contrôle avant de quitter : si l'app ne peut plus être
                // remplacée là où elle est, on ne quitte pas.
                if let problem = UpdateInstallLocation.problem(bundlePath: Bundle.main.bundlePath) {
                    try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent())
                    openReleasePage(for: url, reason: problem.message)
                    return
                }
                try relaunch(replacingWith: appURL, requirement: UpdateSignature.requirementText(for: identity))
            } catch {
                phase = .failed("Échec de la mise à jour : \(error.localizedDescription)")
            }
        }
    }

    private func download(from url: URL) async throws -> URL {
        let downloader = ProgressDownloader { [weak self] fraction in
            Task { @MainActor in
                guard let self else { return }
                if case .downloading = self.phase {
                    self.phase = .downloading(fraction)
                }
            }
        }
        let (dest, response) = try await downloader.download(URLRequest(url: url))

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            try? FileManager.default.removeItem(at: dest)
            throw UpdateError.message("Le serveur a répondu HTTP \(http.statusCode). La version a peut-être été retirée.")
        }

        var head = Data()
        if let handle = try? FileHandle(forReadingFrom: dest) {
            head = (try? handle.read(upToCount: 200)) ?? Data()
            try? handle.close()
        }
        guard head.prefix(2) == Data([0x50, 0x4B]) else {
            try? FileManager.default.removeItem(at: dest)
            throw UpdateError.message("Le téléchargement n'est pas un paquet valide (pas de zip).")
        }
        return dest
    }

    private func unzipApp(at zipURL: URL) throws -> URL {
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlphaNoteUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", zipURL.path, outDir.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw UpdateError.message("Impossible de décompresser la mise à jour.")
        }

        let fm = FileManager.default
        var urls = (try? fm.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "app" } ?? []
        for sub in (try? fm.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)) ?? []
        where (try? sub.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            urls += (try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil))?
                .filter { $0.pathExtension == "app" } ?? []
        }

        let candidates = urls.map {
            UpdateBundleSelector.Candidate(
                name: $0.lastPathComponent,
                bundleIdentifier: Bundle(url: $0)?.bundleIdentifier
            )
        }
        let expectedName = Bundle.main.bundleURL.lastPathComponent

        switch UpdateBundleSelector.select(from: candidates,
                                           expectedName: expectedName,
                                           runningIdentifier: Bundle.main.bundleIdentifier) {
        case .success(let index):
            return urls[index]
        case .failure(.noBundleFound):
            throw UpdateError.message("La mise à jour ne contenait pas \(expectedName).")
        case .failure(.identityMismatch), .failure(.unknownRunningIdentity):
            throw UpdateError.message("La mise à jour téléchargée concerne une autre application ; elle n'a pas été installée.")
        }
    }

    /// Script détaché qui attend la fin de ce processus, remplace le bundle,
    /// revérifie la copie installée et relance. Texte constant : les chemins et
    /// l'exigence de signature arrivent en arguments, jamais dans le code bash.
    /// Quoi qu'il arrive, une app est relancée : la nouvelle si tout passe,
    /// sinon celle qui était installée. La quarantaine éventuelle n'est pas
    /// retirée : le paquet est signé Developer ID et notarisé, Gatekeeper le
    /// laisse ouvrir.
    nonisolated static let helperScript = #"""
    #!/bin/bash
    # Arguments : <pid> <app installée> <nouvelle app vérifiée> <journal> <exigence de signature> [commande d'ouverture]
    set -u
    pid="$1"; dest="$2"; new="$3"; log="$4"; requirement="$5"; opener="${6:-/usr/bin/open}"
    # Journal inaccessible : on continue sans lui plutôt que de ne rien relancer.
    if ! : >>"$log" 2>/dev/null; then log=/dev/null; fi
    exec >>"$log" 2>&1
    relaunch_installed() {
        echo "$1: relaunching the installed version"
        "$opener" "$dest"
        exit 1
    }
    case "$pid" in ''|*[!0-9]*) relaunch_installed "invalid pid" ;; esac
    echo "$(date): update helper started, waiting for PID $pid"
    waited=0
    while kill -0 "$pid" 2>/dev/null; do
        sleep 0.5
        waited=$((waited + 1))
        if [ "$waited" -ge 60 ]; then kill -9 "$pid" 2>/dev/null; sleep 1; break; fi
    done
    sleep 1
    old="$dest.old"
    rm -rf -- "$old"
    mv -- "$dest" "$old" || relaunch_installed "could not move the installed bundle aside"
    restore() {
        echo "$1: restoring the previous version"
        rm -rf -- "$dest"
        if mv -- "$old" "$dest"; then "$opener" "$dest"; else echo "could not restore"; "$opener" "$old"; fi
        exit 1
    }
    /usr/bin/ditto "$new" "$dest" || restore "copy failed"
    # Même exigence que la vérification faite par l'app, sur la copie installée.
    /usr/bin/codesign --verify --strict --deep -R "=$requirement" "$dest" || restore "signature check failed"
    "$opener" "$dest" || restore "relaunch failed"
    rm -rf -- "$old" "$new"
    rm -f -- "$0"
    """#

    /// Remplace le bundle en cours par `newApp` (déjà vérifié) et relance.
    private func relaunch(replacingWith newApp: URL, requirement: String) throws {
        let dest = Bundle.main.bundleURL
        let pid = ProcessInfo.processInfo.processIdentifier
        // Dossier temporaire de l'utilisateur ($TMPDIR, 0700), noms aléatoires.
        let temporary = FileManager.default.temporaryDirectory
        let token = UUID().uuidString
        let log = temporary.appendingPathComponent("alphanote-update-\(token).log")
        let scriptURL = temporary.appendingPathComponent("alphanote-update-\(token).sh")

        guard FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              FileManager.default.createFile(atPath: scriptURL.path, contents: Data(Self.helperScript.utf8),
                                             attributes: [.posixPermissions: 0o700]) else {
            throw UpdateError.message("Impossible de préparer l'installation.")
        }

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
        // Sous-shell en arrière-plan : le script survit à la fin d'AlphaNote.
        launcher.arguments = [
            "-c", #"(/bin/bash "$0" "$@" </dev/null >/dev/null 2>&1 &)"#,
            scriptURL.path, String(pid), dest.path, newApp.path, log.path, requirement, "/usr/bin/open"
        ]
        try launcher.run()

        Thread.sleep(forTimeInterval: 0.5)
        exit(0)
    }

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }
}
