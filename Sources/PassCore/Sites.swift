import Foundation

/// Host names from entries, for site icons and the health report. Nothing here touches the network.
public enum SiteHost {
    /// The host of a `url:` value, lowercased, without "www." or a port. Accepts values without a
    /// scheme ("github.com/login"). Nil for things that aren't web addresses.
    public static func from(url value: String) -> String? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              var host = components.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return isPlausibleHost(host) ? host : nil
    }

    /// Whether a `url:` value uses plain http (not https).
    public static func isInsecure(url value: String) -> Bool {
        value.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://")
    }

    /// The host an entry name stands for, when the name is a domain: pass users often name entries
    /// `web/github.com`. File-like names ("notes.txt", "id_rsa.pub") are not hosts.
    public static func guess(fromEntryName name: String) -> String? {
        let lower = name.lowercased()
        let host = lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
        guard isPlausibleHost(host), let tld = host.split(separator: ".").last,
              !fileExtensions.contains(String(tld)) else { return nil }
        return host
    }

    /// Hosts on your own network, where http is normal and there's no site to check.
    public static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa")
            || host.hasSuffix(".internal") || host.hasSuffix(".localhost") { return true }
        if host.contains(":") || host.hasPrefix("[") { return true } // IPv6 literals: never fetched
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return !host.contains(".") } // a bare name like "router"
        switch (parts[0], parts[1]) {
        case (0, _), (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31), (100, 64...127), (198, 18...19): return true // private, carrier-grade NAT, benchmarking
        case (224..., _): return true // multicast and reserved
        default: return false
        }
    }

    /// Letters, digits and hyphens in dot-separated labels, with an alphabetic last label
    /// (or an IPv4 address).
    static func isPlausibleHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, host.count <= 253,
              labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } })
        else { return false }
        let last = labels.last!
        return last.allSatisfy(\.isLetter) || (labels.count == 4 && labels.allSatisfy { Int($0) != nil })
    }

    static let fileExtensions: Set<String> = [
        "txt", "md", "pdf", "png", "jpg", "jpeg", "gif", "key", "pem", "pub", "gpg", "asc", "json", "xml", "csv",
        "doc", "docx", "xls", "xlsx", "zip", "conf", "cfg", "ini", "yml", "yaml", "env", "p12", "pfx", "crt", "der",
    ]

    /// Whether `host` is `domain` or a subdomain of it.
    public static func host(_ host: String, isIn domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }
}

/// Popular sites known to support one-time codes from an authenticator app (TOTP). Built in and
/// deliberately incomplete: the health report says "known to support", and a site missing from
/// the list is simply not flagged. Nothing is looked up online.
public enum TwoFactorSites {
    public static func supportsOneTimeCodes(_ host: String) -> Bool {
        domains.contains { SiteHost.host(host, isIn: $0) }
    }

    public static let domains: [String] = """
    1password.com airtable.com amazon.com asana.com atlassian.com auth0.com backblaze.com binance.com
    bitbucket.org bitwarden.com box.com canva.com cloudflare.com codeberg.org coinbase.com crypto.com
    datadoghq.com digitalocean.com discord.com docker.com dropbox.com dynadot.com ea.com epicgames.com
    etsy.com evernote.com facebook.com fastmail.com figma.com firefox.com fly.io gandi.net gemini.com
    github.com gitlab.com godaddy.com google.com hackerone.com heroku.com hetzner.com hostinger.com
    hover.com hubspot.com instagram.com jetbrains.com kickstarter.com kraken.com linkedin.com linode.com
    live.com login.gov mailchimp.com mailgun.com mastodon.social microsoft.com mozilla.org namecheap.com
    namesilo.com netlify.com newrelic.com nintendo.com notion.so npmjs.com okta.com outlook.com ovh.com
    pagerduty.com patreon.com paypal.com pinterest.com plex.tv porkbun.com proton.me protonmail.com
    pypi.org reddit.com render.com robinhood.com roblox.com salesforce.com sendgrid.com sentry.io
    shopify.com slack.com snapchat.com squarespace.com sr.ht steampowered.com stripe.com tiktok.com
    trello.com tumblr.com tutanota.com twilio.com twitch.tv twitter.com ubisoft.com ubuntu.com vercel.com
    vultr.com wikipedia.org wix.com wordpress.com x.com yahoo.com zendesk.com zoom.us
    """.split(whereSeparator: \.isWhitespace).map(String.init)
}
