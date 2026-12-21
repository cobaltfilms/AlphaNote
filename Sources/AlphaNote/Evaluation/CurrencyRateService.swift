import Foundation

extension Notification.Name {
    /// Postée sur le thread principal quand de nouveaux taux de change sont
    /// disponibles : les éditeurs math réévaluent leurs lignes.
    static let alphaNoteCurrencyRatesDidUpdate = Notification.Name("alphaNoteCurrencyRatesDidUpdate")
}

/// Taux de change : cache synchrone (mémoire + UserDefaults, 1 h) et
/// rafraîchissement asynchrone. Jamais d'attente réseau sur le thread appelant :
/// une conversion dont le taux manque retourne nil et déclenche un
/// téléchargement en arrière-plan, puis la notification ci-dessus.
///
/// Sources (sans clé d'API) : Frankfurter (BCE, une trentaine de devises) puis
/// open.er-api.com, dont les taux complètent ceux de Frankfurter (MAD, XOF,
/// TND, AED… ne sont que chez le second).
final class CurrencyRateService: @unchecked Sendable {
    static let shared = CurrencyRateService()

    struct Snapshot: Codable {
        let base: String
        let fetchedAt: Date
        let rates: [String: Double]
        /// Vrai quand un fournisseur n'a pas répondu : une devise absente n'est
        /// alors pas « indisponible », elle peut venir au prochain essai.
        /// Facultatif pour relire les caches écrits avant ce champ, ou par les
        /// versions qui ne l'écrivaient que vrai : absent (nil), on ne sait pas
        /// si les deux fournisseurs ont répondu, il compte comme partiel.
        /// Toujours écrit désormais (false : instantané complet).
        var partial: Bool? = nil

        /// Les deux fournisseurs ont répondu : une devise absente n'est pas cotée.
        var isComplete: Bool { partial == false }
    }

    /// Devises ISO 4217 connues. Un mot de trois lettres qui n'en est pas une
    /// (« abc », « min ») n'est jamais envoyé aux fournisseurs de taux.
    static let knownCodes: Set<String> = {
        let codes = """
        AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND BOB BRL BSD BTN BWP BYN BZD
        CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD
        GNF GTQ GYD HKD HNL HTG HUF IDR ILS INR IQD IRR ISK JMD JOD JPY KES KGS KHR KMF KPW KRW KWD KYD KZT
        LAK LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MYR MZN NAD NGN NIO NOK NPR
        NZD OMR PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP
        STN SVC SYP SZL THB TJS TMT TND TOP TRY TTD TWD TZS UAH UGX USD UYU UZS VES VND VUV WST XAF XCD XOF
        XPF YER ZAR ZMW ZWL
        """
        return Set(codes.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }()

    /// Deux essais de rafraîchissement d'une même devise de base sont espacés
    /// d'au moins une minute : chaque frappe réévalue la note, et un fournisseur
    /// en panne ne doit pas recevoir une requête par touche.
    private static let minRetryInterval: TimeInterval = 60

    private let lock = NSLock()
    private var snapshots: [String: Snapshot] = [:]
    private var inFlight: Set<String> = []
    private var lastAttempt: [String: Date] = [:]
    private let defaultsKey = "currencyRatesCacheV2"
    private let maxAge: TimeInterval = 3600
    private let session: URLSession

    /// Transport injectable pour les tests.
    var fetcher: (URL) async throws -> Data

    private let persists: Bool

    init(session: URLSession = .shared, persists: Bool = true) {
        self.session = session
        self.persists = persists
        self.fetcher = { url in
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            return data
        }
        if persists { loadFromDefaults() }
    }

    // MARK: - Lecture synchrone

    /// Taux `from → to` s'il est en cache et frais. Sinon nil, et un
    /// rafraîchissement est lancé en arrière-plan.
    func rate(from: String, to: String) -> Double? {
        let base = from.uppercased()
        let quote = to.uppercased()
        if base == quote { return 1 }

        lock.lock()
        let snapshot = snapshots[base]
        lock.unlock()

        if let snapshot, Date().timeIntervalSince(snapshot.fetchedAt) < maxAge {
            if let rate = snapshot.rates[quote] { return rate }
            // Taux absent d'un instantané frais : complété seulement si un
            // fournisseur manquait à l'appel (sinon la devise n'est pas cotée).
            if !snapshot.isComplete { requestRefresh(base: base) }
            return nil
        }

        requestRefresh(base: base)
        // Un taux périmé vaut mieux que rien pendant le rafraîchissement.
        return snapshot?.rates[quote]
    }

    /// Vrai quand les deux fournisseurs ont répondu pour cette devise de base
    /// (récemment) et qu'aucun ne cote `to` : inutile d'attendre un taux.
    func isUnavailable(from: String, to: String) -> Bool {
        let base = from.uppercased()
        let quote = to.uppercased()
        if base == quote { return false }
        lock.lock()
        let snapshot = snapshots[base]
        lock.unlock()
        guard let snapshot, Date().timeIntervalSince(snapshot.fetchedAt) < maxAge else { return false }
        return snapshot.isComplete && snapshot.rates[quote] == nil
    }

    /// Vrai si une devise est connue d'un instantané (même périmé).
    func knowsCurrency(_ code: String) -> Bool {
        let upper = code.uppercased()
        lock.lock(); defer { lock.unlock() }
        if snapshots[upper] != nil { return true }
        return snapshots.values.contains { $0.rates[upper] != nil }
    }

    // MARK: - Rafraîchissement

    func requestRefresh(base: String) {
        let upper = base.uppercased()
        lock.lock()
        let known = Self.knownCodes.contains(upper) || snapshots[upper] != nil
        lock.unlock()
        guard known else { return }
        lock.lock()
        let alreadyRunning = inFlight.contains(upper)
        let tooSoon = lastAttempt[upper].map { Date().timeIntervalSince($0) < Self.minRetryInterval } ?? false
        if !alreadyRunning, !tooSoon { inFlight.insert(upper) }
        lock.unlock()
        guard !alreadyRunning, !tooSoon else { return }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.refresh(base: upper)
        }
    }

