import CryptoKit
import XCTest
@testable import AlphaNote

/// Magasin de notes en mémoire : remplace la base GRDB pour tester le routage seul.
final class LANFakeNoteStore: LANNoteStore {
    var notes: [String: CloudNoteDTO] = [:]
    /// La base refuse d'écrire (disque plein, base verrouillée).
    var failsToStore = false

    func allNotes() -> [CloudNoteDTO] { notes.values.sorted { $0.uuid < $1.uuid } }

    func merge(incoming: CloudNoteDTO, now: Date) -> CloudNoteDTO? {
        mergeReportingWrite(incoming: incoming, now: now)?.stored
    }

    /// Comme la base : écrite seulement si la version reçue l'emporte et diffère.
    func mergeReportingWrite(incoming: CloudNoteDTO, now: Date) -> LANMergeOutcome? {
        if failsToStore { return nil }
        guard var local = notes[incoming.uuid] else {
            let stored = NoteShelves.mergedVersion(local: nil, incoming: incoming)
            notes[incoming.uuid] = stored
            return LANMergeOutcome(stored: stored, written: true)
        }
        // Comme une ligne de la base : son étagère est toujours connue.
        if local.shelf == nil { local.shelf = .never }
        // Texte par la règle de toujours, étagère à part (comme `Note.mergeFromSync`).
        let winner = NoteShelves.mergedVersion(local: local, incoming: incoming)
        notes[incoming.uuid] = winner
        return LANMergeOutcome(stored: winner, written: winner != local)
    }
}

/// Le téléphone, réécrit pour les tests à partir des primitives de `LANCrypto` :
/// ce que fait `sync/LanSync.kt` côté Android.
struct LANTestPhone {
    var deviceId = "android-0b6e1d3c-1111-4222-8333-444455556666"
    var deviceName = "Pixel"
    var pairKey: Data?

    struct Session {
        let id: Data
        let keys: LANSessionKeys
        var counter: UInt64 = 0
    }

    static func json(_ response: LANResponse) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]) ?? [:]
    }

    static func post(_ path: String, _ body: Data) -> LANRequest {
        LANRequest(method: "POST", path: path, headers: ["content-length": String(body.count)], body: body)
    }

    // MARK: Appairage

    func pairBody(code: String, key: P256.KeyAgreement.PrivateKey, nonce: Data) -> [String: Any] {
        let clientKey = key.publicKey.x963Representation
        let transcript = LANCrypto.pairTranscript(deviceId: deviceId, deviceName: deviceName, clientKey: clientKey, clientNonce: nonce)
        let tagKey = LANCrypto.pairRequestTagKey(codeKey: LANCrypto.codeKey(code: code))
        return [
            "v": 2, "deviceId": deviceId, "deviceName": deviceName,
            "clientKey": clientKey.base64EncodedString(), "clientNonce": nonce.base64EncodedString(),
            "tag": LANCrypto.hmac(key: tagKey, transcript).base64EncodedString()
        ]
    }

    /// Envoie la demande d'appairage et vérifie la réponse du Mac. Rend le statut HTTP.
    @discardableResult
    mutating func pair(code: String, with handle: (LANRequest) -> LANResponse) throws -> Int {
        let key = P256.KeyAgreement.PrivateKey()
        let nonce = LANCrypto.randomBytes(16)
        let body = pairBody(code: code, key: key, nonce: nonce)
        let response = handle(Self.post("/v2/pair", try JSONSerialization.data(withJSONObject: body)))
        guard response.status == 200 else { return response.status }

        let object = Self.json(response)
        let serverKey = try XCTUnwrap(Data(base64Encoded: object["serverKey"] as? String ?? ""))
        let serverNonce = try XCTUnwrap(Data(base64Encoded: object["serverNonce"] as? String ?? ""))
        let tag = try XCTUnwrap(Data(base64Encoded: object["tag"] as? String ?? ""))
        let transcript = LANCrypto.pairTranscript(deviceId: deviceId, deviceName: deviceName,
                                                  clientKey: key.publicKey.x963Representation, clientNonce: nonce)
        let accept = LANCrypto.pairAcceptTranscript(request: transcript, serverKey: serverKey, serverNonce: serverNonce,
                                                    serverId: object["serverId"] as? String ?? "", serverName: object["serverName"] as? String ?? "")
        let secret = try LANCrypto.sharedSecret(key, peerPublicKey: serverKey)
        let derived = LANCrypto.pairKeys(sharedSecret: secret, codeKey: LANCrypto.codeKey(code: code), acceptTranscript: accept)
        XCTAssertTrue(LANCrypto.isValid(tag: tag, key: derived.confirmKey, accept), "le Mac doit prouver qu'il connaît le code")
        pairKey = derived.pairKey
        return 200
    }

    // MARK: Session

    func sessionBody(key: P256.KeyAgreement.PrivateKey, nonce: Data, pairKey: Data) -> [String: Any] {
        let clientKey = key.publicKey.x963Representation
        let hello = LANCrypto.sessionTranscript(deviceId: deviceId, clientKey: clientKey, clientNonce: nonce)
        return [
            "v": 2, "deviceId": deviceId,
            "clientKey": clientKey.base64EncodedString(), "clientNonce": nonce.base64EncodedString(),
            "tag": LANCrypto.hmac(key: LANCrypto.sessionHelloTagKey(pairKey: pairKey), hello).base64EncodedString()
        ]
    }

    func openSession(with handle: (LANRequest) -> LANResponse) throws -> Session {
        let pairKey = try XCTUnwrap(self.pairKey)
        let key = P256.KeyAgreement.PrivateKey()
        let nonce = LANCrypto.randomBytes(16)
        let response = handle(Self.post("/v2/session", try JSONSerialization.data(withJSONObject: sessionBody(key: key, nonce: nonce, pairKey: pairKey))))
        XCTAssertEqual(response.status, 200)
        let object = Self.json(response)
        let serverKey = try XCTUnwrap(Data(base64Encoded: object["serverKey"] as? String ?? ""))
        let sessionId = try XCTUnwrap(LANCrypto.data(hex: object["sessionId"] as? String ?? ""))
        let tag = try XCTUnwrap(Data(base64Encoded: object["tag"] as? String ?? ""))
        let hello = LANCrypto.sessionTranscript(deviceId: deviceId, clientKey: key.publicKey.x963Representation, clientNonce: nonce)
        let accept = LANCrypto.sessionAcceptTranscript(hello: hello, serverKey: serverKey, sessionId: sessionId)
        let keys = LANCrypto.sessionKeys(sharedSecret: try LANCrypto.sharedSecret(key, peerPublicKey: serverKey), pairKey: pairKey, acceptTranscript: accept)
        XCTAssertTrue(LANCrypto.isValid(tag: tag, key: keys.confirm, accept), "le Mac doit prouver qu'il connaît la clé d'appairage")
        return Session(id: sessionId, keys: keys)
    }

    // MARK: Requêtes chiffrées

    static func sealedRequest(_ session: Session, counter: UInt64, method: String, path: String, body: Data = Data()) throws -> LANRequest {
        let sealed = try LANCrypto.seal(LANCrypto.encodeRequest(method: method, path: path, body: body),
                                        key: session.keys.clientToServer, counter: counter,
                                        aad: LANCrypto.requestAAD(sessionId: session.id, counter: counter))
        return post("/v2/call/\(LANCrypto.hex(session.id))/\(counter)", sealed)
    }

    static func openResponse(_ response: LANResponse, session: Session, counter: UInt64) throws -> (status: Int, body: Data) {
        let plain = try LANCrypto.open(response.body, key: session.keys.serverToClient, counter: counter,
                                       aad: LANCrypto.responseAAD(sessionId: session.id, counter: counter))
        return try XCTUnwrap(LANCrypto.decodeResponse(plain))
    }

    /// Une requête, avec le compteur suivant de la session.
    static func call(_ session: inout Session, _ method: String, _ path: String, body: Data = Data(),
                     with handle: (LANRequest) -> LANResponse) throws -> (status: Int, body: Data) {
        session.counter += 1
        let response = handle(try sealedRequest(session, counter: session.counter, method: method, path: path, body: body))
        XCTAssertEqual(response.status, 200)
        return try openResponse(response, session: session, counter: session.counter)
    }
}

