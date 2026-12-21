import Combine
import CryptoKit
import XCTest
@testable import AlphaNote

/// Notes sécurisées : format d'enveloppe (partagé avec Android) et coffre.
final class VaultTests: XCTestCase {
    private let salt = Data(1...16)
    private let nonceBytes = Data(repeating: 0xA0, count: 12)

    func testSealOpenRoundTripKeepsTextExactly() throws {
        let key = VaultEnvelope.deriveKey(password: "correct horse", salt: salt)
        for content in ["vault: Jetons\nCF: abc\n", "vault", "vault: X\n", "vault: Clés\n\n  indenté\nfin"] {
            let sealed = try VaultEnvelope.seal(content, key: key, salt: salt)
            XCTAssertTrue(sealed.hasPrefix(VaultEnvelope.split(content).header + "\n" + VaultEnvelope.prefix), sealed)
            XCTAssertFalse(sealed.contains("abc"))
            XCTAssertEqual(try VaultEnvelope.open(sealed, key: key), content)
        }
    }

    func testWrongPasswordIsRejected() throws {
        let sealed = try VaultEnvelope.seal("vault: A\nsecret", key: VaultEnvelope.deriveKey(password: "correct horse", salt: salt), salt: salt)
        XCTAssertThrowsError(try VaultEnvelope.open(sealed, key: VaultEnvelope.deriveKey(password: "wrong horse", salt: salt))) {
            XCTAssertEqual($0 as? VaultEnvelope.Failure, .wrongKey)
        }
    }

    func testTamperedCiphertextIsRejected() throws {
        let key = VaultEnvelope.deriveKey(password: "correct horse", salt: salt)
        let sealed = try VaultEnvelope.seal("vault: A\nsecret", key: key, salt: salt)
        // Un caractère au milieu du chiffré (le dernier peut ne porter que des
        // bits de remplissage base64).
        var characters = Array(sealed)
        let middle = characters.count - 20
        characters[middle] = characters[middle] == "A" ? "B" : "A"
        XCTAssertThrowsError(try VaultEnvelope.open(String(characters), key: key))
    }

    /// Vecteur figé : VaultEnvelopeTest.kt (Android) attend la même chaîne.
    func testKnownVectorMatchesAndroid() throws {
        let key = VaultEnvelope.deriveKey(password: "correct horse", salt: salt)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealed = try VaultEnvelope.seal("vault: Test\nmot de passe : é1", key: key, salt: salt, nonce: nonce)
        XCTAssertEqual(sealed, Self.knownVector)
        XCTAssertEqual(try VaultEnvelope.open(Self.knownVector, key: key), "vault: Test\nmot de passe : é1")
    }

    static let knownVector = "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgcVqJJRyNtY6SrGhcHrIrn-vtCtYcRbzau0G83lB4PPgOyZc"

    // MARK: - Vecteurs partagés avec Android (VaultEnvelopeTest.kt, mêmes chaînes)

    /// Contenu → enveloppe (mot de passe « correct horse », sel 1…16, nonce 0xA0 × 12).
    /// La ligne de titre s'arrête à la première fin de ligne, quelle qu'elle
    /// soit ; tout le reste, fin de ligne comprise, est chiffré.
    static let sharedVectors: [(content: String, sealed: String)] = [
        ("vault: Test\nmot de passe : é1", knownVector),
        ("vault: Test\r\nligne 1\r\nligne 2\r\n",
         "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgdj2KOFuHtY7TwBFDEvV_2gh2NtZBwjhX9LvM2oJDGtHzy_zV"),
        ("vault: Test\rligne 1\rligne 2",
         "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgdluPNlKM8J_voXJIFfcxjZ5gYMvG3Afdh5SQBC9wuCA"),
        ("vault: Test\u{2028}ligne",
         "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgmbdOPVWOvssX8DGLI5q5cxzfWvuHdr3D"),
        ("vault", "vault\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCg1U_d-SDIa0SNPXditmmuGw"),
        ("vault\n", "vault\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgceJjmoZXDzyqhAYIrmiMzbU"),
        ("vault: Clés 🔐\u{2029}a\u{85}b\u{0B}c\u{0C}d",
         "vault: Clés 🔐\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgmbdPMP5ssqWBwX-C5tKh1xMj6a2ljz_makh8"),
    ]

    /// Enveloppes écrites par les versions ≤ 0.6.2 pour des fins de ligne autres
    /// que LF : toujours lisibles, puis rescellées au format actuel.
    static let legacyVectors: [(content: String, sealed: String)] = [
        // macOS : tout le texte restait sur la ligne de titre, en clair.
        ("vault: Test\r\nligne 1\r\nligne 2\r\n",
         "vault: Test\r\nligne 1\r\nligne 2\r\n\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCg1U_d-SDIa0SNPXditmmuGw"),
        // Android : un CR restait en fin de titre ; macOS ≤ 0.6.2 ne la relit pas.
        ("vault: Test\r\nligne 1\r\nligne 2\r\n",
         "vault: Test\r\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgcVuPNlKM8J_vx3dGHPx0nxpJMZnPw_jU_Sn9iSixXu5EIWg"),
        // Les deux : U+2028 n'était pas une fin de ligne, le texte restait en clair.
        ("vault: Test\u{2028}ligne",
         "vault: Test\u{2028}ligne\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCg1U_d-SDIa0SNPXditmmuGw"),
    ]

