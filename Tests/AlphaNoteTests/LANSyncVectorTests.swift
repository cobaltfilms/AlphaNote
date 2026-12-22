import CryptoKit
import XCTest
@testable import AlphaNote

/// Vecteurs d'interopérabilité du protocole Wi-Fi v2, partagés avec Android :
/// `docs/vectors/lan-sync-v2.json` est lu ici et par `LanSyncVectorTest.kt`.
/// Chaque plateforme recalcule tout à partir des entrées du fichier (code, clés
/// privées, nonces) et doit retomber, à l'octet près, sur les mêmes étiquettes,
/// les mêmes clés et les mêmes messages chiffrés.
///
/// Les clés du fichier sont des valeurs de test publiques, dérivées de phrases
/// fixes : elles ne protègent rien.
///
/// Pour régénérer le fichier après un changement voulu du protocole :
/// `ALPHANOTE_WRITE_LAN_VECTORS=1 swift test --filter LANSyncVectorTests`
/// écrit le nouveau fichier dans le dossier temporaire et affiche son chemin.
final class LANSyncVectorTests: XCTestCase {

    static var vectorsURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/lan-sync-v2.json")
    }

    private static func seed(_ phrase: String) -> Data {
        LANCrypto.sha256(Data("AlphaNote LAN v2 test vector: \(phrase)".utf8))
    }

    private func loadVectors() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.vectorsURL)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func b64(_ value: Any?) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(value as? String)))
    }

    private func hex(_ value: Any?) throws -> Data {
        try XCTUnwrap(LANCrypto.data(hex: try XCTUnwrap(value as? String)))
    }

    // MARK: Primitives contre des valeurs publiées

    /// RFC 5869, annexe A.1.
    func testHKDFKnownAnswer() {
        let ikm = Data(repeating: 0x0b, count: 22)
        let salt = Data((0x00...0x0c).map { UInt8($0) })
        let info = Data((0xf0...0xf9).map { UInt8($0) })
        XCTAssertEqual(LANCrypto.hex(LANCrypto.hkdf(ikm: ikm, salt: salt, info: info, length: 42)),
                       "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
    }

    /// RFC 7914, section 11 (PBKDF2-HMAC-SHA256).
    func testPBKDF2KnownAnswer() {
        let derived = LANCrypto.pbkdf2(password: Data("passwd".utf8), salt: Data("salt".utf8), iterations: 1, length: 64)
        XCTAssertEqual(LANCrypto.hex(derived),
                       "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783")
    }

    func testFramingIsUnambiguous() {
        XCTAssertEqual(LANCrypto.hex(LANProtocol.frame([Data("ab".utf8), Data(), Data("c".utf8)])), "00000002616200000000" + "0000000163")
        XCTAssertNotEqual(LANProtocol.frame([Data("ab".utf8), Data("c".utf8)]), LANProtocol.frame([Data("a".utf8), Data("bc".utf8)]))
        XCTAssertEqual(String(decoding: LANProtocol.label("pair"), as: UTF8.self), "AlphaNote-LAN-v2 pair")
        XCTAssertEqual(LANCrypto.hex(LANProtocol.u64(4_294_967_296)), "0000000100000000")
    }

    func testSealedDataIsSelfContained() throws {
        let key = Data(repeating: 1, count: 32)
        let sealed = try LANCrypto.seal(Data("bonjour".utf8), key: key, counter: 7, aad: Data("aad".utf8))
        XCTAssertEqual(sealed.startIndex, 0)
        XCTAssertEqual(sealed.count, 7 + 16)
        XCTAssertEqual(try LANCrypto.open(sealed, key: key, counter: 7, aad: Data("aad".utf8)), Data("bonjour".utf8))
        XCTAssertThrowsError(try LANCrypto.open(sealed, key: key, counter: 8, aad: Data("aad".utf8)))
        XCTAssertThrowsError(try LANCrypto.open(sealed, key: key, counter: 7, aad: Data("autre".utf8)))
        XCTAssertThrowsError(try LANCrypto.open(sealed, key: Data(repeating: 2, count: 32), counter: 7, aad: Data("aad".utf8)))
        // Tranche dont les indices ne partent pas de zéro.
        let padded = Data([0, 0, 0]) + sealed
        XCTAssertEqual(try LANCrypto.open(padded.dropFirst(3), key: key, counter: 7, aad: Data("aad".utf8)), Data("bonjour".utf8))
    }

    func testRequestAndResponseFraming() {
        let request = LANCrypto.encodeRequest(method: "PUT", path: "/notes/n-1", body: Data("{\"a\":\"b\\nc\"}\n".utf8))
        let decoded = LANCrypto.decodeRequest(request)
        XCTAssertEqual(decoded?.method, "PUT")
        XCTAssertEqual(decoded?.path, "/notes/n-1")
        XCTAssertEqual(decoded?.body, Data("{\"a\":\"b\\nc\"}\n".utf8))
        XCTAssertEqual(LANCrypto.decodeRequest(LANCrypto.encodeRequest(method: "GET", path: "/notes", body: Data()))?.body, Data())
        for bad in ["GET /notes", "GET\n", "GET notes\n", " /notes\n", "GET /notes extra\n"] {
            XCTAssertNil(LANCrypto.decodeRequest(Data(bad.utf8)), bad)
        }

        let response = LANCrypto.decodeResponse(LANCrypto.encodeResponse(status: 200, body: Data("[]".utf8)))
        XCTAssertEqual(response?.status, 200)
        XCTAssertEqual(response?.body, Data("[]".utf8))
        for bad in ["200", "abc\n", "99\n", "\n"] {
            XCTAssertNil(LANCrypto.decodeResponse(Data(bad.utf8)), bad)
        }
    }

    // MARK: Le fichier partagé

    /// Rejoue tout l'échange du fichier contre le vrai serveur (appairage,
    /// session, requêtes), avec l'aléa du fichier à la place du hasard.
    func testSharedVectorsAgainstTheRealServer() throws {
        let vectors = try loadVectors()
        XCTAssertEqual(vectors["protocol"] as? String, LANProtocol.name)
        let generated = try Self.generate()
        XCTAssertEqual(generated as NSDictionary, vectors as NSDictionary,
                       "le protocole a changé : régénérer docs/vectors/lan-sync-v2.json (voir en tête de ce fichier) et mettre Android à jour")
    }

    /// Recalcule chaque valeur attendue à partir des seules entrées du fichier,
    /// comme le fait le test Android.
    func testSharedVectorsFromTheirInputs() throws {
        let vectors = try loadVectors()

        // Appairage
        let pairing = try XCTUnwrap(vectors["pairing"] as? [String: Any])
        let expected = try XCTUnwrap(pairing["expected"] as? [String: Any])
        let code = try XCTUnwrap(LANPairingCode.normalize(try XCTUnwrap(pairing["codeAsTyped"] as? String)))
        XCTAssertEqual(code, pairing["code"] as? String)
        let deviceId = try XCTUnwrap(pairing["deviceId"] as? String)
        let deviceName = try XCTUnwrap(pairing["deviceName"] as? String)
        let clientPrivate = try P256.KeyAgreement.PrivateKey(rawRepresentation: try hex(pairing["clientPrivateKey"]))
        let serverPrivate = try P256.KeyAgreement.PrivateKey(rawRepresentation: try hex(pairing["serverPrivateKey"]))
        let clientKey = try b64(pairing["clientKey"])
        let serverKey = try b64(pairing["serverKey"])
        XCTAssertEqual(clientPrivate.publicKey.x963Representation, clientKey)
        XCTAssertEqual(serverPrivate.publicKey.x963Representation, serverKey)

        let codeKey = LANCrypto.codeKey(code: code)
        XCTAssertEqual(codeKey, try hex(expected["codeKey"]))
        let transcript = LANCrypto.pairTranscript(deviceId: deviceId, deviceName: deviceName, clientKey: clientKey, clientNonce: try b64(pairing["clientNonce"]))
        XCTAssertEqual(LANCrypto.hmac(key: LANCrypto.pairRequestTagKey(codeKey: codeKey), transcript), try b64(expected["requestTag"]))

        let secret = try LANCrypto.sharedSecret(clientPrivate, peerPublicKey: serverKey)
        XCTAssertEqual(secret, try LANCrypto.sharedSecret(serverPrivate, peerPublicKey: clientKey))
        XCTAssertEqual(secret, try hex(expected["sharedSecret"]))
        let accept = LANCrypto.pairAcceptTranscript(request: transcript, serverKey: serverKey, serverNonce: try b64(pairing["serverNonce"]),
                                                    serverId: try XCTUnwrap(pairing["serverId"] as? String),
                                                    serverName: try XCTUnwrap(pairing["serverName"] as? String))
        let derived = LANCrypto.pairKeys(sharedSecret: secret, codeKey: codeKey, acceptTranscript: accept)
        let pairKey = try hex(expected["pairKey"])
        XCTAssertEqual(derived.pairKey, pairKey)
        XCTAssertEqual(LANCrypto.hmac(key: derived.confirmKey, accept), try b64(expected["responseTag"]))

        // Session
        let session = try XCTUnwrap(vectors["session"] as? [String: Any])
        let sessionExpected = try XCTUnwrap(session["expected"] as? [String: Any])
        let sessionClient = try P256.KeyAgreement.PrivateKey(rawRepresentation: try hex(session["clientPrivateKey"]))
        let sessionServerKey = try b64(session["serverKey"])
        let sessionId = try hex(session["sessionId"])
        let hello = LANCrypto.sessionTranscript(deviceId: deviceId, clientKey: try b64(session["clientKey"]), clientNonce: try b64(session["clientNonce"]))
        XCTAssertEqual(LANCrypto.hmac(key: LANCrypto.sessionHelloTagKey(pairKey: pairKey), hello), try b64(sessionExpected["helloTag"]))
        let sessionSecret = try LANCrypto.sharedSecret(sessionClient, peerPublicKey: sessionServerKey)
        XCTAssertEqual(sessionSecret, try hex(sessionExpected["sharedSecret"]))
        let sessionAccept = LANCrypto.sessionAcceptTranscript(hello: hello, serverKey: sessionServerKey, sessionId: sessionId)
        let keys = LANCrypto.sessionKeys(sharedSecret: sessionSecret, pairKey: pairKey, acceptTranscript: sessionAccept)
        XCTAssertEqual(keys.clientToServer, try hex(sessionExpected["clientToServerKey"]))
        XCTAssertEqual(keys.serverToClient, try hex(sessionExpected["serverToClientKey"]))
        XCTAssertEqual(LANCrypto.hmac(key: keys.confirm, sessionAccept), try b64(sessionExpected["responseTag"]))

        // Requêtes
        let calls = try XCTUnwrap(vectors["calls"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(calls.count, 3)
        for call in calls {
            let counter = try XCTUnwrap((call["counter"] as? NSNumber)?.uint64Value)
            let body = Data(try XCTUnwrap(call["body"] as? String).utf8)
            let request = LANCrypto.encodeRequest(method: try XCTUnwrap(call["method"] as? String), path: try XCTUnwrap(call["path"] as? String), body: body)
            let sealed = try LANCrypto.seal(request, key: keys.clientToServer, counter: counter, aad: LANCrypto.requestAAD(sessionId: sessionId, counter: counter))
            XCTAssertEqual(sealed, try b64(call["sealedRequest"]), "requête \(counter)")

            let plain = try LANCrypto.open(try b64(call["sealedResponse"]), key: keys.serverToClient, counter: counter,
                                           aad: LANCrypto.responseAAD(sessionId: sessionId, counter: counter))
            let response = try XCTUnwrap(LANCrypto.decodeResponse(plain))
            XCTAssertEqual(response.status, call["status"] as? Int)
            XCTAssertEqual(String(decoding: response.body, as: UTF8.self), call["responseBody"] as? String)
        }
    }

    // MARK: Génération

    /// Déroule un échange complet contre le vrai routeur, avec un aléa fixe, et
    /// note tout ce qui passe.
    static func generate() throws -> [String: Any] {
        let suite = "LANSyncVectorTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let serverId = LANCrypto.hex(seed("server id").prefix(16))
        defaults.set(serverId, forKey: LANPairing.serverIdKey)

        let keyStore = LANMemoryKeyStore()
        let pairing = LANPairing(defaults: defaults, keyStore: keyStore)
        let sessions = LANSessionStore()
        let store = LANFakeNoteStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let serverName = "Mac de Zoé"
        var router = LANSyncRouter(pairing: pairing, sessions: sessions, store: store, serverName: serverName, now: { now })

        // Le code vient normalement du hasard : ici il est imposé, et saisi « à la main ».
        let code = "7KQ2M9XD4RTAVB6N"
        let codeAsTyped = "7kq2-m9xd 4rta-vb6n"
        pairing.beginPairing(code: code, now: now)

        var phone = LANTestPhone()
        phone.deviceName = "Pixel 9 d'été"

        // --- Appairage
        let pairClient = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("pairing client key"))
        let pairServer = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("pairing server key"))
        let pairClientNonce = Data(seed("pairing client nonce").prefix(16))
        let pairServerNonce = Data(seed("pairing server nonce").prefix(16))
        router.entropy = LANEntropy(ephemeralKey: { pairServer }, bytes: { _ in pairServerNonce })

        let pairBody = phone.pairBody(code: code, key: pairClient, nonce: pairClientNonce)
        let pairResponse = router.handle(LANTestPhone.post("/v2/pair", try JSONSerialization.data(withJSONObject: pairBody)))
        guard pairResponse.status == 200 else { throw LANCrypto.Failure.authentication }
        let pairObject = LANTestPhone.json(pairResponse)
        let pairKey = try XCTUnwrap(keyStore.keys[phone.deviceId])
        phone.pairKey = pairKey
        let pairSecret = try LANCrypto.sharedSecret(pairClient, peerPublicKey: pairServer.publicKey.x963Representation)

        // --- Session
        let sessionClient = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("session client key"))
        let sessionServer = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("session server key"))
        let sessionClientNonce = Data(seed("session client nonce").prefix(16))
        let sessionId = Data(seed("session id").prefix(16))
        router.entropy = LANEntropy(ephemeralKey: { sessionServer }, bytes: { _ in sessionId })

        let helloBody = phone.sessionBody(key: sessionClient, nonce: sessionClientNonce, pairKey: pairKey)
        let helloResponse = router.handle(LANTestPhone.post("/v2/session", try JSONSerialization.data(withJSONObject: helloBody)))
        guard helloResponse.status == 200 else { throw LANCrypto.Failure.authentication }
        let helloObject = LANTestPhone.json(helloResponse)
        let sessionSecret = try LANCrypto.sharedSecret(sessionClient, peerPublicKey: sessionServer.publicKey.x963Representation)
        let hello = LANCrypto.sessionTranscript(deviceId: phone.deviceId, clientKey: sessionClient.publicKey.x963Representation, clientNonce: sessionClientNonce)
        let accept = LANCrypto.sessionAcceptTranscript(hello: hello, serverKey: sessionServer.publicKey.x963Representation, sessionId: sessionId)
        let keys = LANCrypto.sessionKeys(sharedSecret: sessionSecret, pairKey: pairKey, acceptTranscript: accept)
        let session = LANTestPhone.Session(id: sessionId, keys: keys)

        // --- Requêtes : un envoi, une lecture, une route inconnue au plus grand compteur.
        let note = """
        {"archived":false,"content":"Courses : pain, café ☕","createdAt":"2026-12-01T10:00:00.000Z",\
        "deletedAt":null,"isDeleted":false,"isPinned":true,"keyword":"","lastModifiedByDeviceId":"\(phone.deviceId)",\
        "position":3,"schemaVersion":1,"shelf":"Maison","shelfUpdatedAt":"2026-12-01T10:06:00.000Z",\
        "title":"Courses","updatedAt":"2026-12-01T10:05:30.250Z","uuid":"0b6e1d3c-aaaa-4bbb-8ccc-444455556666"}
        """
        let requests: [(UInt64, String, String, String)] = [
            (1, "PUT", "/notes/0b6e1d3c-aaaa-4bbb-8ccc-444455556666", note),
            (2, "GET", "/notes", ""),
            (LANProtocol.maxCounter, "GET", "/inconnu", "")
        ]
        var calls: [[String: Any]] = []
        for (counter, method, path, body) in requests {
            let request = try LANTestPhone.sealedRequest(session, counter: counter, method: method, path: path, body: Data(body.utf8))
            let response = router.handle(request)
            guard response.status == 200 else { throw LANCrypto.Failure.authentication }
            let opened = try LANTestPhone.openResponse(response, session: session, counter: counter)
            calls.append([
                "counter": NSNumber(value: counter), "method": method, "path": path, "body": body,
                "sealedRequest": request.body.base64EncodedString(),
                "status": opened.status, "responseBody": String(decoding: opened.body, as: UTF8.self),
                "sealedResponse": response.body.base64EncodedString()
            ])
        }

        return [
            "protocol": LANProtocol.name,
            "about": "Test vectors for the AlphaNote Wi-Fi sync protocol v2 (docs/SYNC-LAN.md). Read by LANSyncVectorTests.swift and LanSyncVectorTest.kt. Every key here is a public test value derived from a fixed phrase; none protects anything.",
            "pairing": [
                "code": code, "codeAsTyped": codeAsTyped,
                "deviceId": phone.deviceId, "deviceName": phone.deviceName,
                "clientPrivateKey": LANCrypto.hex(pairClient.rawRepresentation),
                "clientKey": pairClient.publicKey.x963Representation.base64EncodedString(),
                "clientNonce": pairClientNonce.base64EncodedString(),
                "serverPrivateKey": LANCrypto.hex(pairServer.rawRepresentation),
                "serverKey": pairServer.publicKey.x963Representation.base64EncodedString(),
                "serverNonce": pairServerNonce.base64EncodedString(),
                "serverId": serverId, "serverName": serverName,
                "expected": [
                    "codeKey": LANCrypto.hex(LANCrypto.codeKey(code: code)),
                    "requestTag": pairBody["tag"] as? String ?? "",
                    "sharedSecret": LANCrypto.hex(pairSecret),
                    "pairKey": LANCrypto.hex(pairKey),
                    "responseTag": pairObject["tag"] as? String ?? ""
                ]
            ],
            "session": [
                "clientPrivateKey": LANCrypto.hex(sessionClient.rawRepresentation),
                "clientKey": sessionClient.publicKey.x963Representation.base64EncodedString(),
                "clientNonce": sessionClientNonce.base64EncodedString(),
                "serverPrivateKey": LANCrypto.hex(sessionServer.rawRepresentation),
                "serverKey": sessionServer.publicKey.x963Representation.base64EncodedString(),
                "sessionId": LANCrypto.hex(sessionId),
                "expected": [
                    "helloTag": helloBody["tag"] as? String ?? "",
                    "sharedSecret": LANCrypto.hex(sessionSecret),
                    "clientToServerKey": LANCrypto.hex(keys.clientToServer),
                    "serverToClientKey": LANCrypto.hex(keys.serverToClient),
                    "responseTag": helloObject["tag"] as? String ?? ""
                ]
            ],
            "calls": calls
        ]
    }

    /// Hors du cours normal des tests : écrit le fichier régénéré dans le dossier temporaire.
    func testWriteVectorsWhenAsked() throws {
        guard ProcessInfo.processInfo.environment["ALPHANOTE_WRITE_LAN_VECTORS"] == "1" else { return }
        let data = try JSONSerialization.data(withJSONObject: try Self.generate(), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("lan-sync-v2.json")
        try (data + Data("\n".utf8)).write(to: target)
        print("VECTEURS ÉCRITS : \(target.path)")
    }
}
