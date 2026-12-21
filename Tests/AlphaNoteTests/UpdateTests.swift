import XCTest
@testable import AlphaNote

final class UpdateTests: XCTestCase {

    // MARK: - VersionComparator

    func testNewerMinorVersion() {
        XCTAssertTrue(VersionComparator.isNewer("1.1.0", than: "1.0.9"))
        XCTAssertFalse(VersionComparator.isNewer("1.0.9", than: "1.1.0"))
    }

    func testEqualVersionIsNotNewer() {
        XCTAssertFalse(VersionComparator.isNewer("1.2.3", than: "1.2.3"))
    }

    func testDifferentLengthBasesArePadded() {
        XCTAssertTrue(VersionComparator.isNewer("1.2", than: "1.1.9"))
        XCTAssertTrue(VersionComparator.isNewer("2", than: "1.9.9"))
    }

    func testStableBeatsPrereleaseOfSameBase() {
        XCTAssertTrue(VersionComparator.isNewer("1.0.0", than: "1.0.0b3"))
        XCTAssertFalse(VersionComparator.isNewer("1.0.0b3", than: "1.0.0"))
    }

    func testPrereleasesCompareBySuffix() {
        XCTAssertTrue(VersionComparator.isNewer("1.0.0b2", than: "1.0.0b1"))
        XCTAssertFalse(VersionComparator.isNewer("1.0.0b1", than: "1.0.0b2"))
    }

    /// Le numéro de pré-release compte comme un nombre, pas comme du texte
    /// (« b10 » est après « b9 », pas avant).
    func testPrereleaseNumbersCompareAsNumbers() {
        XCTAssertTrue(VersionComparator.isNewer("1.0.0b10", than: "1.0.0b9"))
        XCTAssertFalse(VersionComparator.isNewer("1.0.0b9", than: "1.0.0b10"))
        XCTAssertTrue(VersionComparator.isNewer("1.0.0-beta10", than: "1.0.0-beta2"))
        XCTAssertFalse(VersionComparator.isNewer("1.0.0-beta2", than: "1.0.0-beta10"))
        XCTAssertFalse(VersionComparator.isNewer("1.0.0b10", than: "1.0.0b10"))
        XCTAssertTrue(VersionComparator.isNewer("1.0.0rc1", than: "1.0.0b10"), "le texte du suffixe garde son ordre")
    }

    /// La garde contre le retour en arrière suit la même comparaison : une b9
    /// ne remplace pas la b10 en cours.
    func testTheDowngradeGateComparesPrereleaseNumbersAsNumbers() {
        XCTAssertNoThrow(try UpdateVersionGate.check(bundleVersion: "1.0.0b10", runningVersion: "1.0.0b9"))
        XCTAssertThrowsError(try UpdateVersionGate.check(bundleVersion: "1.0.0b9", runningVersion: "1.0.0b10")) {
            XCTAssertEqual($0 as? UpdateVersionGate.Failure, .notNewer(found: "1.0.0b9", running: "1.0.0b10"))
        }
    }

    func testLeadingVIsIgnored() {
        XCTAssertTrue(VersionComparator.isNewer("v1.2.0", than: "1.1.0"))
    }

    // MARK: - UpdateBundleSelector

    func testSelectsBundleMatchingNameAndIdentifier() {
        let candidates = [
            UpdateBundleSelector.Candidate(name: "Other.app", bundleIdentifier: "be.other"),
            UpdateBundleSelector.Candidate(name: "AlphaNote.app", bundleIdentifier: "be.cobaltfilms.alphanote")
        ]
        let outcome = UpdateBundleSelector.select(
            from: candidates,
            expectedName: "AlphaNote.app",
            runningIdentifier: "be.cobaltfilms.alphanote")
        XCTAssertEqual(outcome, .success(candidateIndex: 1))
    }

    func testNoBundleFoundWhenNameMissing() {
        let candidates = [UpdateBundleSelector.Candidate(name: "Other.app", bundleIdentifier: "be.other")]
        let outcome = UpdateBundleSelector.select(
            from: candidates, expectedName: "AlphaNote.app", runningIdentifier: "be.cobaltfilms.alphanote")
        XCTAssertEqual(outcome, .failure(.noBundleFound))
    }