    /// Refusées des deux côtés : texte clair avant l'enveloppe, champs non
    /// canoniques (signe, zéro en tête, chiffres non ASCII, itérations hors
    /// bornes, autre alphabet base64, remplissage, bits de remplissage, blanc).
    static let rejectedVectors: [String] = {
        let token = "ANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgcVqJJRyNtY6SrGhcHrIrn-vtCtYcRbzau0G83lB4PPgOyZc"
        let salt = "AQIDBAUGBwgJCgsMDQ4PEA", sealed = "oKCgoKCgoKCgoKCgcVqJJRyNtY6SrGhcHrIrn-vtCtYcRbzau0G83lB4PPgOyZc"
        return [
            "vault: Test\nclair\n" + token,
            "vault: Test " + token,
            "vault: Test\nANVAULT1.\(salt).+600000.\(sealed)",
            "vault: Test\nANVAULT1.\(salt).0600000.\(sealed)",
            "vault: Test\nANVAULT1.\(salt).\u{666}\u{660}\u{660}\u{660}\u{660}\u{660}.\(sealed)",
            "vault: Test\nANVAULT1.\(salt).99999999999.\(sealed)",
            "vault: Test\nANVAULT1.\(salt)==.600000.\(sealed)",
            "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEB.600000.\(sealed)",
            "vault: Test\nANVAULT1.\(salt).600000.oKCgoKCgoKCgoKCgcVqJJRyNtY6SrGhcHrIrn+vtCtYcRbzau0G83lB4PPgOyZc",
            "vault: Test\nANVAULT1.\(salt).600000.oKCgoKCgoKCgoKCgcVqJJRyNtY6S rGhcHrIrn-vtCtYcRbzau0G83lB4PPgOyZc",
            "vault: Test\nANVAULT1.\(salt).600000",
        ]
    }()

    /// Tolérées des deux côtés (comme avant) : blancs autour de l'enveloppe,
    /// lignes vides entre le titre et elle.
    static let toleratedVectors: [String] = [
        knownVector + "\n",
        knownVector.replacingOccurrences(of: "\nANVAULT1", with: "\n \tANVAULT1") + " \t\r\n",
        knownVector.replacingOccurrences(of: "\nANVAULT1", with: "\n\n\nANVAULT1"),
    ]

    func testSharedVectorsSealIdenticallyOnBothPlatforms() throws {
        let key = VaultEnvelope.deriveKey(password: "correct horse", salt: salt)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        for (content, expected) in Self.sharedVectors {
            XCTAssertEqual(try VaultEnvelope.seal(content, key: key, salt: salt, nonce: nonce), expected, content.debugDescription)
            XCTAssertEqual(try VaultEnvelope.open(expected, key: key), content, content.debugDescription)
            XCTAssertFalse(VaultEnvelope.needsResealing(expected), content.debugDescription)
            // Rien du corps sur la ligne de titre, quelle que soit la fin de ligne.
            let firstLine = String(expected.unicodeScalars.prefix { $0 != "\n" }.map(Character.init))
            XCTAssertFalse(firstLine.contains("ligne") || firstLine.unicodeScalars.contains(where: VaultEnvelope.isLineTerminator),
                           content.debugDescription)
        }
    }

    func testLegacyEnvelopesStillOpenAndAreResealed() throws {
        let key = VaultEnvelope.deriveKey(password: "correct horse", salt: salt)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        for (content, legacy) in Self.legacyVectors {
            XCTAssertTrue(VaultEnvelope.isSealed(legacy), legacy.debugDescription)
            XCTAssertEqual(try VaultEnvelope.open(legacy, key: key), content, legacy.debugDescription)
            XCTAssertTrue(VaultEnvelope.needsResealing(legacy), legacy.debugDescription)
            let resealed = try VaultEnvelope.seal(try VaultEnvelope.open(legacy, key: key), key: key, salt: salt, nonce: nonce)
            XCTAssertEqual(resealed, Self.sharedVectors.first { $0.content == content }?.sealed, legacy.debugDescription)
        }
    }

    func testMalformedEnvelopesAreRejectedLikeOnAndroid() throws {
        let key = VaultEnvelope.deriveKey(password: "correct horse", salt: salt)
        for forged in Self.rejectedVectors {
            XCTAssertNil(VaultEnvelope.parse(forged), forged.debugDescription)
        }
        for tolerated in Self.toleratedVectors {
            XCTAssertEqual(try VaultEnvelope.open(tolerated, key: key), "vault: Test\nmot de passe : é1", tolerated.debugDescription)
        }
    }

    func testNotesKnowTheyAreVault() {
        var note = Note(content: "vault: Jetons\nabc")
        XCTAssertTrue(note.isVault)
        XCTAssertEqual(note.effectiveTitle, "Jetons")
        note.content = "vaul: Jetons\n" + VaultEnvelope.prefix + "x.600000.y"
        note.detectKeyword()
        XCTAssertFalse(note.isVault, "enveloppe invalide : pas une note scellée")
        XCTAssertFalse(NoteMode.routable.contains(.vault))
    }