final class LANSyncTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var keyStore: LANMemoryKeyStore!
    private var pairing: LANPairing!
    private var sessions: LANSessionStore!
    private var store: LANFakeNoteStore!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        suiteName = "LANSyncTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        keyStore = LANMemoryKeyStore()
        pairing = LANPairing(defaults: defaults, keyStore: keyStore)
        sessions = LANSessionStore()
        store = LANFakeNoteStore()
        clock = t0
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func router() -> LANSyncRouter {
        LANSyncRouter(pairing: pairing, sessions: sessions, store: store, serverName: "Mac de test", now: { self.clock })
    }

    private func handle(_ request: LANRequest) -> LANResponse { router().handle(request) }

    private func pairedPhone() throws -> LANTestPhone {
        var phone = LANTestPhone()
        let code = pairing.beginPairing(now: t0)
        XCTAssertEqual(try phone.pair(code: code, with: handle), 200)
        return phone
    }

    private func dto(_ uuid: String, content: String, updatedAt: Date, device: String = "phone-1") -> CloudNoteDTO {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let json: [String: Any] = [
            "schemaVersion": 1, "uuid": uuid, "content": content, "keyword": "", "title": content,
            "position": 0, "isPinned": false, "archived": false, "isDeleted": false,
            "createdAt": formatter.string(from: t0),
            "updatedAt": formatter.string(from: updatedAt),
            "lastModifiedByDeviceId": device,
            // Un téléphone à jour écrit toujours les clés de l'étagère.
            "shelf": NSNull(), "shelfUpdatedAt": NSNull()
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! LANSyncRouter.decoder.decode(CloudNoteDTO.self, from: data)
    }

    // MARK: HTTP

    func testParseWaitsForFullBody() {
        let head = "POST /v2/pair HTTP/1.1\r\nContent-Length: 5\r\n\r\nab"
        XCTAssertEqual(LANHTTP.parse(Data(head.utf8)), .incomplete)
        let full = head + "cde"
        guard case let .complete(parsed) = LANHTTP.parse(Data(full.utf8)) else { return XCTFail("requête attendue") }
        XCTAssertEqual(parsed.method, "POST")
        XCTAssertEqual(parsed.path, "/v2/pair")
        XCTAssertEqual(String(decoding: parsed.body, as: UTF8.self), "abcde")
    }

    func testParseRejectsMalformed() {
        for raw in [
            "GET\r\n\r\n",
            "GET /v2/info\r\n\r\n",
            "GET v2/info HTTP/1.1\r\n\r\n",
            "POST /v2/pair HTTP/1.1\r\nContent-Length: -4\r\n\r\n",
            "POST /v2/pair HTTP/1.1\r\nContent-Length: 4x\r\n\r\nabcd",
            "POST /v2/pair HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n",
            "POST /v2/pair HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nabcd\r\n0\r\n\r\n",
            "GET /" + String(repeating: "a", count: LANHTTP.maxPathLength) + " HTTP/1.1\r\n\r\n"
        ] {
            XCTAssertEqual(LANHTTP.parse(Data(raw.utf8)), .invalid, raw)
        }
    }

    /// Bornes : des en-têtes sans fin ou un gros corps hors requête chiffrée
    /// sont refusés sans rien accumuler.
    func testParseCapsHeadersAndBodies() {
        let endless = "GET /v2/info HTTP/1.1\r\nX: " + String(repeating: "a", count: LANHTTP.maxHeaderBytes)
        XCTAssertEqual(LANHTTP.parse(Data(endless.utf8)), .invalid)
        XCTAssertEqual(LANHTTP.parse(Data((endless + "\r\n\r\n").utf8)), .invalid)

        let bigPair = "POST /v2/pair HTTP/1.1\r\nContent-Length: \(LANHTTP.maxPlainBodyBytes + 1)\r\n\r\n"
        XCTAssertEqual(LANHTTP.parse(Data(bigPair.utf8)), .tooLarge)
        let bigSession = "POST /v2/session HTTP/1.1\r\nContent-Length: \(LANHTTP.maxPlainBodyBytes + 1)\r\n\r\n"
        XCTAssertEqual(LANHTTP.parse(Data(bigSession.utf8)), .tooLarge)

        let sealedOK = "POST /v2/call/00/1 HTTP/1.1\r\nContent-Length: \(LANHTTP.maxSealedBodyBytes)\r\n\r\n"
        XCTAssertEqual(LANHTTP.parse(Data(sealedOK.utf8)), .incomplete)
        let sealedTooBig = "POST /v2/call/00/1 HTTP/1.1\r\nContent-Length: \(LANHTTP.maxSealedBodyBytes + 1)\r\n\r\n"
        XCTAssertEqual(LANHTTP.parse(Data(sealedTooBig.utf8)), .tooLarge)
    }

    /// Tout ce qui précède l'authentification est joignable par n'importe quel
    /// appareil du Wi-Fi : des octets quelconques ne doivent jamais faire
    /// tomber l'app (un piège Swift arrêterait ce test), ni être acceptés.
    func testParserAndRouterSurviveGarbage() throws {
        let phone = try pairedPhone()
        let session = try phone.openSession(with: handle)
        let sid = LANCrypto.hex(session.id)
        let genuine = try LANTestPhone.sealedRequest(session, counter: 1, method: "GET", path: "/notes")
        let pairBody = try JSONSerialization.data(withJSONObject: phone.pairBody(code: "0000000000000000", key: .init(), nonce: LANCrypto.randomBytes(16)))
        let seeds: [Data] = [
            Data("POST /v2/pair HTTP/1.1\r\nContent-Length: \(pairBody.count)\r\n\r\n".utf8) + pairBody,
            Data("POST /v2/session HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: \(pairBody.count)\r\n\r\n".utf8) + pairBody,
            Data("POST \(genuine.path) HTTP/1.1\r\nContent-Length: \(genuine.body.count)\r\n\r\n".utf8) + genuine.body,
            Data("GET /v2/info HTTP/1.1\r\nHost: mac.local\r\n\r\n".utf8),
            Data("PUT /v1/notes/../../x HTTP/1.1\r\nAuthorization: Bearer abc\r\nContent-Length: 2\r\n\r\n{}".utf8)
        ]
        // Générateur déterministe (SplitMix64) : mêmes cas à chaque exécution.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        var accepted = 0
        for round in 0..<4000 {
            var bytes = seeds[round % seeds.count]
            switch next() % 6 {
            case 0: // octets retournés
                for _ in 0..<(1 + next() % 4) where !bytes.isEmpty { bytes[Int(next() % UInt64(bytes.count))] ^= UInt8(truncatingIfNeeded: next() | 1) }
            case 1: // tronquée
                bytes = bytes.prefix(Int(next() % UInt64(bytes.count + 1)))
            case 2: // octets insérés
                let at = Int(next() % UInt64(bytes.count + 1))
                bytes.insert(contentsOf: (0..<Int(next() % 9)).map { _ in UInt8(truncatingIfNeeded: next()) }, at: at)
            case 3: // bruit pur
                bytes = Data((0..<Int(next() % 300)).map { _ in UInt8(truncatingIfNeeded: next()) })
            case 4: // tranche aux indices décalés
                bytes = (Data([0x47, 0x45]) + bytes).dropFirst(2)
            default: // doublée
                bytes += bytes
            }
            guard case let .complete(request) = LANHTTP.parse(bytes) else { continue }
            let response = handle(request)
            XCTAssertNotEqual(response.status, 500)
            if response.status == 200, request.path != "/v2/info" { accepted += 1 }
        }
        // Seule la requête authentique (rejouée telle quelle ou doublée) est jamais acceptée, une fois.
        XCTAssertLessThanOrEqual(accepted, 1)
        XCTAssertEqual(pairing.pairedDevices.count, 1)
        XCTAssertTrue(store.notes.isEmpty)
        XCTAssertEqual(handle(LANTestPhone.post("/v2/call/\(sid)/2", try LANTestPhone.sealedRequest(session, counter: 2, method: "GET", path: "/notes").body)).status, 200)
    }

    // MARK: Code d'appairage

    func testPairingCodeEncodingAndNormalization() {
        XCTAssertEqual(LANPairingCode.encode(Data(repeating: 0, count: 10)), "0000000000000000")
        XCTAssertEqual(LANPairingCode.encode(Data(repeating: 0xFF, count: 10)), "ZZZZZZZZZZZZZZZZ")
        XCTAssertEqual(LANPairingCode.encode(Data([0x00, 0x44, 0x32, 0x14, 0xC7, 0x42, 0x54, 0xB6, 0x35, 0xCF])), "0123456789ABCDEF")
        XCTAssertEqual(LANPairingCode.display("0123456789ABCDEF"), "0123-4567-89AB-CDEF")

        XCTAssertEqual(LANPairingCode.normalize("0123-4567-89ab-cdef"), "0123456789ABCDEF")
        XCTAssertEqual(LANPairingCode.normalize(" o1il 4567 89AB CDEF\n"), "01114567" + "89ABCDEF")
        for bad in ["", "0123-4567-89AB-CDE", "0123-4567-89AB-CDEFG", "0123-4567-89AB-CDEU", "0123-4567-89AB-CDE!", "0123-4567-89AB-CDEé"] {
            XCTAssertNil(LANPairingCode.normalize(bad), bad)
        }
    }

    func testRandomCodesAreCanonicalAndDistinct() {
        let codes = (0..<20).map { _ in LANPairingCode.random() }
        XCTAssertEqual(Set(codes).count, 20)
        for code in codes {
            XCTAssertEqual(code.count, LANPairingCode.length)
            XCTAssertEqual(LANPairingCode.normalize(LANPairingCode.display(code).lowercased()), code)
        }
    }

    // MARK: Appairage

    func testPairingGivesBothSidesTheSameKey() throws {
        let phone = try pairedPhone()
        let key = try XCTUnwrap(phone.pairKey)
        XCTAssertEqual(key.count, 32)
        XCTAssertEqual(keyStore.keys[phone.deviceId], key)
        XCTAssertEqual(try pairing.pairKey(for: phone.deviceId), key)
        XCTAssertEqual(pairing.pairedDevices.map(\.deviceId), [phone.deviceId])
        XCTAssertEqual(pairing.pairedDevices.first?.name, "Pixel")
        // Code à usage unique.
        XCTAssertNil(pairing.activeCode(now: t0))
    }

    func testPairingKeyIsNeverInPreferences() throws {
        let phone = try pairedPhone()
        let key = try XCTUnwrap(phone.pairKey)
        let stored = try XCTUnwrap(defaults.data(forKey: LANPairing.pairedDevicesKey))
        let text = String(decoding: stored, as: UTF8.self)
        XCTAssertFalse(text.contains(key.base64EncodedString()))
        XCTAssertFalse(text.contains(LANCrypto.hex(key)))
        XCTAssertNil(stored.range(of: key))
    }

    func testPairingRefusesWrongCodeThenLocks() throws {
        let code = pairing.beginPairing(now: t0)
        let wrong = code == "0000000000000000" ? "1111111111111111" : "0000000000000000"
        for _ in 0..<LANPairing.maxAttempts {
            var phone = LANTestPhone()
            XCTAssertEqual(try phone.pair(code: wrong, with: handle), 403)
            XCTAssertNil(phone.pairKey)
        }
        // Même le bon code ne passe plus : il faut générer un nouveau code.
        var phone = LANTestPhone()
        XCTAssertEqual(try phone.pair(code: code, with: handle), 403)
        XCTAssertTrue(pairing.pairedDevices.isEmpty)
        XCTAssertTrue(keyStore.keys.isEmpty)
    }

    /// lan-sync-10 : chaque code faux saisi sur un téléphone est dit au Mac
    /// (essais restants), puis l'annulation du code ; le code et sa fin sont
    /// lisibles pour le compte à rebours.
    func testRefusedCodesAreReportedToTheSettings() throws {
        let code = pairing.beginPairing(now: t0)
        XCTAssertEqual(pairing.codeStatus(now: t0), LANPairing.CodeStatus(code: code, expiresAt: t0.addingTimeInterval(LANPairing.codeLifetime)))
        let wrong = code == "0000000000000000" ? "1111111111111111" : "0000000000000000"
        let notified = expectation(forNotification: .alphaNoteLANPairingDidChange, object: nil)
        notified.expectedFulfillmentCount = LANPairing.maxAttempts
        for attempt in 1...LANPairing.maxAttempts {
            var phone = LANTestPhone()
            XCTAssertEqual(try phone.pair(code: wrong, with: handle), 403)
            let status = pairing.codeStatus(now: t0)
            if attempt < LANPairing.maxAttempts {
                XCTAssertEqual(status.remainingAttempts, LANPairing.maxAttempts - attempt)
                XCTAssertEqual(status.code, code)
            } else {
                XCTAssertNil(status.code)
                XCTAssertTrue(status.cancelledAfterTooManyAttempts)
            }
        }
        wait(for: [notified], timeout: 2)
        XCTAssertTrue(LANSyncSettingsSection.codeHint(expiresAt: t0.addingTimeInterval(90), now: t0, failedAttempts: 2).contains("3 essai(s) restant(s)"))
        XCTAssertTrue(LANSyncSettingsSection.codeHint(expiresAt: t0.addingTimeInterval(90), now: t0, failedAttempts: 0).contains("1 min 30 s"))

        // Couper puis rallumer la synchro Wi-Fi (LANSyncServer.stop appelle
        // cancelPairing) : plus de « Code annulé » pour un code qui n'existe plus (w5-s4).
        pairing.cancelPairing()
        XCTAssertEqual(pairing.codeStatus(now: t0), LANPairing.CodeStatus())

        // Un nouveau code repart de zéro ; à son expiration, il n'est plus montré.
        let fresh = pairing.beginPairing(now: t0)
        XCTAssertEqual(pairing.codeStatus(now: t0).code, fresh)
        XCTAssertFalse(pairing.codeStatus(now: t0).cancelledAfterTooManyAttempts)
        XCTAssertNil(pairing.codeStatus(now: t0.addingTimeInterval(LANPairing.codeLifetime + 1)).code)
    }

    func testPairingWithoutActiveCodeIsRefused() throws {
        var phone = LANTestPhone()
        XCTAssertEqual(try phone.pair(code: "0000000000000000", with: handle), 403)
    }

    func testPairingCodeExpires() throws {
        let code = pairing.beginPairing(now: t0)
        clock = t0.addingTimeInterval(LANPairing.codeLifetime + 1)
        var phone = LANTestPhone()
        XCTAssertEqual(try phone.pair(code: code, with: handle), 403)
        XCTAssertNil(pairing.activeCode(now: clock))
    }

    func testPairingCodeIsSingleUse() throws {
        let code = pairing.beginPairing(now: t0)
        var first = LANTestPhone()
        XCTAssertEqual(try first.pair(code: code, with: handle), 200)
        var second = LANTestPhone(deviceId: "android-autre")
        XCTAssertEqual(try second.pair(code: code, with: handle), 403)
        XCTAssertEqual(pairing.pairedDevices.map(\.deviceId), [first.deviceId])
    }

    /// Huit téléphones présentent le bon code au même instant : un seul est appairé.
    func testPairingCodeIsSingleUseUnderConcurrency() throws {
        let code = pairing.beginPairing(now: t0)
        let bodies: [Data] = try (0..<8).map { index in
            let phone = LANTestPhone(deviceId: "android-\(index)")
            return try JSONSerialization.data(withJSONObject: phone.pairBody(code: code, key: .init(), nonce: LANCrypto.randomBytes(16)))
        }
        let router = self.router()
        let lock = NSLock()
        var statuses: [Int] = []
        DispatchQueue.concurrentPerform(iterations: bodies.count) { index in
            let status = router.handle(LANTestPhone.post("/v2/pair", bodies[index])).status
            lock.lock(); statuses.append(status); lock.unlock()
        }
        XCTAssertEqual(statuses.filter { $0 == 200 }.count, 1)
        XCTAssertEqual(statuses.filter { $0 == 403 }.count, 7)
        XCTAssertEqual(pairing.pairedDevices.count, 1)
        XCTAssertEqual(keyStore.keys.count, 1)
        XCTAssertEqual(keyStore.keys.keys.first, pairing.pairedDevices.first?.deviceId)
    }

    /// Quelqu'un sur le chemin remplace la clé publique ou le nom : l'étiquette
    /// ne correspond plus, et sans le code il ne peut pas la refaire.
    func testPairingRejectsTamperedRequest() throws {
        let code = pairing.beginPairing(now: t0)
        let phone = LANTestPhone()
        let genuine = phone.pairBody(code: code, key: P256.KeyAgreement.PrivateKey(), nonce: LANCrypto.randomBytes(16))

        var swappedKey = genuine
        swappedKey["clientKey"] = P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
        var renamed = genuine
        renamed["deviceName"] = "Autre"
        var otherDevice = genuine
        otherDevice["deviceId"] = "android-autre"
        for body in [swappedKey, renamed, otherDevice] {
            let response = handle(LANTestPhone.post("/v2/pair", try JSONSerialization.data(withJSONObject: body)))
            XCTAssertEqual(response.status, 403)
        }
        XCTAssertTrue(pairing.pairedDevices.isEmpty)
        // La demande intacte passe encore (3 essais sur 5 consommés).
        XCTAssertEqual(handle(LANTestPhone.post("/v2/pair", try JSONSerialization.data(withJSONObject: genuine))).status, 200)
    }

    func testPairingRejectsMalformedRequests() throws {
        let code = pairing.beginPairing(now: t0)
        let phone = LANTestPhone()
        let genuine = phone.pairBody(code: code, key: P256.KeyAgreement.PrivateKey(), nonce: LANCrypto.randomBytes(16))

        var oldVersion = genuine; oldVersion["v"] = 1
        var badDevice = genuine; badDevice["deviceId"] = "../../x"
        var badName = genuine; badName["deviceName"] = "a\u{0007}b"
        var longName = genuine; longName["deviceName"] = String(repeating: "a", count: 101)
        var shortKey = genuine; shortKey["clientKey"] = Data(repeating: 4, count: 64).base64EncodedString()
        var noTag = genuine; noTag["tag"] = nil
        for body in [oldVersion, badDevice, badName, longName, shortKey, noTag] {
            XCTAssertEqual(handle(LANTestPhone.post("/v2/pair", try JSONSerialization.data(withJSONObject: body))).status, 400)
        }
        XCTAssertEqual(handle(LANTestPhone.post("/v2/pair", Data("pas du json".utf8))).status, 400)
        // Aucune de ces demandes n'a consommé d'essai ni le code.
        XCTAssertEqual(pairing.activeCode(now: t0), code)
    }

    /// Clé publique qui n'est pas un point de la courbe, avec une étiquette juste.
    func testPairingRejectsInvalidPublicKey() throws {
        let code = pairing.beginPairing(now: t0)
        let phone = LANTestPhone()
        let bogusKey = Data([0x04]) + Data(repeating: 0x01, count: 64)
        let nonce = LANCrypto.randomBytes(16)
        let transcript = LANCrypto.pairTranscript(deviceId: phone.deviceId, deviceName: phone.deviceName, clientKey: bogusKey, clientNonce: nonce)
        let tag = LANCrypto.hmac(key: LANCrypto.pairRequestTagKey(codeKey: LANCrypto.codeKey(code: code)), transcript)
        let body: [String: Any] = [
            "v": 2, "deviceId": phone.deviceId, "deviceName": phone.deviceName,
            "clientKey": bogusKey.base64EncodedString(), "clientNonce": nonce.base64EncodedString(), "tag": tag.base64EncodedString()
        ]
        XCTAssertEqual(handle(LANTestPhone.post("/v2/pair", try JSONSerialization.data(withJSONObject: body))).status, 400)
        XCTAssertTrue(pairing.pairedDevices.isEmpty)
        XCTAssertTrue(keyStore.keys.isEmpty)
    }

    func testPairingFailsCleanlyWhenTheKeychainRefuses() throws {
        keyStore.failure = KeychainServiceError.osStatus(-25293)
        let code = pairing.beginPairing(now: t0)
        var phone = LANTestPhone()
        XCTAssertFalse(pairing.pairingRefusedByKeychain)
        XCTAssertEqual(try phone.pair(code: code, with: handle), 503)
        XCTAssertTrue(pairing.pairedDevices.isEmpty)
        // Les réglages du Mac le disent aussi ; le code est consommé.
        XCTAssertTrue(pairing.pairingRefusedByKeychain)
        XCTAssertNil(pairing.activeCode(now: t0))

        // Un nouveau code efface l'avertissement ; l'appairage aboutit quand le trousseau répond.
        keyStore.failure = nil
        let retry = pairing.beginPairing(now: t0)
        XCTAssertFalse(pairing.pairingRefusedByKeychain)
        XCTAssertEqual(try phone.pair(code: retry, with: handle), 200)
        XCTAssertFalse(pairing.pairingRefusedByKeychain)
        XCTAssertEqual(pairing.pairedDevices.count, 1)
    }

    func testRepairingReplacesTheKeyAndDropsOldSessions() throws {
        var phone = try pairedPhone()
        let firstKey = try XCTUnwrap(phone.pairKey)
        var session = try phone.openSession(with: handle)

        let code = pairing.beginPairing(now: t0)
        XCTAssertEqual(try phone.pair(code: code, with: handle), 200)
        XCTAssertNotEqual(phone.pairKey, firstKey)
        XCTAssertEqual(pairing.pairedDevices.count, 1)

        session.counter += 1
        let stale = try LANTestPhone.sealedRequest(session, counter: session.counter, method: "GET", path: "/notes")
        XCTAssertEqual(handle(stale).status, 401)
    }

    func testUnpairRevokesKeyAndSessions() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        XCTAssertEqual(try LANTestPhone.call(&session, "GET", "/notes", with: handle).status, 200)

        pairing.unpair(deviceId: phone.deviceId)
        XCTAssertTrue(keyStore.keys.isEmpty)
        XCTAssertFalse(pairing.isPaired(phone.deviceId))

        // La session ouverte avant le retrait ne vaut plus rien…
        session.counter += 1
        let request = try LANTestPhone.sealedRequest(session, counter: session.counter, method: "GET", path: "/notes")
        XCTAssertEqual(handle(request).status, 401)
        XCTAssertEqual(sessions.count, 0)
        // … et le téléphone ne peut plus en ouvrir.
        let hello = phone.sessionBody(key: P256.KeyAgreement.PrivateKey(), nonce: LANCrypto.randomBytes(16), pairKey: try XCTUnwrap(phone.pairKey))
        XCTAssertEqual(handle(LANTestPhone.post("/v2/session", try JSONSerialization.data(withJSONObject: hello))).status, 401)
    }

    // MARK: Ancien protocole

    /// Les appairages du protocole 1 (jeton en clair) sont effacés, et ses
    /// routes ne répondent plus, quel que soit le jeton présenté.
    func testLegacyPairingsAndRoutesAreGone() throws {
        defaults.set(Data("[{\"deviceId\":\"p\",\"name\":\"n\",\"tokenHash\":\"abc\",\"pairedAt\":0}]".utf8), forKey: LANPairing.legacyPairedDevicesKey)
        XCTAssertTrue(pairing.revokeLegacyPairings())
        XCTAssertNil(defaults.object(forKey: LANPairing.legacyPairedDevicesKey))
        XCTAssertTrue(pairing.needsRepairingNotice)
        XCTAssertFalse(pairing.revokeLegacyPairings())

        for (method, path) in [("GET", "/v1/info"), ("POST", "/v1/pair"), ("GET", "/v1/notes"), ("PUT", "/v1/notes/note-1")] {
            let request = LANRequest(method: method, path: path, headers: ["authorization": "Bearer abc"], body: Data())
            XCTAssertEqual(handle(request).status, 410, path)
        }

        _ = try pairedPhone()
        XCTAssertFalse(pairing.needsRepairingNotice)
    }

    func testNotesAreNotReachableOutsideASession() {
        for (method, path) in [("GET", "/notes"), ("GET", "/v2/notes"), ("PUT", "/v2/notes/note-1"), ("GET", "/v2/call/00/1"), ("GET", "/")] {
            let response = handle(LANRequest(method: method, path: path, headers: [:], body: Data()))
            XCTAssertEqual(response.status, 404, path)
        }
    }

    func testInfoSaysOnlyTheProtocolVersion() throws {
        let response = handle(LANRequest(method: "GET", path: "/v2/info", headers: [:], body: Data()))
        XCTAssertEqual(response.status, 200)
        let object = LANTestPhone.json(response)
        XCTAssertEqual(object["protocol"] as? Int, 2)
        XCTAssertEqual(object.count, 1)
    }

    // MARK: Session

    func testSessionRequiresThePairingKey() throws {
        let phone = try pairedPhone()
        let key = P256.KeyAgreement.PrivateKey()
        let nonce = LANCrypto.randomBytes(16)

        // Mauvaise clé d'appairage, téléphone inconnu : même refus.
        let forged = phone.sessionBody(key: key, nonce: nonce, pairKey: Data(repeating: 7, count: 32))
        XCTAssertEqual(handle(LANTestPhone.post("/v2/session", try JSONSerialization.data(withJSONObject: forged))).status, 401)
        let stranger = LANTestPhone(deviceId: "android-inconnu")
        let unknown = stranger.sessionBody(key: key, nonce: nonce, pairKey: try XCTUnwrap(phone.pairKey))
        XCTAssertEqual(handle(LANTestPhone.post("/v2/session", try JSONSerialization.data(withJSONObject: unknown))).status, 401)
        XCTAssertEqual(sessions.count, 0)

        var malformed = phone.sessionBody(key: key, nonce: nonce, pairKey: try XCTUnwrap(phone.pairKey))
        malformed["clientNonce"] = "AAAA"
        XCTAssertEqual(handle(LANTestPhone.post("/v2/session", try JSONSerialization.data(withJSONObject: malformed))).status, 400)

        _ = try phone.openSession(with: handle)
        XCTAssertEqual(sessions.count, 1)
    }

    func testSessionFailsWhenTheKeychainIsUnavailable() throws {
        let phone = try pairedPhone()
        // Clés pas encore relues depuis le trousseau, qui refuse l'accès.
        let reopened = LANPairing(defaults: defaults, keyStore: keyStore)
        keyStore.failure = KeychainServiceError.osStatus(-25293)
        let router = LANSyncRouter(pairing: reopened, sessions: sessions, store: store, serverName: "Mac de test")
        let hello = phone.sessionBody(key: P256.KeyAgreement.PrivateKey(), nonce: LANCrypto.randomBytes(16), pairKey: try XCTUnwrap(phone.pairKey))
        XCTAssertFalse(reopened.keychainUnavailable)
        XCTAssertEqual(router.handle(LANTestPhone.post("/v2/session", try JSONSerialization.data(withJSONObject: hello))).status, 503)
        // Le téléphone reste appairé : l'accès reviendra avec le trousseau.
        XCTAssertTrue(reopened.isPaired(phone.deviceId))
        // lan-sync-11 : les réglages du Mac le disent (avec « Réessayer »)…
        XCTAssertTrue(reopened.keychainUnavailable)
        // … jusqu'à ce que le trousseau réponde.
        keyStore.failure = nil
        reopened.preloadKeys()
        XCTAssertFalse(reopened.keychainUnavailable)
    }

    func testEachSessionHasItsOwnKeys() throws {
        let phone = try pairedPhone()
        let first = try phone.openSession(with: handle)
        let second = try phone.openSession(with: handle)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(first.keys.clientToServer, second.keys.clientToServer)
        XCTAssertNotEqual(first.keys.clientToServer, first.keys.serverToClient)

        // Une requête d'une session ne vaut pas dans l'autre.
        let request = try LANTestPhone.sealedRequest(first, counter: 1, method: "GET", path: "/notes")
        let moved = LANTestPhone.post("/v2/call/\(LANCrypto.hex(second.id))/1", request.body)
        XCTAssertEqual(handle(moved).status, 401)
        XCTAssertEqual(handle(request).status, 200)
    }

    func testSessionExpires() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        XCTAssertEqual(try LANTestPhone.call(&session, "GET", "/notes", with: handle).status, 200)

        clock = t0.addingTimeInterval(LANSessionStore.lifetime + 1)
        session.counter += 1
        let late = try LANTestPhone.sealedRequest(session, counter: session.counter, method: "GET", path: "/notes")
        XCTAssertEqual(handle(late).status, 401)
        XCTAssertEqual(sessions.count, 0)
    }

    func testSessionCountIsCappedPerPhone() throws {
        let phone = try pairedPhone()
        var opened: [LANTestPhone.Session] = []
        for index in 0..<(LANSessionStore.maxSessionsPerDevice + 2) {
            clock = t0.addingTimeInterval(Double(index))
            opened.append(try phone.openSession(with: handle))
        }
        XCTAssertEqual(sessions.count, LANSessionStore.maxSessionsPerDevice)
        // Les plus anciennes ont cédé la place ; la dernière fonctionne.
        XCTAssertEqual(handle(try LANTestPhone.sealedRequest(opened[0], counter: 1, method: "GET", path: "/notes")).status, 401)
        XCTAssertEqual(handle(try LANTestPhone.sealedRequest(opened[opened.count - 1], counter: 1, method: "GET", path: "/notes")).status, 200)
    }

    // MARK: Requêtes chiffrées

    func testPushThenPullRoundTripsANote() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        let note = dto("note-1", content: "courses", updatedAt: t0.addingTimeInterval(0.25))
        let body = try LANSyncRouter.encoder.encode(note)

        let put = try LANTestPhone.call(&session, "PUT", "/notes/note-1", body: body, with: handle)
        XCTAssertEqual(put.status, 200)
        XCTAssertEqual(try LANSyncRouter.decoder.decode(CloudNoteDTO.self, from: put.body), note)
        XCTAssertEqual(store.notes["note-1"], note)

        let list = try LANTestPhone.call(&session, "GET", "/notes", with: handle)
        XCTAssertEqual(list.status, 200)
        XCTAssertEqual(try LANSyncRouter.decoder.decode([CloudNoteDTO].self, from: list.body), [note])
    }

    /// Ce qui passe sur le réseau ne contient ni le texte des notes, ni leur
    /// identifiant, ni la route demandée.
    func testNothingReadableOnTheWire() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        let secret = "le-code-du-coffre-est-4812"
        let note = dto("note-secrete", content: secret, updatedAt: t0)

        session.counter += 1
        let request = try LANTestPhone.sealedRequest(session, counter: session.counter, method: "PUT", path: "/notes/note-secrete",
                                                    body: try LANSyncRouter.encoder.encode(note))
        let response = handle(request)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.contentType, "application/octet-stream")
        let wire = LANHTTP.serialize(response) + Data(request.path.utf8) + request.body
        for needle in [secret, "note-secrete", "/notes", "PUT", "content"] {
            XCTAssertNil(wire.range(of: Data(needle.utf8)), needle)
        }
        XCTAssertEqual(try LANTestPhone.openResponse(response, session: session, counter: session.counter).status, 200)
    }

    func testPutKeepsMoreRecentLocalVersion() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        store.notes["note-1"] = dto("note-1", content: "version Mac", updatedAt: t0.addingTimeInterval(60))
        let older = dto("note-1", content: "version téléphone", updatedAt: t0)

        let response = try LANTestPhone.call(&session, "PUT", "/notes/note-1", body: try LANSyncRouter.encoder.encode(older), with: handle)
        let winner = try LANSyncRouter.decoder.decode(CloudNoteDTO.self, from: response.body)
        XCTAssertEqual(winner.content, "version Mac")
        XCTAssertEqual(store.notes["note-1"]?.content, "version Mac")
    }

    /// Le Mac n'a pas pu enregistrer la note (disque plein, base verrouillée) :
    /// il ne répond pas 200 comme s'il l'avait, le téléphone la compte refusée.
    func testPutAnswers503WhenTheNoteCouldNotBeStored() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        store.failsToStore = true
        let body = try LANSyncRouter.encoder.encode(dto("note-1", content: "courses", updatedAt: t0))
        XCTAssertEqual(try LANTestPhone.call(&session, "PUT", "/notes/note-1", body: body, with: handle).status, 503)
        XCTAssertTrue(store.notes.isEmpty)
    }

    /// Le routeur dit quand une note reçue a changé la base du Mac (le serveur
    /// recharge alors la fenêtre) : note nouvelle ou plus récente, oui ; plus
    /// ancienne que celle du Mac, refusée ou simple lecture, non.
    func testRouterSaysWhenAReceivedNoteChangedTheMac() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        var changes = 0
        var router = router()
        router.onNotesChanged = { changes += 1 }

        _ = try LANTestPhone.call(&session, "PUT", "/notes/note-1",
                                  body: try LANSyncRouter.encoder.encode(dto("note-1", content: "courses", updatedAt: t0)), with: router.handle)
        XCTAssertEqual(changes, 1)
        _ = try LANTestPhone.call(&session, "PUT", "/notes/note-1",
                                  body: try LANSyncRouter.encoder.encode(dto("note-1", content: "courses, pain", updatedAt: t0.addingTimeInterval(5))), with: router.handle)
        XCTAssertEqual(changes, 2)

        store.notes["note-2"] = dto("note-2", content: "version Mac", updatedAt: t0.addingTimeInterval(60))
        _ = try LANTestPhone.call(&session, "PUT", "/notes/note-2",
                                  body: try LANSyncRouter.encoder.encode(dto("note-2", content: "version téléphone", updatedAt: t0)), with: router.handle)
        _ = try LANTestPhone.call(&session, "PUT", "/notes/note-3",
                                  body: try LANSyncRouter.encoder.encode(dto("autre", content: "x", updatedAt: t0)), with: router.handle)
        _ = try LANTestPhone.call(&session, "GET", "/notes", with: router.handle)
        XCTAssertEqual(changes, 2)

        // w1-s5 : la même note, identique (renvoyée après un nouvel appairage) : la base ne change pas.
        _ = try LANTestPhone.call(&session, "PUT", "/notes/note-1",
                                  body: try LANSyncRouter.encoder.encode(dto("note-1", content: "courses, pain", updatedAt: t0.addingTimeInterval(5))), with: router.handle)
        XCTAssertEqual(changes, 2)
    }

    /// w1-s1 : une note sécurisée en clair n'est jamais envoyée au téléphone,
    /// ni dans la liste ni en réponse à son envoi d'une version plus ancienne.
    func testUnsealedVaultTextIsNeverSentToThePhone() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        let clear = dto("coffre", content: "vault: Banque\ncode 1234", updatedAt: t0.addingTimeInterval(60))
        store.notes["coffre"] = clear
        store.notes["titre"] = dto("titre", content: "vault: Idées", updatedAt: t0)
        let list = try LANTestPhone.call(&session, "GET", "/notes", with: handle)
        XCTAssertEqual(try LANSyncRouter.decoder.decode([CloudNoteDTO].self, from: list.body).map(\.uuid), ["titre"])
        XCTAssertNil(String(data: list.body, encoding: .utf8)?.range(of: "1234"))

        let older = try LANSyncRouter.encoder.encode(dto("coffre", content: "vault: Banque", updatedAt: t0))
        let answer = try LANTestPhone.call(&session, "PUT", "/notes/coffre", body: older, with: handle)
        XCTAssertEqual(answer.status, 503)
        XCTAssertNil(String(data: answer.body, encoding: .utf8)?.range(of: "1234"))
    }

    func testPutRejectsMismatchedUUID() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        let body = try LANSyncRouter.encoder.encode(dto("autre", content: "x", updatedAt: t0))
        XCTAssertEqual(try LANTestPhone.call(&session, "PUT", "/notes/note-1", body: body, with: handle).status, 400)
        XCTAssertTrue(store.notes.isEmpty)
    }

    /// Faille N1 : un UUID qui est un chemin (`../../../../Movies`) était accepté
    /// puis servait de nom de dossier à la suppression de la note.
    func testPutRejectsUUIDThatIsNotAnIdentifier() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        for uuid in ["../../../../Movies", "..", "a.b", "a b", String(repeating: "a", count: 101)] {
            let body = try LANSyncRouter.encoder.encode(dto(uuid, content: "", updatedAt: t0))
            XCTAssertEqual(try LANTestPhone.call(&session, "PUT", "/notes/\(uuid)", body: body, with: handle).status, 400, uuid)
        }
        XCTAssertTrue(store.notes.isEmpty)
    }

    func testUnknownInnerRouteAndGarbageInside() throws {
        let phone = try pairedPhone()
        var session = try phone.openSession(with: handle)
        XCTAssertEqual(try LANTestPhone.call(&session, "DELETE", "/notes/note-1", with: handle).status, 404)
        XCTAssertEqual(try LANTestPhone.call(&session, "GET", "/v2/pair", with: handle).status, 404)

        // Contenu authentique mais qui n'est pas une requête.
        session.counter += 1
        let sealed = try LANCrypto.seal(Data("n'importe quoi".utf8), key: session.keys.clientToServer, counter: session.counter,
                                        aad: LANCrypto.requestAAD(sessionId: session.id, counter: session.counter))
        let response = handle(LANTestPhone.post("/v2/call/\(LANCrypto.hex(session.id))/\(session.counter)", sealed))
        XCTAssertEqual(try LANTestPhone.openResponse(response, session: session, counter: session.counter).status, 400)
    }

    // MARK: Sessions : places et rejeu des ouvertures

    func testSessionCountIsCappedInTotal() throws {
        let store = LANSessionStore()
        let keys = LANSessionKeys(clientToServer: Data(repeating: 1, count: 32), serverToClient: Data(repeating: 2, count: 32), confirm: Data(repeating: 3, count: 32))
        func request(_ id: Data) throws -> Data {
            try LANCrypto.seal(Data("GET /notes\n".utf8), key: keys.clientToServer, counter: 1, aad: LANCrypto.requestAAD(sessionId: id, counter: 1))
        }
        for index in 0..<(LANSessionStore.maxSessions + 5) {
            XCTAssertTrue(store.open(id: Data(repeating: UInt8(index), count: 16), deviceId: "phone-\(index)", keys: keys,
                                     helloTag: Data(repeating: UInt8(index), count: 32), now: t0.addingTimeInterval(Double(index))))
        }
        XCTAssertEqual(store.count, LANSessionStore.maxSessions)
        // La plus ancienne a cédé la place ; la plus récente est là.
        let firstId = Data(repeating: 0, count: 16)
        XCTAssertNil(store.openRequest(sessionId: firstId, counter: 1, sealed: try request(firstId), now: t0.addingTimeInterval(40)))
        let lastId = Data(repeating: UInt8(LANSessionStore.maxSessions + 4), count: 16)
        XCTAssertNotNil(store.openRequest(sessionId: lastId, counter: 1, sealed: try request(lastId), now: t0.addingTimeInterval(40)))
        // Les sessions expirées sont retirées à l'ouverture suivante.
        store.open(id: Data(repeating: 0xEE, count: 16), deviceId: "phone-x", keys: keys, helloTag: Data(repeating: 0xEE, count: 32),
                   now: t0.addingTimeInterval(LANSessionStore.lifetime + 100))
        XCTAssertEqual(store.count, 1)
    }

    /// Une ouverture de session captée sur le Wi-Fi puis rejouée ne crée rien
    /// tant que la session d'origine vit ; la session du téléphone continue.
    func testReplayedSessionOpeningIsRefused() throws {
        let phone = try pairedPhone()
        let body = try JSONSerialization.data(withJSONObject: phone.sessionBody(key: .init(), nonce: LANCrypto.randomBytes(16), pairKey: try XCTUnwrap(phone.pairKey)))
        XCTAssertEqual(handle(LANTestPhone.post("/v2/session", body)).status, 200)
        for _ in 0..<10 {
            XCTAssertEqual(handle(LANTestPhone.post("/v2/session", body)).status, 409)
        }
        XCTAssertEqual(sessions.count, 1)

        // Une fois la session expirée, la vieille ouverture repasse — mais ne donne qu'une session inutilisable.
        clock = t0.addingTimeInterval(LANSessionStore.lifetime + 1)
        XCTAssertEqual(handle(LANTestPhone.post("/v2/session", body)).status, 200)
        XCTAssertEqual(sessions.count, 1)
    }

    /// D'anciennes ouvertures rejouées en nombre ne chassent pas la session qui
    /// sert : les sessions jamais utilisées cèdent la place d'abord.
    func testReplayedOpeningsDoNotEvictTheSessionInUse() throws {
        let phone = try pairedPhone()
        // Des ouvertures captées lors de passes précédentes (toutes valides, jamais utilisables par qui les rejoue).
        let captured: [Data] = try (0..<12).map { _ in
            try JSONSerialization.data(withJSONObject: phone.sessionBody(key: .init(), nonce: LANCrypto.randomBytes(16), pairKey: try XCTUnwrap(phone.pairKey)))
        }
        var session = try phone.openSession(with: handle)
        XCTAssertEqual(try LANTestPhone.call(&session, "GET", "/notes", with: handle).status, 200)

        for (index, body) in captured.enumerated() {
            clock = t0.addingTimeInterval(Double(index + 1))
            XCTAssertEqual(handle(LANTestPhone.post("/v2/session", body)).status, 200)
        }
        XCTAssertEqual(sessions.count, LANSessionStore.maxSessionsPerDevice)
        XCTAssertEqual(try LANTestPhone.call(&session, "GET", "/notes", with: handle).status, 200)
    }

    // MARK: Trousseau

    /// Après un refus du trousseau, les requêtes venues du réseau ne le
    /// sollicitent plus avant un bon moment : n'importe qui peut envoyer une
    /// ouverture de session au nom d'un téléphone appairé.
    func testKeychainIsNotAskedAgainByNetworkTrafficAfterAFailure() throws {
        final class CountingKeyStore: LANKeyStore {
            var keys: [String: Data] = [:]
            var failing = false
            var loads = 0
            func loadKeys() throws -> [String: Data] {
                loads += 1
                if failing { throw KeychainServiceError.osStatus(-25293) }
                return keys
            }
            func saveKeys(_ keys: [String: Data]) throws { self.keys = keys }
        }
        let counting = CountingKeyStore()
        var phone = LANTestPhone()
        let first = LANPairing(defaults: defaults, keyStore: counting)
        let code = first.beginPairing(now: t0)
        XCTAssertEqual(try phone.pair(code: code) { LANSyncRouter(pairing: first, sessions: self.sessions, store: self.store, serverName: "Mac de test", now: { self.t0 }).handle($0) }, 200)

        // L'app relancée : clés pas encore lues, trousseau qui refuse.
        let reopened = LANPairing(defaults: defaults, keyStore: counting)
        counting.failing = true
        counting.loads = 0
        func open(at date: Date) throws -> Int {
            let router = LANSyncRouter(pairing: reopened, sessions: sessions, store: store, serverName: "Mac de test", now: { date })
            let hello = phone.sessionBody(key: .init(), nonce: LANCrypto.randomBytes(16), pairKey: try XCTUnwrap(phone.pairKey))
            return router.handle(LANTestPhone.post("/v2/session", try JSONSerialization.data(withJSONObject: hello))).status
        }
        for second in 0..<20 {
            XCTAssertEqual(try open(at: t0.addingTimeInterval(Double(second))), 503)
        }
        XCTAssertEqual(counting.loads, 1, "une seule tentative, pas une par requête")

        // Passé le délai, une requête peut réessayer ; le trousseau revenu, tout repart.
        counting.failing = false
        XCTAssertEqual(try open(at: t0.addingTimeInterval(LANPairing.keychainRetryDelay + 30)), 200)
        XCTAssertEqual(counting.loads, 2)

        // Une action de l'utilisateur (démarrage du serveur, appairage) n'attend pas le délai.
        let third = LANPairing(defaults: defaults, keyStore: counting)
        counting.failing = true
        third.preloadKeys(now: t0)
        counting.failing = false
        third.preloadKeys(now: t0.addingTimeInterval(1))
        XCTAssertEqual(try third.pairKey(for: phone.deviceId, now: t0.addingTimeInterval(2)), phone.pairKey)
    }

    func testLegacyPairingsAreErasedAsSoonAsPairingStateIsRead() {
        defaults.set(Data("[]".utf8), forKey: LANPairing.legacyPairedDevicesKey)
        let reopened = LANPairing(defaults: defaults, keyStore: keyStore)
        XCTAssertNil(defaults.object(forKey: LANPairing.legacyPairedDevicesKey))
        XCTAssertTrue(reopened.needsRepairingNotice)
    }

    /// lan-sync-6 : après l'effacement des anciens appairages, la fenêtre des
    /// notes le dit une fois ; plus du tout une fois un téléphone appairé.
    func testRepairingNoticeIsShownOnce() throws {
        XCTAssertFalse(pairing.takeRepairingNotice(), "rien à dire sans ancien appairage")
        defaults.set(Data("[]".utf8), forKey: LANPairing.legacyPairedDevicesKey)
        let reopened = LANPairing(defaults: defaults, keyStore: keyStore)
        XCTAssertTrue(reopened.takeRepairingNotice())
        XCTAssertFalse(reopened.takeRepairingNotice(), "une seule fois")
        XCTAssertTrue(reopened.needsRepairingNotice, "les réglages le disent toujours")

        defaults.set(Data("[]".utf8), forKey: LANPairing.legacyPairedDevicesKey)
        let again = LANPairing(defaults: defaults, keyStore: keyStore)
        pairing = again
        _ = try pairedPhone()
        XCTAssertFalse(again.takeRepairingNotice(), "un téléphone appairé de nouveau : plus d'avis")
    }

    // MARK: Rejeu et falsification

    func testReplayedRequestIsRejected() throws {
        let phone = try pairedPhone()
        let session = try phone.openSession(with: handle)
        let note = dto("note-1", content: "v1", updatedAt: t0)
        let first = try LANTestPhone.sealedRequest(session, counter: 1, method: "PUT", path: "/notes/note-1", body: try LANSyncRouter.encoder.encode(note))
        let second = try LANTestPhone.sealedRequest(session, counter: 2, method: "GET", path: "/notes")

        XCTAssertEqual(handle(first).status, 200)
        XCTAssertEqual(handle(second).status, 200)
        // La même requête, ou une plus ancienne, rejouée par qui écoute le réseau.
        XCTAssertEqual(handle(second).status, 401)
        XCTAssertEqual(handle(first).status, 401)
        // La session continue pour son propriétaire.
        XCTAssertEqual(handle(try LANTestPhone.sealedRequest(session, counter: 3, method: "GET", path: "/notes")).status, 200)
    }

    func testReplayAcrossSessionsIsRejected() throws {
        let phone = try pairedPhone()
        let old = try phone.openSession(with: handle)
        let recorded = try LANTestPhone.sealedRequest(old, counter: 1, method: "GET", path: "/notes")
        XCTAssertEqual(handle(recorded).status, 200)

        // Le serveur redémarre (sessions perdues) ; l'ancien échange est rejoué en entier.
        sessions.removeAll()
        XCTAssertEqual(handle(recorded).status, 401)
        let fresh = try phone.openSession(with: handle)
        let moved = LANTestPhone.post("/v2/call/\(LANCrypto.hex(fresh.id))/1", recorded.body)
        XCTAssertEqual(handle(moved).status, 401)
    }

    func testTamperedRequestIsRejectedAndDoesNotBurnTheCounter() throws {
        let phone = try pairedPhone()
        let session = try phone.openSession(with: handle)
        let genuine = try LANTestPhone.sealedRequest(session, counter: 1, method: "PUT", path: "/notes/note-1",
                                                    body: try LANSyncRouter.encoder.encode(dto("note-1", content: "v1", updatedAt: t0)))

        for index in [0, genuine.body.count / 2, genuine.body.count - 1] {
            var body = genuine.body
            body[index] ^= 0x01
            XCTAssertEqual(handle(LANTestPhone.post(genuine.path, body)).status, 401)
        }
        XCTAssertEqual(handle(LANTestPhone.post(genuine.path, genuine.body.dropLast())).status, 401)
        XCTAssertEqual(handle(LANTestPhone.post(genuine.path, Data())).status, 401)
        // Compteur changé dans le chemin : les données associées ne correspondent plus.
        XCTAssertEqual(handle(LANTestPhone.post("/v2/call/\(LANCrypto.hex(session.id))/2", genuine.body)).status, 401)
        XCTAssertTrue(store.notes.isEmpty)

        // La requête intacte passe toujours.
        XCTAssertEqual(handle(genuine).status, 200)
        XCTAssertEqual(store.notes["note-1"]?.content, "v1")
    }

    func testMalformedCallPaths() throws {
        let phone = try pairedPhone()
        let session = try phone.openSession(with: handle)
        let sid = LANCrypto.hex(session.id)
        for path in ["/v2/call/", "/v2/call/\(sid)", "/v2/call/\(sid)/", "/v2/call/\(sid)/0", "/v2/call/\(sid)/-1", "/v2/call/\(sid)/1x",
                     "/v2/call/\(sid)/99999999999", "/v2/call/\(sid.uppercased())/1/2", "/v2/call/zz/1", "/v2/call/\(sid.dropLast(2))/1"] {
            XCTAssertEqual(handle(LANTestPhone.post(path, Data(repeating: 0, count: 32))).status, 400, path)
        }
        XCTAssertEqual(handle(LANTestPhone.post("/v2/call/\(String(repeating: "0", count: 32))/1", Data(repeating: 0, count: 32))).status, 401)
    }

    /// Une réponse ne peut pas être resservie pour une autre requête, ni
    /// renvoyée au Mac comme si c'était une requête.
    func testResponseIsBoundToItsRequest() throws {
        let phone = try pairedPhone()
        let session = try phone.openSession(with: handle)
        let response = handle(try LANTestPhone.sealedRequest(session, counter: 1, method: "GET", path: "/notes"))
        XCTAssertEqual(response.status, 200)
        XCTAssertNoThrow(try LANTestPhone.openResponse(response, session: session, counter: 1))
        XCTAssertThrowsError(try LANTestPhone.openResponse(response, session: session, counter: 2))
        XCTAssertThrowsError(try LANCrypto.open(response.body, key: session.keys.clientToServer, counter: 1,
                                                aad: LANCrypto.responseAAD(sessionId: session.id, counter: 1)))
        XCTAssertEqual(handle(LANTestPhone.post("/v2/call/\(LANCrypto.hex(session.id))/2", response.body)).status, 401)
    }
}
