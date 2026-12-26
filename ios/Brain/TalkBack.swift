import CryptoKit
import Foundation

/// What Encore reads aloud, if the owner turned that on: only what they need to hear, and short.
enum TalkBack {
    /// The first sentence or two, without links and formatting.
    static func short(_ text: String, most: Int = 160) -> String {
        var words = text.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\b[a-z]+://\S+"#, with: "a link", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"[*_`#]+"#, with: "", options: .regularExpression)
        words = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.count > most else { return words }
        var out = ""
        words.enumerateSubstrings(in: words.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let sentence, out.count + sentence.count <= most else { stop = true; return }
            out += sentence
        }
        if out.isEmpty {   // One very long sentence ends at a whole word.
            for word in words.split(separator: " ") { if out.count + word.count + 1 > most { break }; out += (out.isEmpty ? "" : " ") + word }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}

/// One speech model at OpenRouter, from its public list, so new ones appear by themselves.
struct VoiceModel: Identifiable, Equatable, Sendable {
    let id: String, name: String, voices: [String], speeds: ClosedRange<Double>?, styled: Bool, languages: [String]
    /// In dollars for 1,000 characters. Nil when it is charged by the length of the sound.
    var price: Double?

    static func list(_ speech: Data, prices: Data?) -> [VoiceModel] {
        func rows(_ data: Data?) -> [[String: Any]] {
            guard let data, let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            return all["data"] as? [[String: Any]] ?? []
        }
        var cost = [String: Double]()
        for row in rows(prices) {
            guard let id = row["id"] as? String, let price = row["pricing"] as? [String: Any], let each = Double(price["prompt"] as? String ?? "") else { continue }
            if (Double(price["completion"] as? String ?? "0") ?? 0) == 0 { cost[id] = each * 1000 }
        }
        return rows(speech).compactMap { row in
            guard let id = row["id"] as? String, let out = (row["output_modalities"] as? [[String: Any]])?.first(where: { $0["type"] as? String == "speech" }),
                  let can = out["supported_parameters"] as? [String: Any],
                  ((can["response_format"] as? [String: Any])?["values"] as? [String])?.contains("pcm") == true else { return nil }
            let speed = can["speed"] as? [String: Any]
            var speeds: ClosedRange<Double>?
            if let least = speed?["min"] as? Double, let most = speed?["max"] as? Double, least < most { speeds = least...most }
            return VoiceModel(id: id, name: row["name"] as? String ?? id, voices: (can["voice"] as? [String: Any])?["values"] as? [String] ?? [], speeds: speeds,
                              styled: can["instructions"] != nil, languages: out["languages"] as? [String] ?? [], price: cost[id])
        }
    }
    /// Voice ids are written for computers.
    static func readable(_ voice: String) -> String {
        String(voice.prefix { $0 != ":" }).replacingOccurrences(of: "_", with: " ")
    }
    var cost: String {
        guard let price else { return "Charged by length" }
        return price == 0 ? "Free" : String(format: "$%.3f for 1,000 characters", price)
    }
    /// The voice to use: the owner's if this model has it.
    func voice(_ wanted: String) -> String { voices.isEmpty || voices.contains(wanted) ? wanted : voices[0] }
}

/// The sound as it comes: 16 bits a sample, one channel.
struct SoundFormat: Equatable {
    var rate = 24_000.0, channels = 1
    /// From the answer's type, such as `audio/pcm;rate=24000;channels=1`. HeyGen's is known to be 44.1 kHz.
    static func read(_ type: String?, model: String) -> SoundFormat {
        var format = SoundFormat(rate: model.hasPrefix("heygen/") ? 44_100 : 24_000)
        for part in (type ?? "").lowercased().split(separator: ";") {
            let pair = part.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, let value = Double(pair[1]) else { continue }
            if pair[0] == "rate", (8_000...96_000).contains(value) { format.rate = value }
            if pair[0] == "channels", value == 1 || value == 2 { format.channels = Int(value) }
        }
        return format
    }
}

/// The sample sentence in each voice, kept so that hearing it again costs nothing. What Encore really says is never kept.
/// iOS may clear the folder when space is short; then the next play fetches it again.
struct Recording: Codable, Equatable {
    var rate: Double, channels: Int, sound: Data
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Samples")

    /// Any other text, model, voice, speed or style is another recording.
    static func name(_ text: String, model: String, voice: String, speed: Double?, style: String) -> String {
        let all = (try? JSONEncoder().encode([text, model, voice, String(format: "%.2f", speed ?? 1), style])) ?? Data()
        return SHA256.hash(data: all).map { String(format: "%02x", $0) }.joined()
    }
    static func read(_ name: String, in folder: URL = folder) -> Recording? {
        guard let data = try? Data(contentsOf: folder.appending(path: name)), let found = try? PropertyListDecoder().decode(Recording.self, from: data),
              found.rate > 0, (1...2).contains(found.channels), found.sound.count > 200 else { return nil }
        return found
    }
    func save(_ name: String, in folder: URL = folder) {
        let writer = PropertyListEncoder()
        writer.outputFormat = .binary
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? writer.encode(self).write(to: folder.appending(path: name), options: .atomic)
    }
}

extension OpenRouter {
    func speech(_ text: String, model: String, voice: String, speed: Double?, style: String) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/audio/speech")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": model, "input": text, "response_format": "pcm"]
        if !voice.isEmpty { body["voice"] = voice }
        if let speed, speed != 1 { body["speed"] = speed }
        if !style.isEmpty { body["instructions"] = style }
        if privately { body["provider"] = ["data_collection": "deny", "zdr": true] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    static func voiceModels() async throws -> [VoiceModel] {
        // Public lists: no key goes along.
        async let speech = URLSession.shared.data(from: URL(string: "https://openrouter.ai/api/v1/audio/speech/models")!)
        async let prices = URLSession.shared.data(from: URL(string: "https://openrouter.ai/api/v1/models?output_modalities=speech")!)
        let found = VoiceModel.list(try await speech.0, prices: try? await prices.0)
        guard !found.isEmpty else { throw MindProblem(kind: .other, message: "OpenRouter’s list of voices didn’t load.") }
        return found.sorted { $0.name < $1.name }
    }
}
