//
//  DropletAutoEQ.swift
//  AdvancedAudioControl
//
//  AutoEQ parametric headphone/speaker correction ported from ronitsingh10/FineTune:
//  - EqualizerAPO ParametricEQ.txt parser (PK/PEQ, LS/LSC, HS/HSC + Preamp)
//  - RBJ peaking, low-shelf, and high-shelf biquad math with bilinear pre-warping
//  - Wait-free RT-safe DropletAutoEQProcessor (zero allocations on audio thread)
//  - GitHub AutoEQ catalog fetcher & local .txt importer cached in droplet container
//

import Accelerate
import Foundation
import os

// MARK: - Models

public struct DropletAutoEQFilter: Codable, Equatable, Sendable {
    public enum FilterType: String, Codable, Sendable {
        case peaking, lowShelf, highShelf
    }

    public let type: FilterType
    public let frequency: Double
    public let gainDB: Float
    public let q: Double

    public init(type: FilterType, frequency: Double, gainDB: Float, q: Double) {
        self.type = type
        self.frequency = frequency
        self.gainDB = gainDB
        self.q = q
    }
}

public enum DropletAutoEQSource: String, Codable, Sendable {
    case imported, fetched
}

public struct DropletAutoEQProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let source: DropletAutoEQSource
    public let preampDB: Float
    public let filters: [DropletAutoEQFilter]
    public let measuredBy: String?
    public var optimizedSampleRate: Double

    public static let maxFilters = 10

    public init(
        id: String,
        name: String,
        source: DropletAutoEQSource,
        preampDB: Float,
        filters: [DropletAutoEQFilter],
        measuredBy: String? = nil,
        optimizedSampleRate: Double = 48_000
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.preampDB = preampDB
        self.filters = filters
        self.measuredBy = measuredBy
        self.optimizedSampleRate = optimizedSampleRate
    }

    public func validated() -> DropletAutoEQProfile {
        let validFilters = filters.filter { $0.frequency > 0 && $0.q > 0 && abs($0.gainDB) <= 30 }
        let clampedPreamp = max(-30, min(30, preampDB))
        return DropletAutoEQProfile(
            id: id,
            name: name,
            source: source,
            preampDB: clampedPreamp,
            filters: Array(validFilters.prefix(Self.maxFilters)),
            measuredBy: measuredBy,
            optimizedSampleRate: optimizedSampleRate
        )
    }
}

public struct DropletAutoEQCatalogEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let measuredBy: String
    public let relativePath: String
}

public struct DropletAutoEQSelection: Codable, Equatable, Sendable {
    public let profileID: String
    public var isEnabled: Bool

    public init(profileID: String, isEnabled: Bool = true) {
        self.profileID = profileID
        self.isEnabled = isEnabled
    }
}

public struct DropletCustomEQPreset: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var eq: DropletThreeBandEQ

    public init(id: String = UUID().uuidString, name: String, eq: DropletThreeBandEQ) {
        self.id = id
        self.name = name
        self.eq = eq
    }
}

// MARK: - ParametricEQ.txt Parser

enum DropletAutoEQParser {
    static func parse(
        text: String,
        name: String,
        source: DropletAutoEQSource,
        measuredBy: String? = nil,
        id: String? = nil
    ) -> DropletAutoEQProfile? {
        var preampDB: Float = 0
        var filters: [DropletAutoEQFilter] = []

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }

            let lower = trimmed.lowercased()
            if lower.hasPrefix("preamp:") {
                preampDB = parsePreamp(trimmed)
            } else if lower.hasPrefix("filter") {
                if let filter = parseFilterLine(trimmed) {
                    filters.append(filter)
                }
            }
        }

        if filters.count > DropletAutoEQProfile.maxFilters {
            filters = Array(filters.prefix(DropletAutoEQProfile.maxFilters))
        }
        guard !filters.isEmpty else { return nil }

        let resolvedID = id ?? (source == .fetched ? slugify(name) : UUID().uuidString)
        return DropletAutoEQProfile(
            id: resolvedID,
            name: name,
            source: source,
            preampDB: preampDB,
            filters: filters,
            measuredBy: measuredBy
        )
    }

    private static func parsePreamp(_ line: String) -> Float {
        let parts = line.components(separatedBy: ":").dropFirst()
        guard let valuePart = parts.first else { return 0 }
        let tokens = valuePart.split(whereSeparator: { $0.isWhitespace })
        guard let first = tokens.first, let value = Float(first) else { return 0 }
        return max(-30, min(30, value))
    }

    private static func parseFilterLine(_ line: String) -> DropletAutoEQFilter? {
        let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.contains(where: { $0.uppercased() == "ON" }) else { return nil }
        guard let typeToken = tokens.first(where: { isFilterType($0) }),
              let type = parseFilterType(typeToken),
              let frequency = extractValue(after: "Fc", in: tokens),
              let gainDB = extractValue(after: "Gain", in: tokens),
              let q = extractValue(after: "Q", in: tokens) else {
            return nil
        }
        guard frequency > 0, q > 0, abs(gainDB) <= 30 else { return nil }
        return DropletAutoEQFilter(type: type, frequency: Double(frequency), gainDB: gainDB, q: Double(q))
    }

    private static func isFilterType(_ token: String) -> Bool {
        ["PK", "PEQ", "LS", "LSC", "HS", "HSC"].contains(token.uppercased())
    }

    private static func parseFilterType(_ token: String) -> DropletAutoEQFilter.FilterType? {
        switch token.uppercased() {
        case "PK", "PEQ": return .peaking
        case "LS", "LSC": return .lowShelf
        case "HS", "HSC": return .highShelf
        default: return nil
        }
    }

    private static func extractValue(after keyword: String, in tokens: [String]) -> Float? {
        guard let index = tokens.firstIndex(where: { $0.caseInsensitiveCompare(keyword) == .orderedSame }),
              index + 1 < tokens.count else { return nil }
        return Float(tokens[index + 1])
    }

    static func slugify(_ name: String) -> String {
        name.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
    }
}

// MARK: - RBJ Shelf & Parametric Biquad Math

enum DropletAutoEQMath {
    static func preWarpFrequency(_ freq: Double, from sourceRate: Double, to targetRate: Double) -> Double {
        guard sourceRate > 0, targetRate > 0, abs(sourceRate - targetRate) > 1.0 else { return freq }
        let analogFreq = (sourceRate / .pi) * tan(.pi * freq / sourceRate)
        return (targetRate / .pi) * atan(.pi * analogFreq / targetRate)
    }

    static func lowShelfCoefficients(
        frequency: Double,
        gainDB: Float,
        q: Double,
        sampleRate: Double
    ) -> [Double] {
        let A = pow(10.0, Double(gainDB) / 40.0)
        let omega = 2.0 * .pi * frequency / sampleRate
        let sinW = sin(omega)
        let cosW = cos(omega)
        let alpha = sinW / (2.0 * q)
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha

        let b0 = A * ((A + 1.0) - (A - 1.0) * cosW + twoSqrtAAlpha)
        let b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosW)
        let b2 = A * ((A + 1.0) - (A - 1.0) * cosW - twoSqrtAAlpha)
        let a0 = (A + 1.0) + (A - 1.0) * cosW + twoSqrtAAlpha
        let a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosW)
        let a2 = (A + 1.0) + (A - 1.0) * cosW - twoSqrtAAlpha

        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    static func highShelfCoefficients(
        frequency: Double,
        gainDB: Float,
        q: Double,
        sampleRate: Double
    ) -> [Double] {
        let A = pow(10.0, Double(gainDB) / 40.0)
        let omega = 2.0 * .pi * frequency / sampleRate
        let sinW = sin(omega)
        let cosW = cos(omega)
        let alpha = sinW / (2.0 * q)
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha

        let b0 = A * ((A + 1.0) + (A - 1.0) * cosW + twoSqrtAAlpha)
        let b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosW)
        let b2 = A * ((A + 1.0) + (A - 1.0) * cosW - twoSqrtAAlpha)
        let a0 = (A + 1.0) - (A - 1.0) * cosW + twoSqrtAAlpha
        let a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosW)
        let a2 = (A + 1.0) - (A - 1.0) * cosW - twoSqrtAAlpha

        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    static func coefficientsForAutoEQFilters(
        _ filters: [DropletAutoEQFilter],
        sampleRate: Double,
        profileOptimizedRate: Double = 48_000
    ) -> [Double] {
        var allCoeffs: [Double] = []
        allCoeffs.reserveCapacity(filters.count * 5)
        let needsPreWarp = abs(profileOptimizedRate - sampleRate) > 1.0

        for filter in filters {
            var frequency = filter.frequency
            if needsPreWarp {
                frequency = preWarpFrequency(frequency, from: profileOptimizedRate, to: sampleRate)
            }
            if frequency <= 0 || frequency >= sampleRate * 0.5 {
                allCoeffs.append(contentsOf: [1.0, 0.0, 0.0, 0.0, 0.0])
                continue
            }

            let coeffs: [Double]
            switch filter.type {
            case .peaking:
                let (b0, b1, b2, a1, a2) = DropletBiquadMath.peakingCoefficients(
                    frequency: frequency,
                    gainDB: filter.gainDB,
                    q: filter.q,
                    sampleRate: sampleRate
                )
                coeffs = [b0, b1, b2, a1, a2]
            case .lowShelf:
                coeffs = lowShelfCoefficients(
                    frequency: frequency,
                    gainDB: filter.gainDB,
                    q: filter.q,
                    sampleRate: sampleRate
                )
            case .highShelf:
                coeffs = highShelfCoefficients(
                    frequency: frequency,
                    gainDB: filter.gainDB,
                    q: filter.q,
                    sampleRate: sampleRate
                )
            }
            allCoeffs.append(contentsOf: coeffs)
        }
        return allCoeffs
    }
}

