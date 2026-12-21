import XCTest
@testable import AlphaNote

/// Logique partagée macOS / iOS : résultats math en ligne, règles de l'éditeur,
/// images jointes (même format qu'Android).
final class SharedCoreTests: XCTestCase {

    // MARK: - MathInlineApplier

    func testInlineResultReplacesOnlyTheTail() {
        let document = MathDocumentEvaluator()
        let content = "math\na: 5\na * 2 ="
        let edits = MathInlineApplier.edits(for: content, caret: nil, evaluator: document)
        let result = MathInlineApplier.apply(edits, to: content)
        XCTAssertEqual(result, "math\na: 5\na * 2 = 10")
    }

    func testInlineResultWaitsWhileCaretIsInsideTheResult() {
        let document = MathDocumentEvaluator()
        let content = "math\n2 + 2 = 9"
        let caret = (content as NSString).length // au bout de « 9 »
        XCTAssertTrue(MathInlineApplier.edits(for: content, caret: caret, evaluator: document).isEmpty)
        XCTAssertFalse(MathInlineApplier.edits(for: content, caret: nil, evaluator: document).isEmpty)
    }

    func testCaretMovesWithEditsBeforeIt() {
        let edits = [MathInlineApplier.Edit(range: NSRange(location: 3, length: 0), replacement: " 10")]
        XCTAssertEqual(MathInlineApplier.adjustedCaret(10, after: edits), 13)
        XCTAssertEqual(MathInlineApplier.adjustedCaret(2, after: edits), 2)
    }

    // MARK: - EditorTextRules

    func testToggleListLineAddsAndRemovesTrigger() {
        XCTAssertEqual(EditorTextRules.toggledListLine("- pain", trigger: "/x"), "- pain /x")
        XCTAssertEqual(EditorTextRules.toggledListLine("- pain /x  ", trigger: "/x"), "- pain")
        XCTAssertEqual(EditorTextRules.toggledListLine("lait", trigger: ""), "lait /x")
    }

    func testBulletRules() {
        XCTAssertEqual(EditorTextRules.bulletMarker(in: "  - pain"), "  - ")
        XCTAssertNil(EditorTextRules.bulletMarker(in: "pain"))
        XCTAssertTrue(EditorTextRules.isEmptyBullet("- "))
        XCTAssertFalse(EditorTextRules.isEmptyBullet("- pain"))
    }

    /// Une case seulement pour un élément de liste : ni titre, ni commentaire, ni
    /// en-tête, ni ligne de rappel, de thème ou de pièce jointe (editor-A1,
    /// editor-11). Même table qu'Android (EditorDecorationsTest).
    func testListItemPredicate() {
        for item in ["- pain", "lait", "  * beurre /x", "rappel demain matin", "théière", "list"] {
            XCTAssertTrue(EditorTextRules.isListItem(item), item)
        }
        for other in ["", "  \t", "\r", "# Rayon frais", "## Boissons", "// à vérifier",
                      "rappel 2026-12-21 09:00 : notification", "  Rappel 2026-12-21 09:00 : notification, sonnerie",
                      "thème : Maison", "Thème: Maison", "![image](att:a.jpg)", "  ![audio](att:b.m4a)\r"] {
            XCTAssertFalse(EditorTextRules.isListItem(other), other)
        }
        XCTAssertFalse(EditorTextRules.isListItem("list: Courses", isFirstLine: true))
        XCTAssertFalse(EditorTextRules.isListItem("list\r", isFirstLine: true))
        XCTAssertTrue(EditorTextRules.isListItem("photo ![image](att:a.jpg) du devis"), "une référence dans du texte est du texte")
    }