    /// Le nombre d'itérations voyage dans la note synchronisée : hors de
    /// 100 000…5 000 000 (ou trop grand pour un entier), l'enveloppe est refusée
    /// au lieu de figer l'appareil ou de planter dans PBKDF2.
    func testIterationCountOutsideBoundsIsRejected() throws {
        let key = VaultEnvelope.deriveKey(password: "correct horse", salt: salt)
        let sealed = try VaultEnvelope.seal("vault: A\nsecret", key: key, salt: salt)
        let standard = "." + String(VaultEnvelope.iterations) + "."
        XCTAssertNotNil(VaultEnvelope.parse(sealed))
        for iterations in ["99999", "5000001", "4294967297", "99999999999999999999", "-600000", "0"] {
            let forged = sealed.replacingOccurrences(of: standard, with: "." + iterations + ".")
            XCTAssertNotEqual(forged, sealed)
            XCTAssertNil(VaultEnvelope.parse(forged), iterations)
        }
        for iterations in ["100000", "5000000"] {
            let edge = sealed.replacingOccurrences(of: standard, with: "." + iterations + ".")
            XCTAssertEqual(VaultEnvelope.parse(edge)?.iterations, Int(iterations))
        }
    }

    // MARK: - Coffre

    /// Une note reçue avec le même sel mais d'autres itérations : sa clé est
    /// dérivée à part, et les notes scellées ensuite gardent la clé à 600 000.
    @MainActor
    func testKeyCacheIsKeyedBySaltAndIterations() throws {
        let keyring = VaultKeyring(defaults: UserDefaults(suiteName: "vault-iter-\(UUID().uuidString)")!, storesSecrets: false)
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let first = try XCTUnwrap(keyring.seal("vault: A\nsecret"))
        let primarySalt = try XCTUnwrap(VaultEnvelope.parse(first)).salt

        let fewer = VaultEnvelope.deriveKey(password: "correct horse", salt: primarySalt, iterations: 100_000)
        let received = try VaultEnvelope.seal("vault: B\nreçue", key: fewer, salt: primarySalt, iterations: 100_000)
        XCTAssertEqual(keyring.open(received), "vault: B\nreçue")

        let next = try XCTUnwrap(keyring.seal("vault: C\nencore"))
        XCTAssertEqual(VaultEnvelope.parse(next)?.iterations, VaultEnvelope.iterations)
        let standardKey = VaultEnvelope.deriveKey(password: "correct horse", salt: primarySalt)
        XCTAssertEqual(try VaultEnvelope.open(next, key: standardKey), "vault: C\nencore")
        XCTAssertEqual(keyring.open(first), "vault: A\nsecret")
    }

    @MainActor
    func testKeyringSealsOnlyWhenUnlocked() throws {
        let defaults = UserDefaults(suiteName: "vault-test-\(UUID().uuidString)")!
        let keyring = VaultKeyring(defaults: defaults, storesSecrets: false)
        XCTAssertNil(keyring.seal("vault\nx"))
        XCTAssertThrowsError(try keyring.setUp(password: "court", existingSealed: []))
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let sealed = try XCTUnwrap(keyring.seal("vault: A\nsecret"))
        XCTAssertEqual(keyring.open(sealed), "vault: A\nsecret")

        keyring.lock()
        XCTAssertNil(keyring.open(sealed))
        XCTAssertThrowsError(try keyring.unlock(password: "wrong horse"))
        try keyring.unlock(password: "correct horse")
        XCTAssertEqual(keyring.open(sealed), "vault: A\nsecret")
    }

