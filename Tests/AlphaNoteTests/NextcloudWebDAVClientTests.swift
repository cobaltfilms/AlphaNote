import XCTest
@testable import AlphaNote

/// Faux serveur WebDAV derrière `URLProtocol` : la session du client lui
/// passe chaque requête, rien ne sort sur le réseau. Il note les requêtes
/// (méthode et chemin) et répond selon que le dossier des notes existe.
final class FakeWebDAVProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var log: [String] = []
    private static var notesFolderExists = false

    static func reset(notesFolderExists exists: Bool) {
        lock.lock(); defer { lock.unlock() }
        log = []
        notesFolderExists = exists
    }

    static var requests: [String] {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        let (status, body): (Int, String) = Self.answer(method: method, path: path)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func answer(method: String, path: String) -> (Int, String) {
        lock.lock(); defer { lock.unlock() }
        log.append("\(method) \(path)")
        switch method {
        case "PROPFIND" where path.hasSuffix("/AlphaNote/notes"):
            guard notesFolderExists else { return (404, "") }
            return (207, """
            <?xml version="1.0"?>
            <d:multistatus xmlns:d="DAV:">
              <d:response><d:href>/remote.php/dav/files/test/AlphaNote/notes/</d:href><d:propstat><d:prop><d:getetag>"d1"</d:getetag></d:prop></d:propstat></d:response>
              <d:response><d:href>/remote.php/dav/files/test/AlphaNote/notes/note-1.json</d:href><d:propstat><d:prop><d:getetag>"e1"</d:getetag></d:prop></d:propstat></d:response>
            </d:multistatus>
            """)
        case "MKCOL":
            if path.hasSuffix("/AlphaNote/notes") { notesFolderExists = true }
            return (201, "")
        default:
            return (404, "")
        }
    }
}

/// Le client WebDAV lui-même (w1-s7, même cas qu'Android
/// NextcloudWebDavClientTest.createsTheFoldersOnlyWhenTheNotesFolderIsMissing) :
/// une synchro ordinaire ne coûte qu'un PROPFIND ; les dossiers ne sont créés
/// (MKCOL) qu'après un 404, sur un serveur neuf.
final class NextcloudWebDAVClientTests: XCTestCase {
    private func client() throws -> NextcloudWebDAVClient {
        try NextcloudWebDAVClient(serverURL: "https://cloud.example.invalid", username: "test", password: "mot-de-passe-de-test",
                                  protocolClasses: [FakeWebDAVProtocol.self])
    }

    func testFoldersAreCreatedOnlyWhenTheNotesFolderIsMissing() async throws {
        FakeWebDAVProtocol.reset(notesFolderExists: false)
        let fresh = try client()
        defer { fresh.finishTasksAndInvalidate() }
        let none = try await fresh.listNotes()
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(FakeWebDAVProtocol.requests, [
            "PROPFIND /remote.php/dav/files/test/AlphaNote/notes",
            "MKCOL /remote.php/dav/files/test/AlphaNote",
            "MKCOL /remote.php/dav/files/test/AlphaNote/notes"
        ])

        FakeWebDAVProtocol.reset(notesFolderExists: true)
        let entries = try await fresh.listNotes()
        XCTAssertEqual(entries.map(\.etag), ["\"e1\""])
        XCTAssertEqual(FakeWebDAVProtocol.requests, ["PROPFIND /remote.php/dav/files/test/AlphaNote/notes"], "pas de MKCOL")

        // Le test de connexion n'est qu'une liste.
        FakeWebDAVProtocol.reset(notesFolderExists: true)
        try await fresh.testConnection()
        XCTAssertEqual(FakeWebDAVProtocol.requests, ["PROPFIND /remote.php/dav/files/test/AlphaNote/notes"])
    }
}