    /// La coloration math en une passe (w5-p1) donne caractère pour caractère les
    /// couleurs de l'ancienne boucle (chaque motif, ligne par ligne, chaque variable).
    func testMathHighlighterMatchesTheLineByLineColours() {
        let text = "math\nprix ht : 12 eur\ntva : 21\n// prix ht 5 kg\nprix ht * tva / 100 = 2,52 eur\n\n"
            + "🍕 prix htx 3 km + Prix HT\r\ntaux_2 : 0,5 h\ntaux_2*3 min = 1,5 h\nprix ht prix ht\nfin"
        let ns = text as NSString
        var lines: [NSRange] = []
        var location = 0
        let all = text.components(separatedBy: .newlines)
        for (index, line) in all.enumerated() {
            let range = NSRange(location: location, length: (line as NSString).length)
            location += range.length + (index < all.count - 1 ? 1 : 0)
            if index > 0, !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { lines.append(range) }
        }
        let names = MathDocumentEvaluator().variableNames(in: text)
        XCTAssertEqual(names, ["prix ht", "tva", "taux_2"])

        var expected = [Int](repeating: 0, count: ns.length)
        func paint(_ regex: NSRegularExpression?, _ colour: Int) {
            guard let regex else { return }
            for line in lines {
                for match in regex.matches(in: text, range: line) {
                    for offset in match.range.location..<NSMaxRange(match.range) { expected[offset] = colour }
                }
            }
        }
        paint(EditorTextRules.numberRegex, 1)
        paint(EditorTextRules.unitRegex, 2)
        for name in names { paint(EditorTextRules.variableRegex(name), 3) }

        var highlighter = MathHighlighter()
        for _ in 0..<2 { // la seconde passe reprend les motifs gardés
            let found = highlighter.highlights(in: text, lines: lines, variableNames: names)
            var actual = [Int](repeating: 0, count: ns.length)
            for (ranges, colour) in [(found.numbers, 1), (found.units, 2), (found.variables, 3)] {
                for range in ranges { for offset in range.location..<NSMaxRange(range) { actual[offset] = colour } }
            }
            XCTAssertEqual(actual, expected)
        }
        XCTAssertTrue(expected.contains(3) && expected.contains(2) && expected.contains(1))
        XCTAssertTrue(highlighter.highlights(in: text, lines: [], variableNames: names).variables.isEmpty)
    }