    /// Préférences perdues (réinstallation iOS, autre domaine de réglages) :
    /// le trousseau garde le mot de passe mais plus le sel. Le coffre s'ouvre
    /// et chiffre quand même, les anciennes notes restent lisibles.
    @MainActor
    func testUnlockWithoutPrimarySaltStillSeals() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "vault-nosalt-\(UUID().uuidString)"))
        let keyring = VaultKeyring(defaults: defaults, storesSecrets: false)
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let old = try XCTUnwrap(keyring.seal("vault: A\nancienne"))
        defaults.removeObject(forKey: "vaultPrimarySalt")
        keyring.lock()

        try keyring.unlock(password: "correct horse")
        let sealed = try XCTUnwrap(keyring.seal("vault: B\nnouvelle"))
        XCTAssertEqual(keyring.open(sealed), "vault: B\nnouvelle")
        XCTAssertEqual(keyring.open(old), "vault: A\nancienne")
        // Le sel choisi est gardé : les notes suivantes le reprennent.
        XCTAssertEqual(VaultEnvelope.parse(try XCTUnwrap(keyring.seal("vault\nc")))?.salt, VaultEnvelope.parse(sealed)?.salt)
    }

    /// Deuxième appareil : le mot de passe doit ouvrir les notes déjà synchronisées.
    @MainActor
    func testSetUpOnSecondDeviceChecksExistingNotes() throws {
        let first = VaultKeyring(defaults: UserDefaults(suiteName: "vault-a-\(UUID().uuidString)")!, storesSecrets: false)
        try first.setUp(password: "correct horse", existingSealed: [])
        let sealed = try XCTUnwrap(first.seal("vault: A\nsecret"))

        let second = VaultKeyring(defaults: UserDefaults(suiteName: "vault-b-\(UUID().uuidString)")!, storesSecrets: false)
        XCTAssertThrowsError(try second.setUp(password: "another one", existingSealed: [sealed]))
        try second.setUp(password: "correct horse", existingSealed: [sealed])
        XCTAssertEqual(second.open(sealed), "vault: A\nsecret")
        // Les notes écrites ensuite gardent le même sel : un seul calcul de clé.
        XCTAssertEqual(VaultEnvelope.parse(try XCTUnwrap(second.seal("vault\ny")))?.salt, VaultEnvelope.parse(sealed)?.salt)
    }

    /// Notes de deux mots de passe (A d'un appareil, B d'un autre) : A est
    /// accepté même si la première note est en B, et la note qu'il n'ouvre pas
    /// est comptée. Refus seulement s'il n'en ouvre aucune. Même cas que
    /// VaultKeyringTest.kt.
    @MainActor
    func testSetUpAcceptsThePasswordThatOpensSomeNotes() throws {
        let deviceA = VaultKeyring(defaults: UserDefaults(suiteName: "vault-a-\(UUID().uuidString)")!, storesSecrets: false)
        try deviceA.setUp(password: "correct horse", existingSealed: [])
        let sealedA = try XCTUnwrap(deviceA.seal("vault: A\nsecret A"))
        let deviceB = VaultKeyring(defaults: UserDefaults(suiteName: "vault-b-\(UUID().uuidString)")!, storesSecrets: false)
        try deviceB.setUp(password: "another horse", existingSealed: [])
        let sealedB = try XCTUnwrap(deviceB.seal("vault: B\nsecret B"))

        let third = VaultKeyring(defaults: UserDefaults(suiteName: "vault-c-\(UUID().uuidString)")!, storesSecrets: false)
        XCTAssertThrowsError(try third.setUp(password: "third horse!", existingSealed: [sealedB, sealedA]))
        XCTAssertEqual(try third.setUp(password: "correct horse", existingSealed: [sealedB, sealedA]), 1)
        XCTAssertEqual(third.open(sealedA), "vault: A\nsecret A")
        XCTAssertNil(third.open(sealedB))
        XCTAssertEqual(VaultEnvelope.parse(try XCTUnwrap(third.seal("vault\nx")))?.salt, VaultEnvelope.parse(sealedA)?.salt)
    }

    /// Le lancement ne lit plus le trousseau une fois le coffre défini (sa
    /// demande bloquait l'app) ; un trousseau qui refuse n'est pas pris pour
    /// « aucun mot de passe » ; un élément disparu ramène la mise en place.
    @MainActor
    func testKeychainIsReadOnlyToUnlock() throws {
        struct Refused: Error {}
        final class CountingStore: VaultPasswordStore {
            var password: String?
            var reads = 0
            var refuses = false
            func read() throws -> String? {
                reads += 1
                if refuses { throw Refused() }
                return password
            }
            func save(_ password: String) throws { self.password = password }
            func delete() { password = nil }
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "vault-keychain-\(UUID().uuidString)"))
        let secrets = CountingStore()
        try VaultKeyring(defaults: defaults, passwordStore: secrets).setUp(password: "correct horse", existingSealed: [])
        secrets.reads = 0

        let relaunched = VaultKeyring(defaults: defaults, passwordStore: secrets)
        XCTAssertTrue(relaunched.isConfigured)
        XCTAssertEqual(secrets.reads, 0, "le lancement a lu le trousseau")
        try relaunched.unlock(password: "correct horse")
        XCTAssertEqual(secrets.reads, 1)

        relaunched.lock()
        secrets.refuses = true
        XCTAssertThrowsError(try relaunched.unlock(password: "correct horse")) {
            XCTAssertEqual($0 as? VaultKeyring.UnlockError, .keychainUnavailable)
        }
        XCTAssertTrue(relaunched.isConfigured, "un refus du trousseau a ramené la mise en place")

        // Préférences effacées (ancienne version, autre domaine) : le trousseau
        // est lu une fois ; s'il refuse, le coffre reste supposé défini.
        let otherDomain = try XCTUnwrap(UserDefaults(suiteName: "vault-keychain-\(UUID().uuidString)"))
        XCTAssertTrue(VaultKeyring(defaults: otherDomain, passwordStore: secrets).isConfigured)
        secrets.refuses = false
        XCTAssertTrue(VaultKeyring(defaults: otherDomain, passwordStore: secrets).isConfigured)
        secrets.reads = 0
        XCTAssertTrue(VaultKeyring(defaults: otherDomain, passwordStore: secrets).isConfigured)
        XCTAssertEqual(secrets.reads, 0)

        // Élément supprimé du trousseau : la mise en place revient.
        secrets.password = nil
        XCTAssertThrowsError(try relaunched.unlock(password: "correct horse")) {
            XCTAssertEqual($0 as? VaultKeyring.UnlockError, .notConfigured)
        }
        XCTAssertFalse(relaunched.isConfigured)
    }

    /// Relire une note (chaque rafraîchissement de l'éditeur, chaque synchro)
    /// ne repousse pas la refermeture ; écrire, si. Un nouveau délai dans
    /// Réglages repart tout de suite, et l'échéance passée (veille) ferme.
    @MainActor
    func testOnlyWritingPostponesTheAutoLock() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "vault-autolock-\(UUID().uuidString)"))
        let keyring = VaultKeyring(defaults: defaults, storesSecrets: false)
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let sealed = try XCTUnwrap(keyring.seal("vault: A\nsecret"))
        let armed = try XCTUnwrap(keyring.autoLockDeadline)

        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(keyring.open(sealed), "vault: A\nsecret")
        XCTAssertEqual(keyring.autoLockDeadline, armed, "une lecture a repoussé la refermeture")
        _ = keyring.seal("vault: A\nsecret modifié")
        XCTAssertGreaterThan(try XCTUnwrap(keyring.autoLockDeadline), armed)

        defaults.set(60, forKey: VaultKeyring.autoLockKey)
        keyring.restartAutoLock()
        XCTAssertGreaterThan(try XCTUnwrap(keyring.autoLockDeadline).timeIntervalSinceNow, 59 * 60)

        keyring.lockIfExpired(now: Date().addingTimeInterval(30 * 60))
        XCTAssertTrue(keyring.isUnlocked)
        keyring.lockIfExpired(now: Date().addingTimeInterval(61 * 60))
        XCTAssertFalse(keyring.isUnlocked)
        XCTAssertNil(keyring.autoLockDeadline)
    }

    /// Le minuteur attend le délai sur une horloge qui avance pendant la veille ;
    /// à son terme, le coffre se ferme, même si l'heure murale retarde un peu
    /// sur l'échéance (correction NTP au réveil, heure qui ralentit). Avant, il
    /// ne fermait rien et plus rien ne le réarmait : le coffre restait ouvert.
    @MainActor
    func testAutoLockClosesEvenWhenTheWallClockLagsBehind() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "vault-wallclock-\(UUID().uuidString)"))
        defaults.set(1, forKey: VaultKeyring.autoLockKey)
        let keyring = VaultKeyring(defaults: defaults, storesSecrets: false)
        keyring.autoLockMinute = 0.05  // « 1 minute » = 50 ms
        let frozen = Date()
        keyring.wallClock = { frozen }  // l'heure murale n'atteint jamais l'échéance
        try keyring.setUp(password: "correct horse", existingSealed: [])
        XCTAssertTrue(keyring.isUnlocked)

        let limit = Date().addingTimeInterval(5)
        while keyring.isUnlocked, Date() < limit { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(keyring.isUnlocked, "le minuteur a fini sans fermer le coffre")
        XCTAssertNil(keyring.autoLockDeadline)
    }
}

