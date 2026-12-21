import Network
import XCTest
@testable import AlphaNote

/// Le vrai serveur, sur de vraies connexions TCP — mais sur 127.0.0.1 seulement,
/// sans annonce Bonjour, sans trousseau et sans base : ce test vérifie la couche
/// réseau (lecture HTTP, bornes, fermeture des connexions) que les autres tests
/// contournent en appelant le routeur directement.
final class LANSyncServerTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var pairing: LANPairing!
    private var store: LANFakeNoteStore!
    private var server: LANSyncServer!
    private var port: UInt16 = 0
    private let session = URLSession(configuration: .ephemeral)

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "LANSyncServerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        pairing = LANPairing(defaults: defaults, keyStore: LANMemoryKeyStore())
        store = LANFakeNoteStore()
        server = LANSyncServer(pairing: pairing, store: store, serverName: "Mac de test")
    }

    override func tearDown() {
        server.stop()
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func startServer() {
        let ready = expectation(description: "écoute prête")
        server.onReady = { [weak self] port in
            self?.port = port
            ready.fulfill()
        }
        server.start(advertise: false, loopbackOnly: true)
        wait(for: [ready], timeout: 5)
        XCTAssertNotEqual(port, 0)
    }

    /// Une requête HTTP réelle vers le serveur (statut 0 : pas de réponse).
    private func send(_ request: LANRequest) -> LANResponse {
        var urlRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(request.path)")!)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = 5
        if request.method != "GET" { urlRequest.httpBody = request.body }
        for (name, value) in request.headers where name != "content-length" {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        let done = DispatchSemaphore(value: 0)
        var result = LANResponse(status: 0, body: Data())
        session.dataTask(with: urlRequest) { data, response, _ in
            if let http = response as? HTTPURLResponse {
                result = LANResponse(status: http.statusCode, body: data ?? Data(),
                                     contentType: http.value(forHTTPHeaderField: "Content-Type") ?? "")
            }
            done.signal()
        }.resume()
        done.wait()
        return result
    }

    private func note(_ uuid: String, content: String, updatedAt: String = "2026-12-01T10:00:00.000Z") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "uuid": uuid, "content": content, "keyword": "", "title": "", "position": 0,
            "isPinned": false, "archived": false, "isDeleted": false,
            "createdAt": "2026-12-01T10:00:00.000Z", "updatedAt": updatedAt,
            "lastModifiedByDeviceId": "phone-1"
        ])
    }

    /// Garde-fou : l'écoute de production reste limitée au lien local.
    func testListenerOnlyAcceptsTheLocalLink() {
        let parameters = LANSyncServer.parameters()
        XCTAssertTrue(parameters.acceptLocalOnly)
        XCTAssertEqual(parameters.prohibitedInterfaceTypes, [.cellular])
        XCTAssertNil(parameters.requiredLocalEndpoint)
        XCTAssertFalse(parameters.includePeerToPeer)
        XCTAssertNotNil(LANSyncServer.parameters(loopbackOnly: true).requiredLocalEndpoint)
    }

    func testPairSyncAndRefusalsOverRealConnections() throws {
        startServer()

        // Rien à lire sans session ; l'ancien protocole ne répond plus.
        XCTAssertEqual(send(LANRequest(method: "GET", path: "/v2/info", headers: [:], body: Data())).status, 200)
        XCTAssertEqual(send(LANRequest(method: "GET", path: "/v1/notes", headers: ["authorization": "Bearer abc"], body: Data())).status, 410)
        XCTAssertEqual(send(LANRequest(method: "GET", path: "/notes", headers: [:], body: Data())).status, 404)

        // Appairage, session, envoi et lecture d'une note.
        var phone = LANTestPhone()
        let code = pairing.beginPairing()
        XCTAssertEqual(try phone.pair(code: code, with: send), 200)
        var session = try phone.openSession(with: send)

        let big = String(repeating: "é", count: 200_000) // 400 ko : plusieurs lectures côté serveur
        let put = try LANTestPhone.call(&session, "PUT", "/notes/note-1", body: try note("note-1", content: big), with: send)
        XCTAssertEqual(put.status, 200)
        XCTAssertEqual(store.notes["note-1"]?.content, big)

        let list = try LANTestPhone.call(&session, "GET", "/notes", with: send)
        XCTAssertEqual(list.status, 200)
        XCTAssertEqual(try LANSyncRouter.decoder.decode([CloudNoteDTO].self, from: list.body).map(\.uuid), ["note-1"])

        // Rejeu de la dernière requête : refusé.
        let replay = try LANTestPhone.sealedRequest(session, counter: session.counter, method: "GET", path: "/notes")
        XCTAssertEqual(send(replay).status, 401)

        // Corps trop gros hors requête chiffrée : refusé à la lecture des en-têtes.
        let oversized = LANTestPhone.post("/v2/pair", Data(repeating: 0x20, count: LANHTTP.maxPlainBodyBytes + 1))
        XCTAssertEqual(send(oversized).status, 413)
    }

    /// Notes reçues du téléphone : la fenêtre du Mac et les rappels se
    /// rechargent (`.alphaNoteDidSync`), une seule fois pour une rafale, et
    /// pas pour une note dont le Mac avait déjà la version la plus récente.
    func testReceivedNotesReloadTheWindowOncePerBurst() throws {
        startServer()
        var phone = LANTestPhone()
        XCTAssertEqual(try phone.pair(code: pairing.beginPairing(), with: send), 200)
        var session = try phone.openSession(with: send)

        var reloads = 0
        let observer = NotificationCenter.default.addObserver(forName: .alphaNoteDidSync, object: server, queue: .main) { _ in
            reloads += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(1.5)) }

        for uuid in ["note-1", "note-2"] {
            XCTAssertEqual(try LANTestPhone.call(&session, "PUT", "/notes/\(uuid)", body: try note(uuid, content: "lait"), with: send).status, 200)
        }
        settle()
        XCTAssertEqual(reloads, 1)

        // Le Mac a une version plus récente : sa base ne change pas.
        store.notes["note-3"] = try LANSyncRouter.decoder.decode(
            CloudNoteDTO.self, from: try note("note-3", content: "version Mac", updatedAt: "2026-12-01T11:00:00.000Z"))
        XCTAssertEqual(try LANTestPhone.call(&session, "PUT", "/notes/note-3", body: try note("note-3", content: "version téléphone"), with: send).status, 200)
        XCTAssertEqual(store.notes["note-3"]?.content, "version Mac")
        settle()
        XCTAssertEqual(reloads, 1)
    }

    /// w1-s6 : pendant une longue rafale (première passe de milliers de
    /// notes), la fenêtre se recharge quand même au moins toutes les
    /// `notesChangedMaxDelay` secondes, au lieu d'attendre la fin de la passe.
    func testALongBurstStillReloadsTheWindow() throws {
        server.notesChangedDelay = 0.5
        server.notesChangedMaxDelay = 1
        startServer()
        var phone = LANTestPhone()
        XCTAssertEqual(try phone.pair(code: pairing.beginPairing(), with: send), 200)
        var session = try phone.openSession(with: send)

        var reloads = 0
        let observer = NotificationCenter.default.addObserver(forName: .alphaNoteDidSync, object: server, queue: .main) { _ in
            reloads += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Une note toutes les 0,2 s pendant 3 s : le délai de 0,5 s n'expire jamais.
        let start = Date()
        var index = 0
        while Date().timeIntervalSince(start) < 3 {
            index += 1
            XCTAssertEqual(try LANTestPhone.call(&session, "PUT", "/notes/note-\(index)", body: try note("note-\(index)", content: "lait"), with: send).status, 200)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertGreaterThanOrEqual(reloads, 2, "rechargée pendant la rafale")
    }

    /// lan-sync-8 : une écoute qui échoue (ici, port déjà pris) n'est plus
    /// gardée en silence : l'état le dit, et un nouvel essai a lieu ; il
    /// aboutit dès que le port est libre.
    func testAFailedListenerIsReportedAndRetried() throws {
        startServer()
        let taken = try XCTUnwrap(NWEndpoint.Port(rawValue: port))
        let second = LANSyncServer(pairing: LANPairing(defaults: defaults, keyStore: LANMemoryKeyStore()), store: LANFakeNoteStore(), serverName: "Second")
        defer { second.stop() }
        second.retryDelay = 0.3
        let failed = expectation(description: "échec dit")
        let ready = expectation(description: "prêt après un nouvel essai")
        var sawFailure = false
        second.onStatusChange = { status in
            if case .failed = status, !sawFailure { sawFailure = true; failed.fulfill() }
            if case .ready = status, sawFailure { ready.fulfill() }
        }
        second.start(advertise: false, loopbackOnly: true, port: taken)
        wait(for: [failed], timeout: 5)
        if case .failed = second.status {} else { XCTFail("état : \(second.status)") }
        XCTAssertFalse(second.isRunning)
        XCTAssertNotNil(LANSyncSettingsSection.serverStatusLine(second.status))

        server.stop()
        wait(for: [ready], timeout: 5)
        XCTAssertTrue(second.isRunning)
        XCTAssertNil(LANSyncSettingsSection.serverStatusLine(.stopped))
    }

    /// Un gros corps n'est lu que pour une session ouverte : sans session, le
    /// serveur répond sur les en-têtes, sans attendre ni garder le corps.
    func testLargeBodyIsOnlyReadForAnOpenSession() throws {
        startServer()
        let unknown = String(repeating: "0", count: 32)
        let head = "POST /v2/call/\(unknown)/1 HTTP/1.1\r\nContent-Length: \(LANHTTP.maxSealedBodyBytes)\r\n\r\n"
        XCTAssertEqual(try rawExchange(head), 401)
        let tooBig = "POST /v2/call/\(unknown)/1 HTTP/1.1\r\nContent-Length: \(LANHTTP.maxSealedBodyBytes + 1)\r\n\r\n"
        XCTAssertEqual(try rawExchange(tooBig), 413)
        // Petit corps vers une session inconnue : lu, puis refusé comme avant.
        let small = "POST /v2/call/\(unknown)/1 HTTP/1.1\r\nContent-Length: 4\r\n\r\nabcd"
        XCTAssertEqual(try rawExchange(small), 401)
    }

    /// Envoie des octets bruts (en-têtes seuls, corps jamais envoyé) et rend le statut de la réponse.
    private func rawExchange(_ text: String) throws -> Int {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        let answered = expectation(description: "réponse")
        var received = Data()
        func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                if let data { received.append(data) }
                if isComplete || error != nil || received.count >= 12 { answered.fulfill() } else { read() }
            }
        }
        connection.stateUpdateHandler = { state in
            guard case .ready = state else { return }
            connection.send(content: Data(text.utf8), completion: .idempotent)
            read()
        }
        connection.start(queue: .global())
        wait(for: [answered], timeout: 5)
        let line = String(decoding: received.prefix(12), as: UTF8.self)
        return Int(line.split(separator: " ").dropFirst().first ?? "") ?? 0
    }

    /// Des connexions ouvertes qui n'envoient rien ne bloquent pas le serveur :
    /// leur nombre est borné, et la plus ancienne cède la place.
    func testIdleConnectionsDoNotBlockTheServer() throws {
        startServer()
        var idle: [NWConnection] = []
        defer { idle.forEach { $0.cancel() } }
        for _ in 0..<(LANSyncServer.maxConnections + 4) {
            let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let ready = expectation(description: "connexion ouverte")
            connection.stateUpdateHandler = { state in
                if case .ready = state { ready.fulfill() }
            }
            connection.start(queue: .global())
            wait(for: [ready], timeout: 5)
            connection.stateUpdateHandler = nil
            idle.append(connection)
        }
        XCTAssertEqual(send(LANRequest(method: "GET", path: "/v2/info", headers: [:], body: Data())).status, 200)
        XCTAssertLessThanOrEqual(server.openConnectionCount, LANSyncServer.maxConnections)
    }

    /// Interopérabilité réelle avec le client Android (scripts/interop-lan.sh) :
    /// ce test ne fait rien sans la variable ALPHANOTE_LAN_INTEROP_DIR. Avec
    /// elle, il sert le vrai serveur sur 127.0.0.1, écrit le port et le code
    /// d'appairage dans `<dossier>/server.txt`, attend que le client Kotlin
    /// (OkHttp, vrai code de l'app) ait appairé et synchronisé, puis vérifie
    /// ce que le Mac a reçu.
    func testLiveInteropWithTheAndroidClientWhenAsked() throws {
        guard let folder = ProcessInfo.processInfo.environment["ALPHANOTE_LAN_INTEROP_DIR"] else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        startServer()
        store.notes["mac-1"] = try LANSyncRouter.decoder.decode(CloudNoteDTO.self, from: note("mac-1", content: "note du Mac ☕"))
        let code = pairing.beginPairing()
        try Data("\(port) \(code)\n".utf8).write(to: directory.appendingPathComponent("server.txt"), options: .atomic)

        let done = directory.appendingPathComponent("client-done")
        let deadline = Date().addingTimeInterval(300)
        while !FileManager.default.fileExists(atPath: done.path), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: done.path), "le client Android n'a pas terminé")

        XCTAssertEqual(pairing.pairedDevices.map(\.name), ["Client JVM"])
        XCTAssertEqual(store.notes["phone-1"]?.content, "note du téléphone ✓")
        XCTAssertEqual(store.notes["mac-1"]?.content, "note du Mac ☕")
        XCTAssertNil(pairing.activeCode, "code consommé")
    }

    func testStalledConnectionIsClosedAfterTheDeadline() throws {
        server.connectionDeadline = 0.3
        startServer()
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        let closed = expectation(description: "fermée par le serveur")
        connection.stateUpdateHandler = { state in
            guard case .ready = state else { return }
            // Une requête qui ne finit jamais.
            connection.send(content: Data("POST /v2/pair HTTP/1.1\r\nContent-Length: 100\r\n\r\nabc".utf8), completion: .idempotent)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, isComplete, error in
                if (data?.isEmpty ?? true) && (isComplete || error != nil) { closed.fulfill() }
            }
        }
        connection.start(queue: .global())
        wait(for: [closed], timeout: 5)
    }
}