// MARK: - Wait-Free RT-Safe Parametric AutoEQ Processor

final class DropletAutoEQProcessor: @unchecked Sendable {
    private let maxSections = DropletAutoEQProfile.maxFilters
    private let maxFrames = 4096

    private struct PendingState {
        var setup: vDSP_biquad_Setup? = nil
        var isEnabled: Bool = false
        var preampGain: Float = 1.0
        var resetDelays: Bool = false
        var generation: UInt64 = 0
    }

    private var handoffLock = os_unfair_lock_s()
    private var pending = PendingState()
    private var appliedGeneration: UInt64 = 0
    private var retiredSetups: [(generation: UInt64, setup: vDSP_biquad_Setup)] = []

    // RT-thread-only state
    private var activeSetup: vDSP_biquad_Setup?
    private var activeEnabled: Bool = false
    private var activePreampGain: Float = 1.0
    private var rtAppliedGeneration: UInt64 = 0
    private var delayLeft: UnsafeMutablePointer<Float>
    private var delayRight: UnsafeMutablePointer<Float>
    private var leftOut: UnsafeMutablePointer<Float>
    private var rightOut: UnsafeMutablePointer<Float>
    private let delayLen: Int

    // Control-thread state
    private var controlLock = os_unfair_lock_s()
    private var _sampleRate: Double
    private var _currentProfile: DropletAutoEQProfile?
    private var _preampEnabled: Bool = true
    private var hasInitializedSetup: Bool = false

    init(sampleRate: Double) {
        self._sampleRate = sampleRate > 0 ? sampleRate : 48_000
        self.delayLen = (maxSections * 2) + 2

        delayLeft = .allocate(capacity: delayLen)
        delayRight = .allocate(capacity: delayLen)
        delayLeft.initialize(repeating: 0, count: delayLen)
        delayRight.initialize(repeating: 0, count: delayLen)

        leftOut = .allocate(capacity: maxFrames)
        rightOut = .allocate(capacity: maxFrames)
        leftOut.initialize(repeating: 0, count: maxFrames)
        rightOut.initialize(repeating: 0, count: maxFrames)
    }

    deinit {
        if let setup = pending.setup {
            vDSP_biquad_DestroySetup(setup)
            pending.setup = nil
        }
        for entry in retiredSetups {
            vDSP_biquad_DestroySetup(entry.setup)
        }
        retiredSetups.removeAll()
        delayLeft.deallocate()
        delayRight.deallocate()
        leftOut.deallocate()
        rightOut.deallocate()
    }