/// La garantie qui compte : rien d'une note sécurisée n'atteint la base (donc
/// la synchro) en clair. Base en mémoire, coffre sans trousseau.
@MainActor
final class VaultStoreTests: XCTestCase {
    private var store: NoteStore!
    private var keyring: VaultKeyring!

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        keyring = VaultKeyring(defaults: UserDefaults(suiteName: "vault-store-\(UUID().uuidString)")!, storesSecrets: false)
        store = NoteStore()
        store.vaultKeyring = keyring
        store.loadNotes()
    }

    private func stored(_ id: Int64?) -> String {
        Note.fetchAll().first { $0.id == id }?.content ?? ""
    }

    private func type(_ text: String, into note: Note) -> Note {
        var edited = store.notes.first { $0.id == note.id }!
        edited.content = text
        store.edit(edited)
        store.flushPendingSaves()
        return store.notes.first { $0.id == note.id }!
    }

    func testTypedSecretIsStoredEncrypted() throws {
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let note = try XCTUnwrap(store.addNote())
        let current = type("vault: Cloudflare\nCF_TOKEN=s3cr3t", into: note)

        XCTAssertFalse(stored(note.id).contains("s3cr3t"))
        XCTAssertTrue(stored(note.id).hasPrefix("vault: Cloudflare\n" + VaultEnvelope.prefix))
        XCTAssertEqual(store.plaintext(of: current), "vault: Cloudflare\nCF_TOKEN=s3cr3t")
        XCTAssertEqual(NoteFormatting.preview(for: current), "Note sécurisée")
    }

    func testLockedVaultHoldsNoteInMemoryOnly() throws {
        let note = try XCTUnwrap(store.addNote())
        _ = type("vault: Banque\ncode 1234", into: note)
        XCTAssertTrue(store.vaultNeedsUnlock)
        XCTAssertFalse(stored(note.id).contains("1234"), "rien en clair sur disque")

        store.loadNotes()  // une synchro recharge la liste : la note retenue survit
        XCTAssertEqual(store.notes.first { $0.id == note.id }?.content, "vault: Banque\ncode 1234")

        try keyring.setUp(password: "correct horse", existingSealed: [])
        store.sealHeldVaultNotes()
        XCTAssertTrue(VaultEnvelope.isSealed(stored(note.id)))
        XCTAssertFalse(stored(note.id).contains("1234"))
    }

    func testErasingHeaderWhileTypingKeepsNoteEncrypted() throws {
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let note = try XCTUnwrap(store.addNote())
        _ = type("vault: Wifi\nmot de passe hunter2", into: note)
        _ = type("vaul: Wifi\nmot de passe hunter2", into: note)
        XCTAssertFalse(stored(note.id).contains("hunter2"))
    }

    func testLeavingVaultModeDecrypts() throws {
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let note = try XCTUnwrap(store.addNote())
        let sealed = type("vault: Liste\npain", into: note)
        store.setMode(.plain, for: sealed)
        XCTAssertEqual(stored(note.id), "pain")
    }

    func testCreatingVaultNoteDirectlyIsEncrypted() throws {
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let created = try XCTUnwrap(store.addNote(content: "vault: Partagé\njeton xyz789"))
        XCTAssertFalse(stored(created.id).contains("xyz789"))
    }

    /// Une note qui a attendu le coffre puis en est sortie (mode Texte) : sa
    /// copie retenue en mémoire n'écrase pas le texte tapé ensuite.
    func testNoteThatLeftTheVaultIsNotOverwrittenByItsHeldCopy() throws {
        let note = try XCTUnwrap(store.addNote())
        let held = type("vault: Banque\ncode 1234", into: note)  // pas de mot de passe : retenue
        store.setMode(.plain, for: held)
        _ = type("code 1234 et la suite", into: note)

        store.loadNotes()  // une synchro, une note créée…
        XCTAssertEqual(store.notes.first { $0.id == note.id }?.content, "code 1234 et la suite")
        XCTAssertEqual(stored(note.id), "code 1234 et la suite")
        XCTAssertFalse(store.vaultNeedsUnlock)

        try keyring.setUp(password: "correct horse", existingSealed: [])
        store.sealHeldVaultNotes()
        XCTAssertEqual(stored(note.id), "code 1234 et la suite")
    }

    /// Une note retenue puis supprimée ne revient pas à l'ouverture du coffre.
    func testDeletedHeldNoteStaysDeleted() throws {
        let note = try XCTUnwrap(store.addNote())
        let held = type("vault: Banque\ncode 1234", into: note)
        store.deleteNote(held)

        try keyring.setUp(password: "correct horse", existingSealed: [])
        store.sealHeldVaultNotes()
        XCTAssertFalse(Note.fetchAll().contains { $0.id == note.id })
        XCTAssertFalse(store.notes.contains { $0.id == note.id })
    }

    /// Renommer ou épingler une note qui attend le coffre : titre et épingle
    /// sont écrits, jamais son texte.
    func testRenamingAndPinningAHeldNoteAreWritten() throws {
        let note = try XCTUnwrap(store.addNote())
        let held = type("vault: Banque\ncode 1234", into: note)
        store.renameNote(held, to: "Ma banque")
        store.togglePin(try XCTUnwrap(store.notes.first { $0.id == note.id }))

        let row = try XCTUnwrap(Note.fetchAll().first { $0.id == note.id })
        XCTAssertEqual(row.title, "Ma banque")
        XCTAssertTrue(row.isPinned)
        XCTAssertFalse(row.content.contains("1234"))
        XCTAssertEqual(store.notes.first { $0.id == note.id }?.content, "vault: Banque\ncode 1234")
    }

    /// Archiver un groupe (« Archiver le groupe », macOS et iOS) qui contient
    /// une note qui attend le coffre : l'archive est écrite, jamais son texte,
    /// et la note reste archivée une fois chiffrée.
    func testArchivingAGroupWithAHeldNoteNeverWritesItInClear() throws {
        let note = try XCTUnwrap(store.addNote())
        let held = type("vault: Banque\ncode 1234", into: note)
        let other = try XCTUnwrap(store.addNote(content: "courses\nlait"))
        store.archiveNotes([held, try XCTUnwrap(store.notes.first { $0.id == other.id })])

        let row = try XCTUnwrap(Note.fetchAll().first { $0.id == note.id })
        XCTAssertTrue(row.archived)
        XCTAssertFalse(row.content.contains("1234"), "l'archivage en série a écrit la note en clair")
        XCTAssertEqual(Note.fetchAll().first { $0.id == other.id }?.archived, true)
        XCTAssertEqual(store.archivedNotes.first { $0.id == note.id }?.content, "vault: Banque\ncode 1234")

        try keyring.setUp(password: "correct horse", existingSealed: [])
        store.sealHeldVaultNotes()
        let sealed = try XCTUnwrap(Note.fetchAll().first { $0.id == note.id })
        XCTAssertTrue(VaultEnvelope.isSealed(sealed.content))
        XCTAssertTrue(sealed.archived, "chiffrée, la note a été désarchivée")
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("1234") })
    }

    /// Note du coffre modifiée coffre fermé, son en-tête devenu « list » (les
    /// éditeurs refusent la frappe coffre fermé : ici un appel direct d'edit).
    /// Elle attend le coffre et y reste : ni la remise en forme des listes au
    /// rechargement (synchro), ni une copie, ni l'ouverture du coffre ne
    /// l'écrivent en clair.
    func testHeldNoteWhoseHeaderChangedStaysInTheVault() throws {
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let note = try XCTUnwrap(store.addNote())
        _ = type("vault: Codes\nporte 4321", into: note)
        keyring.lock()
        let held = type("list\nporte 4321, alarme 9876", into: note)  // la remise en forme coupe aux virgules
        XCTAssertTrue(store.vaultNeedsUnlock)

        store.loadNotes()
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("4321") }, "écrite en clair au rechargement")
        store.duplicateNote(held)
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("4321") }, "copie écrite en clair")

        try keyring.unlock(password: "correct horse")
        store.sealHeldVaultNotes()
        XCTAssertTrue(VaultEnvelope.isSealed(stored(note.id)))
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("4321") }, "écrite en clair à l'ouverture")
        XCTAssertEqual(store.plaintext(of: try XCTUnwrap(store.notes.first { $0.id == note.id })), "list\nporte 4321, alarme 9876")
        XCTAssertFalse(store.vaultNeedsUnlock)
    }

    /// Note du coffre dont l'en-tête est devenu « timer » (coffre ouvert) : le
    /// minuteur lit et réécrit son texte en clair, puis la note est rechiffrée.
    /// Avant, il retouchait l'enveloppe, scellée à son tour : le texte devenait
    /// illisible dans l'app. Coffre fermé, rien n'est retouché.
    func testTimerLineOfASealedNoteEditsItsText() throws {
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let note = try XCTUnwrap(store.addNote())
        _ = type("vault: Codes\nporte 4321", into: note)
        let timer = type("timer\ncountdown 4:30\nporte 4321", into: note)
        XCTAssertTrue(VaultEnvelope.isSealed(stored(note.id)))
        XCTAssertEqual(store.timerParameters(for: timer).seconds, 270)

        store.updateTimerLine(noteID: note.id, mode: .countdown, seconds: 300)
        store.flushPendingSaves()
        XCTAssertEqual(store.plaintext(of: try XCTUnwrap(store.notes.first { $0.id == note.id })), "timer\ncountdown 5:00\nporte 4321")
        XCTAssertFalse(stored(note.id).contains("4321"))

        keyring.lock()
        let before = stored(note.id)
        store.updateTimerLine(noteID: note.id, mode: .countdown, seconds: 60)
        store.flushPendingSaves()
        XCTAssertEqual(stored(note.id), before)
        XCTAssertFalse(store.vaultNeedsUnlock, "l'enveloppe a été retouchée coffre fermé")
    }

    /// Une note « vault » arrivée en clair (import, synchro, copie faite par
    /// une ancienne version) est chiffrée dès l'ouverture du coffre.
    func testClearVaultNoteIsSealedWhenTheVaultOpens() throws {
        let imported = Note.create(Note(content: "vault: Serveur\nroot: hunter2"))
        store.loadNotes()

        try keyring.setUp(password: "correct horse", existingSealed: [])
        store.sealHeldVaultNotes()
        XCTAssertTrue(VaultEnvelope.isSealed(stored(imported.id)))
        XCTAssertFalse(stored(imported.id).contains("hunter2"))
        let shown = try XCTUnwrap(store.notes.first { $0.id == imported.id })
        XCTAssertEqual(store.plaintext(of: shown), "vault: Serveur\nroot: hunter2")
    }

    /// Dupliquer une note qui attend le coffre n'écrit jamais de copie en clair.
    func testDuplicatingAHeldNoteNeverWritesItInClear() throws {
        let note = try XCTUnwrap(store.addNote())
        let held = type("vault: Banque\ncode 1234", into: note)
        store.duplicateNote(held)
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("1234") })
        XCTAssertTrue(store.toast?.text.contains("Ouvre le coffre") == true)

        // Coffre ouvert : la copie est chiffrée, comme l'original.
        try keyring.setUp(password: "correct horse", existingSealed: [])
        store.sealHeldVaultNotes()
        let sealed = try XCTUnwrap(store.notes.first { $0.id == note.id })
        store.duplicateNote(sealed)
        let copies = Note.fetchAll().filter { $0.id != note.id && VaultEnvelope.isSealed($0.content) }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(store.plaintext(of: try XCTUnwrap(copies.first)), "vault: Banque\ncode 1234")
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("1234") })
    }

    /// Préférences perdues (sel absent) alors que le trousseau garde le mot de
    /// passe : une note modifiée après l'ouverture est bien écrite, chiffrée.
    func testEditAfterUnlockWithoutPrimarySaltIsStored() throws {
        let suite = "vault-nosalt-store-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        keyring = VaultKeyring(defaults: defaults, storesSecrets: false)
        store.vaultKeyring = keyring
        try keyring.setUp(password: "correct horse", existingSealed: [])
        defaults.removeObject(forKey: "vaultPrimarySalt")
        keyring.lock()
        try keyring.unlock(password: "correct horse")

        let note = try XCTUnwrap(store.addNote())
        _ = type("vault: Neuve\njeton abc", into: note)
        XCTAssertTrue(VaultEnvelope.isSealed(stored(note.id)))
        XCTAssertFalse(stored(note.id).contains("abc"))
        XCTAssertFalse(store.vaultNeedsUnlock)
    }

    /// Partage (iOS) d'un texte de note sécurisée, coffre fermé : il attend
    /// dans la boîte de partage, il n'est pas importé pour n'exister qu'en mémoire.
    func testSharedVaultTextWaitsForTheVault() throws {
        XCTAssertTrue(store.mustWaitForVault("vault: Wifi\nclé WPA"))
        XCTAssertFalse(store.mustWaitForVault("courses\nlait"))
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let sealed = try XCTUnwrap(keyring.seal("vault: Wifi\nclé WPA"))
        XCTAssertFalse(store.mustWaitForVault("vault: Wifi\nclé WPA"))
        keyring.lock()
        // Déjà chiffré : importé tel quel, rien à attendre.
        XCTAssertFalse(store.mustWaitForVault(sealed))
    }

    /// Le texte qui attendait est importé, chiffré, quand le coffre s'ouvre :
    /// l'app iOS écoute `didUnlock`. `$isUnlocked` prévient avant le
    /// changement (le coffre s'y lit encore fermé) : le texte y restait en attente.
    func testSharedVaultTextIsImportedOnceTheVaultIsOpen() throws {
        let text = "vault: Wifi\nclé WPA"
        XCTAssertEqual(store.importSharedText(text), .waitsForVault)
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("WPA") })

        var waitsInWillSet: Bool?
        var outcome: NoteStore.SharedTextImport?
        let tooEarly = keyring.$isUnlocked.dropFirst().filter { $0 }.sink { [unowned self] _ in
            waitsInWillSet = self.store.mustWaitForVault(text)
        }
        let hook = keyring.didUnlock.sink { [unowned self] _ in outcome = self.store.importSharedText(text) }
        defer { tooEarly.cancel(); hook.cancel() }
        try keyring.setUp(password: "correct horse", existingSealed: [])

        XCTAssertEqual(waitsInWillSet, true, "$isUnlocked ne prévient plus avant le changement : revoir le crochet iOS")
        XCTAssertEqual(outcome, .created)
        let created = try XCTUnwrap(store.notes.first { store.plaintext(of: $0) == text })
        XCTAssertTrue(VaultEnvelope.isSealed(stored(created.id)))
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("WPA") })
        XCTAssertEqual(store.importSharedText("courses\nlait"), .created)
    }

    /// Note chiffrée avec un autre mot de passe maître : coffre ouvert, elle ne
    /// s'ouvre pas. Elle reste intacte, et l'app ne demande pas d'ouvrir un
    /// coffre déjà ouvert.
    func testNoteSealedWithAnotherPasswordStaysIntact() throws {
        let other = VaultKeyring(defaults: UserDefaults(suiteName: "vault-other-\(UUID().uuidString)")!, storesSecrets: false)
        try other.setUp(password: "another horse", existingSealed: [])
        let foreign = Note.create(Note(content: try XCTUnwrap(other.seal("vault: Autre\nsecret d'ailleurs"))))
        store.loadNotes()
        try keyring.setUp(password: "correct horse", existingSealed: [])

        let note = try XCTUnwrap(store.notes.first { $0.id == foreign.id })
        store.setMode(.plain, for: note)
        XCTAssertEqual(stored(foreign.id), foreign.content)
        XCTAssertFalse(store.vaultNeedsUnlock)
        XCTAssertEqual(store.toast?.text.contains("Ouvre le coffre"), false)
        XCTAssertEqual(store.toast?.text.contains("autre mot de passe maître"), true)
    }

    #if os(macOS)
    /// Import (Apple Notes, dossier Nextcloud) d'une note qui commence par
    /// « vault » : jamais écrite en clair. Coffre fermé, elle est laissée de
    /// côté et le compte rendu le dit ; coffre ouvert, elle est chiffrée à
    /// l'import, puis reconnue au passage suivant (pas de doublon).
    func testImportedVaultNoteIsNeverWrittenInClear() throws {
        let service = NoteImportService.shared
        let entries = [ImportEntry(title: "Serveur", content: "Vault\nroot hunter2"),
                       ImportEntry(title: "Tarte", content: "Tarte\npommes")]

        var report = service.importEntries(entries, source: "Test", vault: keyring.importAccess())
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(report.skippedVault, 1)
        XCTAssertTrue(report.summary.contains("ouvre d'abord le coffre"), report.summary)
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("hunter2") }, "coffre fermé : écrite en clair")

        try keyring.setUp(password: "correct horse", existingSealed: [])
        report = service.importEntries(entries, source: "Test", vault: keyring.importAccess())
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(report.skippedVault, 0)
        XCTAssertFalse(Note.fetchAllIncludingDeleted().contains { $0.content.contains("hunter2") }, "coffre ouvert : écrite en clair")
        let sealed = try XCTUnwrap(Note.fetchAll().first { VaultEnvelope.isSealed($0.content) })
        XCTAssertEqual(keyring.open(sealed.content), "Vault\nroot hunter2")
        XCTAssertEqual(sealed.title, "Serveur")

        report = service.importEntries(entries, source: "Test", vault: keyring.importAccess())
        XCTAssertEqual(report.imported, 0)
        XCTAssertEqual(report.skippedDuplicates, 2)
    }
    #endif

    func testCommandBarRefusesVaultNotes() async throws {
        try keyring.setUp(password: "correct horse", existingSealed: [])
        let note = try XCTUnwrap(store.addNote())
        _ = type("vault: X\nsecret", into: note)
        store.selectNote(id: try XCTUnwrap(note.id))
        await store.aiStore.routeQuestion("combien font 2 + 2")
        XCTAssertTrue(store.aiStatusMessage?.contains("Note sécurisée") == true)
        XCTAssertFalse(stored(note.id).contains("2 + 2"))
    }
}