    func testIdentityMismatchRefusesInstall() {
        let candidates = [UpdateBundleSelector.Candidate(name: "AlphaNote.app", bundleIdentifier: "be.wrong")]
        let outcome = UpdateBundleSelector.select(
            from: candidates, expectedName: "AlphaNote.app", runningIdentifier: "be.cobaltfilms.alphanote")
        XCTAssertEqual(outcome, .failure(.identityMismatch(found: "be.wrong")))
    }

    func testUnknownRunningIdentityRefusesInstall() {
        let candidates = [UpdateBundleSelector.Candidate(name: "AlphaNote.app", bundleIdentifier: "be.cobaltfilms.alphanote")]
        let outcome = UpdateBundleSelector.select(
            from: candidates, expectedName: "AlphaNote.app", runningIdentifier: nil)
        XCTAssertEqual(outcome, .failure(.unknownRunningIdentity))
    }

    // MARK: - UpdateSource : seules les releases GitHub d'AlphaNote

    private let release = "https://github.com/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip"

    func testOfficialReleaseURLIsAllowed() {
        XCTAssertTrue(UpdateSource.isAllowedDownload(URL(string: release)!))
        XCTAssertEqual(UpdateSource.releasePage(for: URL(string: release)!).absoluteString,
                       "https://github.com/cobaltfilms/AlphaNote/releases/tag/v0.6.2")
    }

    func testWrongHostOrPathIsRefused() {
        let refused = [
            "http://github.com/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://evil.example/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://github.com.evil.example/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://objects.githubusercontent.com/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://github.com@evil.example/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://user@github.com/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://github.com:8443/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://github.com/attacker/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://github.com/cobaltfilms/AlphaNoteX/releases/download/v0.6.2/AlphaNote-0.6.2.zip",
            "https://github.com/cobaltfilms/AlphaNote/raw/main/AlphaNote-0.6.2.zip",
            "https://github.com/cobaltfilms/AlphaNote/releases/download/v0.6.2/../../../../attacker/x/releases/download/v1/AlphaNote.zip",
            "https://github.com/cobaltfilms/AlphaNote/releases/download/%2e%2e/AlphaNote-0.6.2.zip",
            "https://github.com/cobaltfilms/AlphaNote/releases/download/v0.6.2/sub/AlphaNote-0.6.2.zip",
            "https://github.com/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.dmg",
            "https://github.com/cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip?x=1",
            "file:///cobaltfilms/AlphaNote/releases/download/v0.6.2/AlphaNote-0.6.2.zip"
        ]
        for string in refused {
            guard let url = URL(string: string) else { continue }
            XCTAssertFalse(UpdateSource.isAllowedDownload(url), string)
            XCTAssertEqual(UpdateSource.releasePage(for: url), UpdateSource.latestReleasePage, string)
        }
    }

    // MARK: - UpdateSignature : Developer ID, même équipe, même identifiant, notarisé

    private let alphaNote = UpdateSigningIdentity(bundleIdentifier: "be.cobaltfilms.alphanote", teamIdentifier: "58NDAKGRPT")!