    func updateProfile(_ profile: DropletAutoEQProfile?, preampEnabled: Bool, force: Bool = false) {
        os_unfair_lock_lock(&controlLock)
        let sampleRate = _sampleRate
        if hasInitializedSetup && !force,
           profile == _currentProfile,
           preampEnabled == _preampEnabled {
            os_unfair_lock_unlock(&controlLock)
            return
        }
        hasInitializedSetup = true
        _currentProfile = profile
        _preampEnabled = preampEnabled
        os_unfair_lock_unlock(&controlLock)

        guard let validated = profile?.validated(), !validated.filters.isEmpty else {
            publishState(newSetup: nil, isEnabled: false, preampGain: 1.0, resetDelays: force)
            return
        }

        let coeffs = DropletAutoEQMath.coefficientsForAutoEQFilters(
            validated.filters,
            sampleRate: sampleRate,
            profileOptimizedRate: validated.optimizedSampleRate
        )
        guard let newSetup = coeffs.withUnsafeBufferPointer({ ptr in
            vDSP_biquad_CreateSetup(ptr.baseAddress!, vDSP_Length(validated.filters.count))
        }) else {
            return
        }

        let preampLinear: Float = preampEnabled ? powf(10.0, validated.preampDB / 20.0) : 1.0
        publishState(newSetup: newSetup, isEnabled: true, preampGain: preampLinear, resetDelays: force)
    }

    func updateSampleRate(_ rate: Double) {
        guard rate > 0 else { return }
        os_unfair_lock_lock(&controlLock)
        guard abs(rate - _sampleRate) > 1.0 else {
            os_unfair_lock_unlock(&controlLock)
            return
        }
        _sampleRate = rate
        let profile = _currentProfile
        let preamp = _preampEnabled
        os_unfair_lock_unlock(&controlLock)

        updateProfile(profile, preampEnabled: preamp, force: true)
    }

    private func publishState(
        newSetup: vDSP_biquad_Setup?,
        isEnabled: Bool,
        preampGain: Float,
        resetDelays: Bool
    ) {
        var toDestroy: [vDSP_biquad_Setup] = []

        os_unfair_lock_lock(&handoffLock)
        let prevGen = pending.generation
        if let previousSetup = pending.setup {
            retiredSetups.append((generation: prevGen, setup: previousSetup))
        }
        let nextGen = prevGen &+ 1
        pending = PendingState(
            setup: newSetup,
            isEnabled: isEnabled,
            preampGain: preampGain,
            resetDelays: pending.resetDelays || resetDelays,
            generation: nextGen
        )

        let confirmedRTGen = appliedGeneration
        if !retiredSetups.isEmpty {
            var remaining: [(generation: UInt64, setup: vDSP_biquad_Setup)] = []
            remaining.reserveCapacity(retiredSetups.count)
            for entry in retiredSetups {
                if confirmedRTGen > entry.generation {
                    toDestroy.append(entry.setup)
                } else {
                    remaining.append(entry)
                }
            }
            retiredSetups = remaining
        }
        os_unfair_lock_unlock(&handoffLock)

        for stale in toDestroy {
            vDSP_biquad_DestroySetup(stale)
        }
    }

    @discardableResult
    func processInterleavedStereo(_ buffer: UnsafeMutablePointer<Float>, frameCount: Int) -> Bool {
        if os_unfair_lock_trylock(&handoffLock) {
            if pending.generation != rtAppliedGeneration {
                activeSetup = pending.setup
                activeEnabled = pending.isEnabled
                activePreampGain = pending.preampGain
                if pending.resetDelays {
                    delayLeft.initialize(repeating: 0, count: delayLen)
                    delayRight.initialize(repeating: 0, count: delayLen)
                    pending.resetDelays = false
                }
                rtAppliedGeneration = pending.generation
                appliedGeneration = pending.generation
            }
            os_unfair_lock_unlock(&handoffLock)
        }

        guard activeEnabled, let setup = activeSetup, frameCount > 0 else {
            return false
        }

        let sampleCount = frameCount * 2
        if abs(activePreampGain - 1.0) > 0.0001 {
            var gain = activePreampGain
            vDSP_vsmul(buffer, 1, &gain, buffer, 1, vDSP_Length(sampleCount))
        }

        var offset = 0
        while offset < frameCount {
            let chunk = min(maxFrames, frameCount - offset)
            let base = buffer.advanced(by: offset * 2)
            vDSP_biquad(setup, delayLeft, base, 2, leftOut, 1, vDSP_Length(chunk))
            vDSP_biquad(setup, delayRight, base.advanced(by: 1), 2, rightOut, 1, vDSP_Length(chunk))

            for i in 0..<chunk {
                let l = leftOut[i]
                let r = rightOut[i]
                base[i * 2] = l.isFinite ? l : 0
                base[i * 2 + 1] = r.isFinite ? r : 0
            }
            offset += chunk
        }
        return true
    }
}

