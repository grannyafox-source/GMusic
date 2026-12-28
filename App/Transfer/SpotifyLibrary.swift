import AuthenticationServices
import CryptoKit
import Foundation
import UIKit
import LyricsKit

/// Reads the user's own playlists and liked songs through Spotify's official Web API, with their own app's client ID.
/// The sign-in happens on Spotify's page and the token is forgotten when the transfer ends.
@MainActor
final class SpotifyLibrary: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let redirect = "gmusic-transfer://callback"
    enum Problem: LocalizedError {
        case signIn(String), refused(Int)
        var errorDescription: String? {
            switch self {
            case .signIn(let why): return "Spotify sign-in did not finish. \(why)"
            case .refused(let code): return code == 403 ? "Spotify refused. New Spotify apps need the owner to have Premium, and your account must be added to the app." : "Spotify answered with error \(code)."
            }
        }
    }
    private var token = ""
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    func read(clientID: String, progress: @escaping (String) -> Void) async throws -> [TransferList] {
        try await signIn(clientID)
        defer { token = "" }
        progress("Reading liked songs")
        var lists = [TransferList(name: "Spotify Liked Songs", tracks: try await songs("https://api.spotify.com/v1/me/tracks?limit=50"))]
        var next: String? = "https://api.spotify.com/v1/me/playlists?limit=50"
        while let address = next {
            let page = try await get(address)
            for item in page["items"] as? [[String: Any]] ?? [] {
                guard let id = item["id"] as? String, let name = item["name"] as? String else { continue }
                progress("Reading \(name)")
                // A playlist the account may not read is left out instead of ending the transfer.
                if let tracks = try? await songs("https://api.spotify.com/v1/playlists/\(id)/items?limit=50") { lists.append(TransferList(name: name, tracks: tracks)) }
            }
            next = page["next"] as? String
        }
        return lists.filter { !$0.tracks.isEmpty }
    }

    private func signIn(_ clientID: String) async throws {
        let verifier = Data((0..<48).map { _ in UInt8.random(in: 0...255) }).urlSafe, state = UUID().uuidString
        var ask = URLComponents(string: "https://accounts.spotify.com/authorize")!
        ask.queryItems = [.init(name: "client_id", value: clientID), .init(name: "response_type", value: "code"), .init(name: "redirect_uri", value: Self.redirect), .init(name: "state", value: state),
                          .init(name: "scope", value: "playlist-read-private playlist-read-collaborative user-library-read"),
                          .init(name: "code_challenge_method", value: "S256"), .init(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).urlSafe)]
        let back: URL = try await withCheckedThrowingContinuation { done in
            let session = ASWebAuthenticationSession(url: ask.url!, callbackURLScheme: "gmusic-transfer") { url, error in
                if let url { done.resume(returning: url) } else { done.resume(throwing: Problem.signIn(error?.localizedDescription ?? "")) }
            }
            session.presentationContextProvider = self
            self.session = session
            session.start()
        }
        let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state, let code = items.first(where: { $0.name == "code" })?.value else {
            throw Problem.signIn(items.first { $0.name == "error" }?.value ?? "The answer was not valid.")
        }
        var form = URLComponents()
        form.queryItems = [.init(name: "grant_type", value: "authorization_code"), .init(name: "code", value: code), .init(name: "redirect_uri", value: Self.redirect), .init(name: "client_id", value: clientID), .init(name: "code_verifier", value: verifier)]
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery.map { Data($0.utf8) }
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let new = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["access_token"] as? String else { throw Problem.signIn("Check the client ID and the redirect address.") }
        token = new
    }

    private func songs(_ start: String) async throws -> [TrackIdentity] {
        var out: [TrackIdentity] = [], next: String? = start
        while let address = next {
            let page = try await get(address)
            for row in page["items"] as? [[String: Any]] ?? [] {
                // The field was renamed from "track" to "item" in 2026.
                guard let song = (row["item"] ?? row["track"]) as? [String: Any], let title = song["name"] as? String, (song["type"] as? String ?? "track") == "track" else { continue }
                let artists = (song["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                out.append(TrackIdentity(title: title, artist: artists.joined(separator: ", "), album: (song["album"] as? [String: Any])?["name"] as? String,
                                         duration: (song["duration_ms"] as? Double).map { $0 / 1000 }, isrc: (song["external_ids"] as? [String: Any])?["isrc"] as? String))
            }
            next = page["next"] as? String
        }
        return out
    }
    private func get(_ address: String) async throws -> [String: Any] {
        // The token is only ever sent to Spotify, whatever address a page names.
        guard let url = URL(string: address), url.host() == "api.spotify.com" else { return [:] }
        for _ in 0..<4 {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse, code = http?.statusCode ?? 0
            if code == 429 { try await Task.sleep(for: .seconds(min(30, Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 3) + 0.5)); continue }
            guard code == 200 else { throw Problem.refused(code) }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }
        throw Problem.refused(429)
    }
}

private extension Data {
    var urlSafe: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}