    /// Interroge tous les fournisseurs et réunit leurs taux (Frankfurter d'abord,
    /// le suivant complète les devises qu'il ne cote pas).
    @discardableResult
    func refresh(base: String) async -> Snapshot? {
        defer { markFinished(base) }
        markAttempt(base)

        var merged: [String: Double] = [:]
        var answered = 0
        var missed = 0
        for provider in Self.providers {
            guard let url = provider.url(base) else { missed += 1; continue }
            do {
                let data = try await fetcher(url)
                if let rates = provider.parse(data), !rates.isEmpty {
                    merged.merge(rates) { first, _ in first }
                    answered += 1
                } else {
                    missed += 1
                }
            } catch {
                missed += 1
            }
        }
        guard answered > 0 else { return nil }

        let snapshot = Snapshot(base: base, fetchedAt: Date(), rates: merged, partial: missed > 0)
        store(snapshot)
        await MainActor.run {
            NotificationCenter.default.post(name: .alphaNoteCurrencyRatesDidUpdate, object: nil)
        }
        return snapshot
    }

    private func markAttempt(_ base: String) {
        lock.lock()
        lastAttempt[base] = Date()
        lock.unlock()
    }

    private func markFinished(_ base: String) {
        lock.lock()
        inFlight.remove(base)
        lock.unlock()
    }

    // MARK: - Fournisseurs

    struct Provider {
        let url: (String) -> URL?
        let parse: (Data) -> [String: Double]?
    }

    static let providers: [Provider] = [
        Provider(
            url: { URL(string: "https://api.frankfurter.app/latest?from=\($0)") },
            parse: { data in
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
                return json["rates"] as? [String: Double]
            }
        ),
        Provider(
            url: { URL(string: "https://open.er-api.com/v6/latest/\($0)") },
            parse: { data in
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (json["result"] as? String) == "success" else { return nil }
                return json["rates"] as? [String: Double]
            }
        )
    ]

    // MARK: - Persistance

    private func store(_ snapshot: Snapshot) {
        lock.lock()
        snapshots[snapshot.base] = snapshot
        let all = snapshots
        lock.unlock()
        if persists, let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private func loadFromDefaults() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return }
        load(cache: data)
    }

    /// Reprend un cache écrit (UserDefaults, ou tests). Un cache illisible est ignoré.
    func load(cache data: Data) {
        guard let decoded = try? JSONDecoder().decode([String: Snapshot].self, from: data) else { return }
        lock.lock()
        snapshots = decoded
        lock.unlock()
    }

    /// Pour les tests : injecte un instantané sans réseau.
    func seed(base: String, rates: [String: Double], fetchedAt: Date = Date()) {
        store(Snapshot(base: base.uppercased(), fetchedAt: fetchedAt, rates: rates, partial: false))
    }
}