    /// Cases du mode liste, mêmes cas qu'Android (docs/vectors/list-items.json) :
    /// un rappel qu'une ancienne version a coché (« … /x ») garde une case cochée
    /// pour qu'on puisse le décocher ; un rappel intact n'en a pas (w5-p4).
    func testListItemVectors() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/list-items.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        var failures: [String] = []
        for item in cases {
            let name = item["name"] as? String ?? ""
            let line = item["line"] as? String ?? ""
            let trigger = item["trigger"] as? String ?? ""
            let isItem = EditorTextRules.isListItem(line, isFirstLine: item["firstLine"] as? Bool ?? false, trigger: trigger)
            if isItem != (item["item"] as? Bool) { failures.append("\(name) : case \(isItem)") }
            guard isItem else { continue }
            let checked = EditorTextRules.isChecked(line.trimmingCharacters(in: .whitespaces), trigger: trigger.isEmpty ? "/x" : trigger)
            if checked != (item["checked"] as? Bool) { failures.append("\(name) : cochée \(checked)") }
            let toggled = EditorTextRules.toggledListLine(line, trigger: trigger)
            if toggled != item["toggled"] as? String { failures.append("\(name) : obtenu \(toggled.debugDescription)") }
        }
        XCTAssertGreaterThanOrEqual(cases.count, 15)
        XCTAssertEqual(failures, [])
    }

    /// Clavier selon le mode (editor-8) : même table qu'Android (EditorDecorationsTest).
    func testKeyboardFollowsTheMode() {
        XCTAssertEqual(Set(NoteMode.allCases.filter(EditorTextRules.usesAutocorrection)), [.plain, .list])
        XCTAssertEqual(Set(NoteMode.allCases.filter { !EditorTextRules.usesAutoCapitalization($0) }), [.math, .code])
    }

    func testModeDetection() {
        XCTAssertEqual(EditorTextRules.detectMode(in: "list: Courses\n- pain"), .list)
        XCTAssertEqual(EditorTextRules.detectMode(in: "math\n1+1="), .math)
        XCTAssertEqual(EditorTextRules.detectMode(in: "Bonjour"), .plain)
        XCTAssertTrue(EditorTextRules.isModeHeader("timer: Thé"))
    }

    // MARK: - NoteAttachments (mêmes cas qu'Android NoteAttachmentsTest)

    func testMarkdownRoundTripsThroughNames() {
        let content = "Recette\n" + NoteAttachments.markdown("a1b2.jpg") + "\nÉtapes"
        XCTAssertEqual(NoteAttachments.names(in: content), ["a1b2.jpg"])
    }

    func testNamesKeepOrderOfAppearance() {
        let content = "\(NoteAttachments.markdown("first.jpg"))\ntexte\n\(NoteAttachments.markdown("second.jpg"))"
        XCTAssertEqual(NoteAttachments.names(in: content), ["first.jpg", "second.jpg"])
    }

    func testOrdinaryMarkdownLinksAreNotImages() {
        XCTAssertEqual(NoteAttachments.names(in: "[lien](https://example.com/att:x.jpg)"), [])
    }

    func testShareTextDropsImageLinesOnly() {
        let content = "liste\n\(NoteAttachments.markdown("x.jpg"))\n- pain\n"
        XCTAssertEqual(NoteAttachments.textWithoutImages(content), "liste\n- pain")
    }

    func testNormalizedJPEGRejectsNonImages() {
        XCTAssertNil(NoteAttachments.normalizedJPEG(from: Data("pas une image".utf8)))
    }

    // MARK: - Images cachées dans l'éditeur (même règle qu'Android)

    func testEditorTextHidesImageReferencesAndRoundTrips() {
        let refs = "x\n" + NoteAttachments.markdown("a1.jpg") + "\n" + NoteAttachments.markdown("b2.jpg")
        XCTAssertEqual(NoteAttachments.visibleText("A\n" + NoteAttachments.markdown("a1.jpg") + "\nB"), "A\nB")
        for typed in ["", "A", "A\n", "A\n\n", "list: Courses\n- pain\n"] {
            let stored = NoteAttachments.withImages(typed, content: refs)
            XCTAssertEqual(NoteAttachments.visibleText(stored), typed)
            XCTAssertEqual(NoteAttachments.names(in: stored), ["a1.jpg", "b2.jpg"])
        }
        XCTAssertEqual(NoteAttachments.withImages("A\n", content: "A\n"), "A\n")
    }

    /// Une référence au milieu d'une ligne de texte (tapée après l'image sur un
    /// ancien Mac, ou collée) n'est que du texte : elle n'est plus recopiée en fin
    /// de note à chaque frappe (editor-2), ni montrée dans la galerie, ni ajoutée
    /// une fois de plus avec une note vocale, et retirer l'image laisse ce texte
    /// (editor-A3). Mêmes cas qu'Android (NoteAttachmentsTextTest).
    func testInlineReferenceIsTextNotAnAttachment() {
        var content = "x ![image](att:a.jpg)"
        for _ in 0..<3 {
            content = NoteAttachments.withImages(NoteAttachments.visibleText(content) + "!", content: content)
        }
        XCTAssertEqual(content, "x ![image](att:a.jpg)!!!")
        XCTAssertEqual(NoteAttachments.names(in: content), ["a.jpg"], "le fichier reste cité (synchro, suppression)")
        XCTAssertEqual(NoteAttachments.imageNames(in: content), [])
        XCTAssertEqual(NoteAttachments.addingVoiceNote(to: "photo ![image](att:a.jpg) devis", audioName: "v.m4a", transcript: ""),
                       "photo ![image](att:a.jpg) devis\n![audio](att:v.m4a)")
        XCTAssertEqual(NoteAttachments.removingReference("a.jpg", from: "photo ![image](att:a.jpg) devis\n![image](att:a.jpg)"),
                       "photo ![image](att:a.jpg) devis")
    }

    /// Une note déjà gonflée par l'ancienne recopie retrouve une seule ligne par
    /// pièce jointe à la frappe suivante.
    func testRepeatedAttachmentLinesCollapseToOne() {
        let bloated = "x ![image](att:a.jpg)\n![image](att:a.jpg)\n![image](att:a.jpg)\n![image](att:b.jpg)"
        XCTAssertEqual(NoteAttachments.imageNames(in: bloated), ["a.jpg", "b.jpg"])
        XCTAssertEqual(NoteAttachments.withImages(NoteAttachments.visibleText(bloated), content: bloated),
                       "x ![image](att:a.jpg)\n![image](att:a.jpg)\n![image](att:b.jpg)")
    }

    /// Fin de ligne Windows (note importée) : la ligne de référence reste une
    /// pièce jointe, cachée et gardée, comme sur Android.
    func testAttachmentLineWithWindowsLineEnding() {
        let content = "A\r\n![image](att:a.jpg)\r\nB"
        XCTAssertTrue(NoteAttachments.isImageLine("![image](att:a.jpg)\r"))
        XCTAssertEqual(NoteAttachments.visibleText(content), "A\r\nB")
        XCTAssertEqual(NoteAttachments.imageNames(in: content), ["a.jpg"])
        XCTAssertEqual(NoteAttachments.withImages(NoteAttachments.visibleText(content), content: content), "A\r\nB\n![image](att:a.jpg)")
    }

    // MARK: - Nextcloud : jamais en clair

    /// Identifiants Basic et notes ne partent jamais en http://, sauf vers la
    /// boucle locale (serveur de test sur l'appareil).
    func testNextcloudOverHttpIsRefusedExceptLoopback() throws {
        for refused in ["http://cloud.example.com", "HTTP://cloud.example.com/nextcloud", "http://192.168.1.10", "http://[fd00::1]"] {
            XCTAssertTrue(NextcloudWebDAVClient.refusesCleartext(refused), refused)
            XCTAssertThrowsError(try NextcloudWebDAVClient(serverURL: refused, username: "paul", password: "secret"), refused) {
                guard case .insecureServerURL = $0 as? NextcloudClientError else { return XCTFail("\($0)") }
            }
        }
        for accepted in ["https://cloud.example.com", "http://localhost:8080", "http://127.0.0.1", "http://[::1]:8080"] {
            XCTAssertFalse(NextcloudWebDAVClient.refusesCleartext(accepted), accepted)
            XCTAssertNoThrow(try NextcloudWebDAVClient(serverURL: accepted, username: "paul", password: "secret"), accepted)
        }
        XCTAssertThrowsError(try NextcloudWebDAVClient(serverURL: "ftp://cloud.example.com", username: "p", password: "s"))
    }

    /// nextcloud-sync-18 : le mot de passe tapé dans les réglages est gardé
    /// pour le compte tel que la synchro le lit (sans espaces autour), une
    /// seule fois, et un champ vide n'efface jamais celui déjà gardé.
    func testTypedNextcloudPasswordIsKeptForTheAccountTheSyncReads() throws {
        final class MemoryPasswords: NextcloudPasswordStore {
            var saved: [String: String] = [:]
            var writes = 0
            func savePassword(_ password: String, serverURL: String, username: String) throws {
                writes += 1
                saved["\(username)@\(serverURL)"] = password
            }
            func readPassword(serverURL: String, username: String) throws -> String? { saved["\(username)@\(serverURL)"] }
        }
        let store = MemoryPasswords()
        XCTAssertTrue(try NextcloudPasswordField.persist("mdp-app", serverURL: " https://cloud.example.invalid ", username: "moi\n", in: store))
        XCTAssertEqual(try NextcloudPasswordField.stored(serverURL: "https://cloud.example.invalid", username: "moi", in: store), "mdp-app")
        XCTAssertFalse(try NextcloudPasswordField.persist("mdp-app", serverURL: "https://cloud.example.invalid", username: "moi", in: store), "déjà gardé")
        XCTAssertFalse(try NextcloudPasswordField.persist("", serverURL: "https://cloud.example.invalid", username: "moi", in: store))
        XCTAssertFalse(try NextcloudPasswordField.persist("autre", serverURL: "", username: "moi", in: store))
        XCTAssertEqual(store.writes, 1)
        XCTAssertEqual(try NextcloudPasswordField.stored(serverURL: "https://cloud.example.invalid", username: "moi", in: store), "mdp-app")
        XCTAssertNil(try NextcloudPasswordField.stored(serverURL: "https://cloud.example.invalid", username: "", in: store))
    }

    /// w5-a6 : l'enregistrement automatique (page quittée, synchro activée) ne
    /// range jamais un mot de passe sous un autre compte que celui pour lequel
    /// il a été tapé, ni sous un serveur ou un identifiant en cours de saisie.
    /// Même scénario que NextcloudPasswordFieldTest.kt (Android).
    func testAutomaticSaveKeepsThePasswordWithTheAccountItWasTypedFor() throws {
        final class MemoryPasswords: NextcloudPasswordStore {
            var saved: [String: String] = [:]
            func savePassword(_ password: String, serverURL: String, username: String) throws {
                saved["\(username)@\(serverURL)"] = password
            }
            func readPassword(serverURL: String, username: String) throws -> String? { saved["\(username)@\(serverURL)"] }
        }
        typealias Account = NextcloudPasswordField.Account
        let first = Account(serverURL: "https://cloud.example.invalid", username: "moi")
        let other = Account(serverURL: "https://autre.example.invalid", username: "moi")
        let halfTyped = Account(serverURL: "https://aut", username: "")
        let empty = Account(serverURL: "", username: " ")

        // Tapé pour le premier compte, puis le serveur a changé : gardé pour le premier, rien pour l'autre.
        let store = MemoryPasswords()
        let target = try XCTUnwrap(NextcloudPasswordField.accountForAutomaticSave(typedFor: first, current: other))
        XCTAssertTrue(try NextcloudPasswordField.persist("mdp-app", serverURL: target.serverURL, username: target.username, in: store))
        XCTAssertEqual(store.saved, ["moi@https://cloud.example.invalid": "mdp-app"])
        // Serveur en cours de saisie à la sortie : le compte complet d'avant, pas le serveur à moitié tapé.
        XCTAssertEqual(NextcloudPasswordField.accountForAutomaticSave(typedFor: first, current: halfTyped), first)
        // Montré depuis le trousseau (pas tapé) : jamais réécrit sous un autre compte.
        XCTAssertNil(NextcloudPasswordField.accountForAutomaticSave(typedFor: nil, current: other))
        // Tapé avant le serveur et l'identifiant : gardé pour le compte rempli ensuite.
        XCTAssertEqual(NextcloudPasswordField.accountForAutomaticSave(typedFor: empty, current: other), other)
        XCTAssertNil(NextcloudPasswordField.accountForAutomaticSave(typedFor: empty, current: halfTyped))
        // Serveur et identifiant lus comme la synchro (sans espaces autour).
        XCTAssertEqual(Account(serverURL: " https://cloud.example.invalid ", username: "moi\n"), first)
    }
}