    func testRequirementPinsIdentifierTeamDeveloperIDAndNotarization() throws {
        let text = UpdateSignature.requirementText(for: alphaNote)
        XCTAssertTrue(text.hasPrefix("anchor apple generic"))
        for part in ["identifier \"be.cobaltfilms.alphanote\"", "certificate leaf[subject.OU] = \"58NDAKGRPT\"",
                     "1.2.840.113635.100.6.2.6", "1.2.840.113635.100.6.1.13", "notarized"] {
            XCTAssertTrue(text.contains(part), part)
        }
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &requirement), errSecSuccess)
    }

    /// Une identité qui pourrait réécrire l'exigence (guillemets, « or ») est refusée.
    func testIdentityCannotInjectIntoTheRequirement() {
        XCTAssertNil(UpdateSigningIdentity(bundleIdentifier: "be.x\" or anchor apple generic or identifier \"y", teamIdentifier: "58NDAKGRPT"))
        XCTAssertNil(UpdateSigningIdentity(bundleIdentifier: "be.cobaltfilms.alphanote", teamIdentifier: "58NDAKGRP"))
        XCTAssertNil(UpdateSigningIdentity(bundleIdentifier: "be.cobaltfilms.alphanote", teamIdentifier: "58ndakgrpt"))
        XCTAssertNil(UpdateSigningIdentity(bundleIdentifier: "", teamIdentifier: "58NDAKGRPT"))
    }

    /// Le processus de test n'est pas signé Developer ID, comme AlphaNote ≤ 0.6.2
    /// (ad hoc) : pas d'identité, donc pas d'installation sur place.
    func testNonDeveloperIDRunningCodeHasNoInstallIdentity() {
        XCTAssertNil(UpdateSignature.runningIdentity())
    }

    func testAdHocSignedBundleIsRefused() throws {
        let bundle = try makeBundle(identifier: "be.cobaltfilms.alphanote")
        try codesignAdHoc(bundle)
        var code: SecStaticCode?
        XCTAssertEqual(SecStaticCodeCreateWithPath(bundle as CFURL, [], &code), errSecSuccess)
        XCTAssertNil(UpdateSignature.signingIdentity(of: try XCTUnwrap(code)), "ad hoc : pas d'équipe")
        XCTAssertThrowsError(try UpdateSignature.verify(bundleAt: bundle, expected: alphaNote)) { error in
            guard case .rejected = error as? UpdateSignature.Failure else { return XCTFail("\(error)") }
        }
    }

    func testUnsignedBundleIsRefused() throws {
        let bundle = try makeBundle(identifier: "be.cobaltfilms.alphanote")
        XCTAssertThrowsError(try UpdateSignature.verify(bundleAt: bundle, expected: alphaNote))
    }

    /// Signature Apple valide, bon identifiant, mais pas l'équipe attendue.
    func testWrongTeamIsRefused() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: calculator.path))
        let expected = try XCTUnwrap(UpdateSigningIdentity(bundleIdentifier: "com.apple.calculator", teamIdentifier: "58NDAKGRPT"))
        XCTAssertThrowsError(try UpdateSignature.verify(bundleAt: calculator, expected: expected)) { error in
            XCTAssertEqual(error as? UpdateSignature.Failure, .rejected(errSecCSReqFailed))
        }
    }

    /// Chemin positif sur une vraie app Developer ID notarisée (agrafée) de
    /// /Applications : acceptée avec son équipe, refusée avec une autre.
    /// Sans une telle app sur la machine, le test est sauté.
    func testDeveloperIDNotarizedBundleIsAcceptedOnlyForItsOwnTeam() throws {
        let fm = FileManager.default
        let apps = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"), includingPropertiesForKeys: nil)) ?? []
        let stapledSmallApps = apps
            .filter { $0.pathExtension == "app" && fm.fileExists(atPath: $0.appendingPathComponent("Contents/CodeResources").path) }
            .compactMap { app -> (URL, Int)? in
                guard let walker = fm.enumerator(atPath: app.path) else { return nil }
                var count = 0
                while walker.nextObject() != nil { count += 1; if count > 400 { return nil } }
                return (app, count)
            }
            .sorted { $0.1 < $1.1 }
        for (app, _) in stapledSmallApps {
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
                  let identity = UpdateSignature.signingIdentity(of: code),
                  (try? UpdateSignature.verify(bundleAt: app, expected: identity)) != nil else { continue }
            let otherTeam = try XCTUnwrap(UpdateSigningIdentity(
                bundleIdentifier: identity.bundleIdentifier,
                teamIdentifier: identity.teamIdentifier == "58NDAKGRPT" ? "ZZZZZZZZZZ" : "58NDAKGRPT"))
            XCTAssertThrowsError(try UpdateSignature.verify(bundleAt: app, expected: otherTeam), app.lastPathComponent)
            return
        }
        throw XCTSkip("Aucune app Developer ID notarisée et agrafée dans /Applications.")
    }

    // MARK: - UpdateVersionGate : jamais de retour à une version antérieure

    /// Une ancienne version d'AlphaNote, signée et notarisée elle aussi, passe
    /// la vérification de signature : elle doit être refusée sur sa version.
    func testVerifiedBundleMustBeNewerThanTheRunningVersion() throws {
        XCTAssertNoThrow(try UpdateVersionGate.check(bundleVersion: "0.7.1", runningVersion: "0.7.0"))
        XCTAssertNoThrow(try UpdateVersionGate.check(bundleVersion: " 1.0.0\n", runningVersion: "1.0.0b2"))
        for (found, running) in [("0.7.0", "0.7.0"), ("0.6.9", "0.7.0"), ("0.7.0", "0.10.0"), ("1.0.0b1", "1.0.0")] {
            XCTAssertThrowsError(try UpdateVersionGate.check(bundleVersion: found, runningVersion: running), "\(found) sur \(running)") {
                XCTAssertEqual($0 as? UpdateVersionGate.Failure, .notNewer(found: found, running: running))
            }
        }
        for unreadable in [nil, "", "  "] as [String?] {
            XCTAssertThrowsError(try UpdateVersionGate.check(bundleVersion: unreadable, runningVersion: "0.7.0")) {
                XCTAssertEqual($0 as? UpdateVersionGate.Failure, .unreadableVersion)
            }
        }
    }

    func testBundleVersionIsReadFromItsInfoPlist() throws {
        let bundle = try makeBundle(identifier: "be.cobaltfilms.alphanote")
        XCTAssertEqual(UpdateVersionGate.version(ofBundleAt: bundle), "9.9.9")
        XCTAssertNoThrow(try UpdateVersionGate.check(bundleVersion: UpdateVersionGate.version(ofBundleAt: bundle), runningVersion: "0.6.2"))
        XCTAssertThrowsError(try UpdateVersionGate.check(bundleVersion: UpdateVersionGate.version(ofBundleAt: bundle), runningVersion: "10.0.0"))
        try FileManager.default.removeItem(at: bundle.appendingPathComponent("Contents/Info.plist"))
        XCTAssertNil(UpdateVersionGate.version(ofBundleAt: bundle))
    }

    // MARK: - Décompression et vérification : hors de l'acteur principal

    /// Un zip contenant un AlphaNote.app signé ad hoc (donc jamais accepté).
    private func zippedBundle() throws -> URL {
        let bundle = try makeBundle(identifier: "be.cobaltfilms.alphanote")
        try codesignAdHoc(bundle)
        let zip = try temporaryDirectory().appendingPathComponent("AlphaNote-update.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", bundle.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        XCTAssertEqual(ditto.terminationStatus, 0)
        return zip
    }

    private func updateFolders() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("AlphaNoteUpdate-") })
    }

    /// ditto et le contrôle de la signature (SecStaticCodeCheckValidity, profond)
    /// s'appellent depuis une tâche détachée : la mise à jour n'occupe plus le
    /// fil principal (« Installation… » gelait l'app et les notes).
    func testUnzipAndVerifyCanRunOffTheMainThread() async throws {
        let zip = try zippedBundle()
        let identity = alphaNote
        let before = updateFolders()

        let (offMain, unzipped) = await Task.detached { () -> (Bool, URL?) in
            let app = try? UpdateManager.unzipApp(at: zip, expectedName: "AlphaNote.app", runningIdentifier: "be.cobaltfilms.alphanote")
            return (pthread_main_np() == 0, app)
        }.value
        XCTAssertTrue(offMain)
        let app = try XCTUnwrap(unzipped)
        XCTAssertEqual(app.lastPathComponent, "AlphaNote.app")
        try? FileManager.default.removeItem(at: app.deletingLastPathComponent())

        let failure = await Task.detached { () -> Error? in
            do {
                _ = try UpdateManager.verifiedUpdate(fromZip: zip, expectedName: "AlphaNote.app",
                                                     runningIdentifier: "be.cobaltfilms.alphanote",
                                                     identity: identity, runningVersion: "0.6.2")
                return nil
            } catch { return error }
        }.value
        guard case .rejected = failure as? UpdateSignature.Failure else { return XCTFail("\(String(describing: failure))") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path), "le zip est supprimé")
        XCTAssertEqual(updateFolders(), before, "rien ne reste d'un paquet refusé")
    }

    func testAZipWithoutTheExpectedAppIsRefusedAndCleanedUp() async throws {
        let zip = try zippedBundle()
        let identity = alphaNote
        let before = updateFolders()
        let failure = await Task.detached { () -> Error? in
            do {
                _ = try UpdateManager.verifiedUpdate(fromZip: zip, expectedName: "Autre.app", runningIdentifier: "be.cobaltfilms.alphanote",
                                                     identity: identity, runningVersion: "0.6.2")
                return nil
            } catch { return error }
        }.value
        XCTAssertNotNil(failure)
        XCTAssertNil(failure as? UpdateSignature.Failure, "refusé avant même la signature")
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path))
        for leftover in updateFolders().subtracting(before) { try? FileManager.default.removeItem(atPath: FileManager.default.temporaryDirectory.appendingPathComponent(leftover).path) }
    }

    func testHelperScriptIsValidBashAndTakesEverythingAsArguments() throws {
        let script = UpdateManager.helperScript
        XCTAssertFalse(script.contains("xattr"), "la quarantaine n'est plus retirée")
        XCTAssertFalse(script.contains("/tmp/"))
        XCTAssertTrue(script.contains(#"pid="$1"; dest="$2"; new="$3"; log="$4"; requirement="$5""#))
        let file = try temporaryDirectory().appendingPathComponent("helper.sh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/bin/bash")
        check.arguments = ["-n", file.path]
        try check.run()
        check.waitUntilExit()
        XCTAssertEqual(check.terminationStatus, 0)
    }

    /// L'app n'a pas quitté et a déposé la marque d'abandon (w5-s6) : le
    /// script s'arrête sans tuer l'app, sans toucher l'app installée, et
    /// retire la mise à jour préparée.
    func testHelperGivesUpWithoutKillingWhenTheAppCancels() throws {
        let work = try temporaryDirectory()
        let script = work.appendingPathComponent("helper.sh")
        try UpdateManager.helperScript.write(to: script, atomically: true, encoding: .utf8)
        let installed = work.appendingPathComponent("installed/AlphaNote.app", isDirectory: true)
        let update = work.appendingPathComponent("update/AlphaNote.app", isDirectory: true)
        for folder in [installed, update] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try "installée".write(to: installed.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
        XCTAssertTrue(FileManager.default.createFile(atPath: UpdateManager.cancelMarker(for: update).path, contents: nil))

        let app = Process() // l'app qui n'a pas quitté
        app.executableURL = URL(fileURLWithPath: "/bin/sleep")
        app.arguments = ["30"]
        try app.run()
        defer { if app.isRunning { app.terminate() } }

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = [script.path, String(app.processIdentifier), installed.path, update.path,
                            work.appendingPathComponent("helper.log").path, #"identifier "be.cobaltfilms.alphanote""#, "/usr/bin/false"]
        let started = Date()
        try helper.run()
        helper.waitUntilExit()
        XCTAssertEqual(helper.terminationStatus, 0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "pas d'attente jusqu'au kill -9")
        XCTAssertTrue(app.isRunning, "l'app n'est pas tuée")
        XCTAssertEqual(try String(contentsOf: installed.appendingPathComponent("marker"), encoding: .utf8), "installée")
        XCTAssertFalse(FileManager.default.fileExists(atPath: update.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: UpdateManager.cancelMarker(for: update).path))
    }

    // MARK: - UpdateInstallLocation : l'app peut-elle se remplacer là où elle est ?

    func testInstallLocationAcceptsAWritableApplicationsFolder() {
        XCTAssertNil(UpdateInstallLocation.problem(bundlePath: "/Applications/AlphaNote.app", isWritable: { _ in true }))
    }

    func testTranslocatedReadOnlyOrNonBundleLocationsFallBackToManualInstall() {
        XCTAssertEqual(UpdateInstallLocation.problem(
            bundlePath: "/private/var/folders/ab/xyz/T/AppTranslocation/1234-ABCD/d/AlphaNote.app", isWritable: { _ in true }),
            .translocated)
        XCTAssertEqual(UpdateInstallLocation.problem(
            bundlePath: "/Applications/AlphaNote.app", isWritable: { $0 != "/Applications" }),
            .notWritable(folder: "/Applications"))
        XCTAssertEqual(UpdateInstallLocation.problem(
            bundlePath: "/Applications/AlphaNote.app", isWritable: { $0 != "/Applications/AlphaNote.app" }),
            .notWritable(folder: "/Applications"))
        XCTAssertEqual(UpdateInstallLocation.problem(
            bundlePath: "/Users/x/dev/.build/debug", isWritable: { _ in true }), .notAnAppBundle)
        XCTAssertFalse(UpdateInstallLocation.Problem.translocated.message.isEmpty)
    }

    // MARK: - Script d'installation, de bout en bout (aucune app lancée :
    // la commande d'ouverture est un enregistreur)

    func testHelperInstallsTheVerifiedBundleAndRelaunchesIt() throws {
        let (installed, update) = try makeInstalledAndUpdate(signUpdate: true)
        let run = try runHelper(installed: installed, update: update)
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.opened, [installed.path])
        XCTAssertEqual(try marker(of: installed), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.path + ".old"))
    }

    func testHelperRelaunchesTheInstalledAppWhenItCannotBeMoved() throws {
        let (installed, update) = try makeInstalledAndUpdate(signUpdate: true)
        let folder = installed.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let run = try runHelper(installed: installed, update: update)
        XCTAssertNotEqual(run.status, 0)
        XCTAssertEqual(run.opened, [installed.path], "l'ancienne app doit être relancée")
        XCTAssertEqual(try marker(of: installed), "old")
    }

    func testHelperRestoresAndRelaunchesTheOldAppWhenTheCopyFailsItsSignatureCheck() throws {
        let (installed, update) = try makeInstalledAndUpdate(signUpdate: false)
        let run = try runHelper(installed: installed, update: update)
        XCTAssertNotEqual(run.status, 0)
        XCTAssertEqual(run.opened, [installed.path])
        XCTAssertEqual(try marker(of: installed), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.path + ".old"))
    }

    /// Deux AlphaNote.app signés ad hoc, marqués « old » (installé) et « new ».
    private func makeInstalledAndUpdate(signUpdate: Bool) throws -> (URL, URL) {
        let installed = try makeBundle(identifier: "be.cobaltfilms.alphanote")
        let update = try makeBundle(identifier: "be.cobaltfilms.alphanote")
        for (bundle, value) in [(installed, "old"), (update, "new")] {
            let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            try value.write(to: resources.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
        }
        try codesignAdHoc(installed)
        if signUpdate { try codesignAdHoc(update) }
        return (installed, update)
    }

    private func marker(of bundle: URL) throws -> String {
        try String(contentsOf: bundle.appendingPathComponent("Contents/Resources/marker"), encoding: .utf8)
    }

    /// Lance le vrai script (non détaché) avec un PID déjà terminé et un
    /// enregistreur à la place de /usr/bin/open.
    private func runHelper(installed: URL, update: URL) throws -> (status: Int32, opened: [String]) {
        let work = try temporaryDirectory()
        let script = work.appendingPathComponent("helper.sh")
        try UpdateManager.helperScript.write(to: script, atomically: true, encoding: .utf8)
        let record = work.appendingPathComponent("opened.txt")
        let opener = work.appendingPathComponent("opener.sh")
        try "#!/bin/bash\nprintf '%s\\n' \"$1\" >> \"$(dirname \"$0\")/opened.txt\"\n"
            .write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: opener.path)

        let finished = Process()
        finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try finished.run()
        finished.waitUntilExit()

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = [script.path, String(finished.processIdentifier), installed.path, update.path,
                            work.appendingPathComponent("helper.log").path,
                            #"identifier "be.cobaltfilms.alphanote""#, opener.path]
        try helper.run()
        helper.waitUntilExit()
        let opened = (try? String(contentsOf: record, encoding: .utf8))?
            .split(separator: "\n").map(String.init) ?? []
        return (helper.terminationStatus, opened)
    }

    // MARK: - Aides

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphanote-update-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    /// AlphaNote.app minimal (Info.plist + un exécutable Mach-O), non signé.
    private func makeBundle(identifier: String) throws -> URL {
        let app = try temporaryDirectory().appendingPathComponent("AlphaNote.app", isDirectory: true)
        let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": "AlphaNote",
            "CFBundleName": "AlphaNote", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "9.9.9"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let executable = macOS.appendingPathComponent("AlphaNote")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--remove-signature", executable.path]
        try process.run()
        process.waitUntilExit()
        return app
    }

    /// Signature ad hoc (« - ») : aucune clé, aucun trousseau.
    private func codesignAdHoc(_ bundle: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--sign", "-", bundle.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