/// Note sécurisée qui attend le coffre (fermé) : son renommage et son épingle
/// sont écrits tout de suite, et annoncés à la synchro comme toute modification.
@MainActor
final class HeldVaultNoteSyncTests: XCTestCase {
    func testRenamingANoteWaitingForTheVaultIsAnnouncedToSync() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let store = NoteStore()
        store.vaultKeyring = VaultKeyring(defaults: UserDefaults(suiteName: "vault-held-sync-\(UUID().uuidString)")!, storesSecrets: false)
        store.loadNotes()
        let note = try XCTUnwrap(store.addNote())
        var typed = try XCTUnwrap(store.notes.first { $0.id == note.id })
        typed.content = "vault: Banque\ncode 1234"
        store.edit(typed)
        store.flushPendingSaves()
        XCTAssertTrue(store.vaultNeedsUnlock)

        let before = SyncEngine.shared.localChangeAnnouncements
        store.renameNote(try XCTUnwrap(store.notes.first { $0.id == note.id }), to: "Ma banque")
        XCTAssertEqual(Note.fetchByID(try XCTUnwrap(note.id))?.title, "Ma banque")
        XCTAssertGreaterThan(SyncEngine.shared.localChangeAnnouncements, before, "renommage enregistré mais pas annoncé à la synchro")

        let afterRename = SyncEngine.shared.localChangeAnnouncements
        store.togglePin(try XCTUnwrap(store.notes.first { $0.id == note.id }))
        XCTAssertGreaterThan(SyncEngine.shared.localChangeAnnouncements, afterRename, "épingle enregistrée mais pas annoncée à la synchro")
        XCTAssertFalse(Note.fetchAll().contains { $0.content.contains("1234") }, "rien en clair sur disque")
    }
}