// MARK: - Catalog & Profile Cache Service (Container-Scoped)

@MainActor
@Observable
public final class DropletAutoEQCatalogService {
    public enum FetchState: Equatable, Sendable {
        case idle, loading, loaded, error(String)
    }

    public private(set) var catalogState: FetchState = .idle
    public private(set) var catalog: [DropletAutoEQCatalogEntry] = []
    public private(set) var savedProfiles: [String: DropletAutoEQProfile] = [:]

    private static let indexURL = URL(string: "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/INDEX.md")!
    private static let profileBaseURL = "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/"
    nonisolated private static let sourcePriority = [
        "oratory1990", "crinacle", "Rtings", "Innerfidelity", "Super Review", "Headphone.com Legacy"
    ]
    private static let catalogTTL: TimeInterval = 7 * 24 * 3600

    private var rootDirectory: URL
    private let logger = Logger(subsystem: "app.getdroppy.droplet.advanced-audio-control", category: "AutoEQ")

    public init(containerDirectory: URL? = nil) {
        self.rootDirectory = (containerDirectory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("AutoEQ", isDirectory: true)
        loadSavedProfilesFromDisk()
    }

    public func updateContainerDirectory(_ containerDirectory: URL) {
        let nextRoot = containerDirectory.appendingPathComponent("AutoEQ", isDirectory: true)
        guard nextRoot != rootDirectory else { return }
        rootDirectory = nextRoot
        loadSavedProfilesFromDisk()
    }

    private var catalogCacheURL: URL { rootDirectory.appendingPathComponent("autoeq-catalog.json") }
    private var profilesDirectory: URL { rootDirectory.appendingPathComponent("profiles", isDirectory: true) }

    public func profile(forID id: String) -> DropletAutoEQProfile? {
        savedProfiles[id]
    }

    public func mergeSavedProfiles(_ profiles: [String: DropletAutoEQProfile]) {
        for (id, profile) in profiles where savedProfiles[id] == nil {
            savedProfiles[id] = profile
        }
    }

    public func saveProfile(_ profile: DropletAutoEQProfile) {
        savedProfiles[profile.id] = profile
        saveProfileToDisk(profile)
    }

    public func deleteProfile(id: String) {
        savedProfiles.removeValue(forKey: id)
        let url = profilesDirectory.appendingPathComponent("\(id).json")
        try? FileManager.default.removeItem(at: url)
    }

    public func loadCatalogIfNeeded() async {
        if catalogState == .loaded || catalogState == .loading { return }
        if let cached = loadCatalogFromCache(), !cached.isEmpty {
            catalog = cached
            catalogState = .loaded
            if isCatalogCacheStale() {
                Task { @MainActor [weak self] in
                    await self?.refreshCatalogFromGitHub()
                }
            }
            return
        }
        await refreshCatalogFromGitHub()
    }

    public func refreshCatalogFromGitHub() async {
        catalogState = .loading
        do {
            let (data, response) = try await URLSession.shared.data(from: Self.indexURL)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else {
                catalogState = .error("Failed to fetch AutoEQ catalog")
                return
            }
            let entries = Self.parseIndexMarkdown(text)
            catalog = entries
            catalogState = .loaded
            saveCatalogToCache(entries)
        } catch {
            logger.error("AutoEQ catalog fetch failed: \(error.localizedDescription)")
            catalogState = .error(error.localizedDescription)
        }
    }

    public func fetchProfile(for entry: DropletAutoEQCatalogEntry) async -> DropletAutoEQProfile? {
        if let existing = savedProfiles[entry.id] {
            return existing
        }
        let encodedPath = entry.relativePath
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry.relativePath
        let fileName = "\(entry.name) ParametricEQ.txt"
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "\(entry.name) ParametricEQ.txt"
        guard let url = URL(string: "\(Self.profileBaseURL)\(encodedPath)/\(fileName)") else {
            return nil
        }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let text = String(data: data, encoding: .utf8),
                  let parsed = DropletAutoEQParser.parse(
                      text: text,
                      name: entry.name,
                      source: .fetched,
                      measuredBy: entry.measuredBy,
                      id: entry.id
                  ) else {
                return nil
            }
            savedProfiles[parsed.id] = parsed
            saveProfileToDisk(parsed)
            return parsed
        } catch {
            logger.error("AutoEQ profile fetch failed for \(entry.name): \(error.localizedDescription)")
            return nil
        }
    }

