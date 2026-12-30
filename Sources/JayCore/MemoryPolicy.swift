import Foundation

public enum MemoryVerdict: Equatable, Sendable {
    case remember
    case never(Reason)

    public enum Reason: String, Sendable {
        case privateWindow, paused, notWeb, localNetwork, sensitiveSite, excludedSite, secretField, secretAddress, savedCopy, turnedOff

        public var explanation: String {
            switch self {
            case .privateWindow: "This is a private window. Nothing here is saved."
            case .paused: "Memory is paused."
            case .notWeb: "Only web pages are remembered."
            case .localNetwork: "Pages on your own computer or network are never saved."
            case .sensitiveSite: "This looks like a bank, health, mail or password site, so it is never saved."
            case .excludedSite: "You asked Jay never to remember this site."
            case .secretField: "This page has a password or card field, so it is not saved."
            case .secretAddress: "This address contains a sign-in code or token, so it is not saved."
            case .savedCopy: "You are reading a copy Jay saved earlier."
            case .turnedOff: "Memory is turned off in Settings."
            }
        }
    }
}

/// Decides whether a page may be written to disk. Everything that stores a page asks this first.
public struct MemoryPolicy: Sendable {
    public var enabled = true
    public var pausedUntil: Date?
    public var excludedSites: [String]
    public var sensitiveSites: [String]
    /// Only the self-test sets this, so its fixture server on 127.0.0.1 can be remembered.
    public var allowLoopback = false

    public init(excludedSites: [String] = [], sensitiveSites: [String] = MemoryPolicy.defaultSensitiveSites) {
        self.excludedSites = excludedSites
        self.sensitiveSites = sensitiveSites
    }

    public static func host(_ host: String, matches site: String) -> Bool {
        let h = host.lowercased(), s = site.lowercased()
        return !s.isEmpty && (h == s || h.hasSuffix("." + s))
    }

    public func verdict(url: URL?, isPrivate: Bool, hasSecretField: Bool = false, now: Date = Date()) -> MemoryVerdict {
        if isPrivate { return .never(.privateWindow) }
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(), !host.isEmpty else {
            return .never(url?.scheme == "jay" ? .savedCopy : .notWeb)
        }
        if !(allowLoopback && WebAddress.isLoopback(host)), WebAddress.isPrivateNetwork(host) { return .never(.localNetwork) }
        if excludedSites.contains(where: { Self.host(host, matches: $0) }) { return .never(.excludedSite) }
        if sensitiveSites.contains(where: { Self.host(host, matches: $0) }) || Self.looksSensitive(host) { return .never(.sensitiveSite) }
        if Self.hasSecretInAddress(url) { return .never(.secretAddress) }
        if hasSecretField { return .never(.secretField) }
        if !enabled { return .never(.turnedOff) }
        if let pausedUntil, now < pausedUntil { return .never(.paused) }
        return .remember
    }

    /// Catches the long tail the list cannot name: "mybank.example", "webmail.example.com".
    static func looksSensitive(_ host: String) -> Bool {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return false }
        if labels.last == "bank" { return true }
        let first: Set<String> = ["webmail", "mail", "owa", "outlook", "banking", "netbanking", "onlinebanking", "ebanking", "ibank",
                                  "mychart", "patient", "patientportal", "login", "signin", "auth", "accounts", "sso", "idp", "vault"]
        if labels.count >= 3, first.contains(labels[0]) { return true }
        let name = labels.count >= 3 && labels[labels.count - 2].count <= 3 ? labels[labels.count - 3] : labels[labels.count - 2]
        return name.hasSuffix("bank") || name.hasPrefix("bankof") || name.hasSuffix("creditunion")
    }

    static func hasSecretInAddress(_ url: URL) -> Bool {
        if url.user() != nil || url.password() != nil { return true }
        let names: Set<String> = ["token", "access_token", "id_token", "refresh_token", "auth_token", "reset_token", "password", "passwd", "pwd",
                                  "otp", "session", "sessionid", "session_id", "sid", "api_key", "apikey", "client_secret", "secret", "samlresponse",
                                  "samlrequest", "magic", "invite_token", "confirmation_token", "x-amz-signature"]
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = c?.queryItems ?? []
        let keys = Set(items.map { $0.name.lowercased() })
        if !keys.isDisjoint(with: names) || (keys.contains("code") && keys.contains("state")) { return true }
        let f = (c?.fragment ?? "").lowercased()
        return f.contains("access_token=") || f.contains("id_token=")
    }

    public static let defaultSensitiveSites: [String] = [
        // Banks, cards and payments
        "chase.com", "bankofamerica.com", "wellsfargo.com", "citi.com", "citibank.com", "capitalone.com", "usbank.com", "pnc.com", "truist.com",
        "americanexpress.com", "discover.com", "ally.com", "schwab.com", "fidelity.com", "vanguard.com", "etrade.com", "robinhood.com", "coinbase.com",
        "binance.com", "kraken.com", "paypal.com", "venmo.com", "wise.com", "revolut.com", "monzo.com", "starlingbank.com", "n26.com", "barclays.co.uk",
        "hsbc.com", "hsbc.co.uk", "lloydsbank.com", "natwest.com", "santander.com", "santander.co.uk", "nationwide.co.uk", "halifax.co.uk",
        "deutsche-bank.de", "commerzbank.de", "sparkasse.de", "ing.com", "ing.de", "bnpparibas.com", "bnpparibas.net", "credit-agricole.fr",
        "societegenerale.fr", "ubs.com", "onlinesbi.sbi", "sbi.co.in", "hdfcbank.com", "icicibank.com", "axisbank.com", "kotak.com", "zerodha.com",
        "groww.in", "razorpay.com", "paytm.com", "phonepe.com", "commbank.com.au", "westpac.com.au", "anz.com", "nab.com.au", "rbc.com",
        "rbcroyalbank.com", "td.com", "scotiabank.com", "bmo.com", "cibc.com", "dbs.com", "ocbc.com", "stripe.com", "plaid.com", "mint.intuit.com",
        "turbotax.intuit.com", "irs.gov", "incometax.gov.in",
        // Health
        "mychart.com", "mychart.org", "patient.info", "kaiserpermanente.org", "kp.org", "myuhc.com", "aetna.com", "cigna.com", "anthem.com",
        "healthcare.gov", "teladoc.com", "betterhelp.com", "talkspace.com", "23andme.com", "ancestry.com", "practo.com", "nhsapp.service.nhs.uk",
        "zocdoc.com", "goodrx.com", "headspace.com", "plannedparenthood.org",
        // Mail and private messages
        "mail.google.com", "outlook.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com", "mail.yahoo.com", "proton.me",
        "protonmail.com", "icloud.com", "fastmail.com", "mail.zoho.com", "mail.aol.com", "gmx.net", "gmx.com", "tuta.com", "hey.com",
        "web.whatsapp.com", "web.telegram.org", "messenger.com", "messages.google.com", "signal.org",
        // Password managers and sign-in
        "1password.com", "1password.eu", "1password.ca", "lastpass.com", "bitwarden.com", "bitwarden.eu", "dashlane.com", "keepersecurity.com",
        "nordpass.com", "passwords.google.com", "accounts.google.com", "myaccount.google.com", "appleid.apple.com", "account.apple.com",
        "login.microsoftonline.com", "login.live.com", "account.microsoft.com", "okta.com", "auth0.com", "duosecurity.com",
    ]
}