    public func importProfile(from fileURL: URL) -> DropletAutoEQProfile? {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }

        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        let cleanName = baseName.replacingOccurrences(of: " ParametricEQ", with: "")
        guard let parsed = DropletAutoEQParser.parse(text: text, name: cleanName, source: .imported) else {
            return nil
        }
        savedProfiles[parsed.id] = parsed
        saveProfileToDisk(parsed)
        return parsed
    }

    // MARK: - Persistence

    private func loadSavedProfilesFromDisk() {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: profilesDirectory,
            includingPropertiesForKeys: nil
        ) else { return }
        var loaded: [String: DropletAutoEQProfile] = [:]
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let profile = try? JSONDecoder().decode(DropletAutoEQProfile.self, from: data) {
                loaded[profile.id] = profile
            }
        }
        savedProfiles = loaded
    }

    private func saveProfileToDisk(_ profile: DropletAutoEQProfile) {
        try? FileManager.default.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
        let url = profilesDirectory.appendingPathComponent("\(profile.id).json")
        if let data = try? JSONEncoder().encode(profile) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func loadCatalogFromCache() -> [DropletAutoEQCatalogEntry]? {
        guard let data = try? Data(contentsOf: catalogCacheURL) else { return nil }
        return try? JSONDecoder().decode([DropletAutoEQCatalogEntry].self, from: data)
    }

    private func saveCatalogToCache(_ entries: [DropletAutoEQCatalogEntry]) {
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: catalogCacheURL, options: .atomic)
        }
    }

    private func isCatalogCacheStale() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: catalogCacheURL.path),
              let modDate = attrs[.modificationDate] as? Date else { return true }
        return Date().timeIntervalSince(modDate) > Self.catalogTTL
    }

    private nonisolated static func parseIndexMarkdown(_ markdown: String) -> [DropletAutoEQCatalogEntry] {
        // Matches: - [Sennheiser HD 600](./oratory1990/over-ear/Sennheiser%20HD%20600)
        var bestByName: [String: (entry: DropletAutoEQCatalogEntry, priority: Int)] = [:]

        for line in markdown.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ["),
                  let closeBracket = trimmed.range(of: "](") else {
                continue
            }
            var depth = 1
            var closeParenStart: String.Index?
            var cursor = closeBracket.upperBound
            while cursor < trimmed.endIndex {
                let ch = trimmed[cursor]
                if ch == "(" { depth += 1 }
                else if ch == ")" {
                    depth -= 1
                    if depth == 0 {
                        closeParenStart = cursor
                        break
                    }
                }
                cursor = trimmed.index(after: cursor)
            }
            guard let closeParenStart else { continue }
            let name = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 3)..<closeBracket.lowerBound])
            var rawPath = String(trimmed[closeBracket.upperBound..<closeParenStart])
            if rawPath.hasPrefix("./") {
                rawPath = String(rawPath.dropFirst(2))
            }
            let decodedPath = rawPath.removingPercentEncoding ?? rawPath
            let measuredBy = decodedPath.components(separatedBy: "/").first ?? "AutoEQ"
            let priority = sourcePriority.firstIndex(of: measuredBy) ?? sourcePriority.count
            let entry = DropletAutoEQCatalogEntry(
                id: DropletAutoEQParser.slugify("\(name)-\(measuredBy)"),
                name: name,
                measuredBy: measuredBy,
                relativePath: decodedPath
            )

            let key = name.lowercased()
            if let existing = bestByName[key], existing.priority <= priority {
                continue
            }
            bestByName[key] = (entry, priority)
        }

        return bestByName.values
            .map(\.entry)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
