import Testing
@testable import AdvancedAudioControl

@Suite("DropletAudioEngine & AutoEQ Tests")
struct DropletAudioEngineTests {

    @Test("DropletAutoEQParser parses valid parametric text and rejects invalid input")
    func autoEQParser() {
        let valid = """
        Preamp: -4.2 dB
        Filter 1: ON PK Fc 105 Hz Gain 3.5 dB Q 0.70
        Filter 2: ON LSC Fc 80 Hz Gain 2.0 dB Q 0.71
        Filter 3: OFF PK Fc 500 Hz Gain -2.0 dB Q 1.00
        """
        let profile = DropletAutoEQParser.parse(text: valid, name: "Test Phone", source: .imported)
        #expect(profile != nil)
        #expect(profile?.name == "Test Phone")
        #expect(profile?.preampDB == -4.2)
        #expect(profile?.filters.count == 2)
        #expect(profile?.filters[0].type == .peaking)
        #expect(profile?.filters[1].type == .lowShelf)

        #expect(DropletAutoEQParser.parse(text: "not a filter", name: "Empty", source: .imported) == nil)
    }

    @Test("isGraphicEQEnabled and isCustomEQEnabled are mutually exclusive and toggleEQBypass restores prior mode")
    @MainActor
    func eqModeExclusivityAndBypass() {
        let engine = DropletAudioEngine()
        #expect(engine.isGraphicEQEnabled == true)
        #expect(engine.isCustomEQEnabled == false)
        #expect(engine.isAnyEQEnabled == true)

        engine.isCustomEQEnabled = true
        #expect(engine.isCustomEQEnabled == true)
        #expect(engine.isGraphicEQEnabled == false)

        engine.toggleEQBypass()
        #expect(engine.isAnyEQEnabled == false)
        #expect(engine.isCustomEQEnabled == false)
        #expect(engine.isGraphicEQEnabled == false)

        engine.toggleEQBypass()
        #expect(engine.isAnyEQEnabled == true)
        #expect(engine.isCustomEQEnabled == true)
        #expect(engine.isGraphicEQEnabled == false)

        engine.isGraphicEQEnabled = true
        #expect(engine.isGraphicEQEnabled == true)
        #expect(engine.isCustomEQEnabled == false)

        engine.toggleEQBypass()
        #expect(engine.isAnyEQEnabled == false)
        engine.toggleEQBypass()
        #expect(engine.isGraphicEQEnabled == true)
        #expect(engine.isCustomEQEnabled == false)
    }

    @Test("shouldShowAutoEQCombineWarning reflects active EQ mode, tier, and non-flat state")
    @MainActor
    func combineWarningLogic() {
        let engine = DropletAudioEngine()
        let deviceUID = "test-output-uid"
        let profile = DropletAutoEQProfile(
            id: "test-profile",
            name: "Test",
            source: .imported,
            preampDB: 0,
            filters: [DropletAutoEQFilter(type: .peaking, frequency: 1000, gainDB: 3, q: 1.4)]
        )

        #expect(engine.shouldShowAutoEQCombineWarning(for: deviceUID) == false)

        engine.selectAutoEQProfile(profile, forDeviceUID: deviceUID)
        #expect(engine.shouldShowAutoEQCombineWarning(for: deviceUID) == false)

        engine.masterEQ = DropletThreeBandEQ(lowDB: 3, midDB: 0, highDB: 0, isEnabled: true)
        #expect(engine.shouldShowAutoEQCombineWarning(for: deviceUID) == true)

        engine.isCustomEQEnabled = true
        engine.eqExperienceTier = .basic
        #expect(engine.shouldShowAutoEQCombineWarning(for: deviceUID) == true)

        engine.eqExperienceTier = .conductor
        #expect(engine.shouldShowAutoEQCombineWarning(for: deviceUID) == false)

        engine.isGraphicEQEnabled = true
        engine.masterEQ = .flat
        engine.defaultEQPreset = .bassBoost
        #expect(engine.shouldShowAutoEQCombineWarning(for: deviceUID) == true)
    }

    @Test("deleteSavedAutoEQProfile and clearLivePreviewAutoEQ clean up catalog and selections")
    @MainActor
    func deleteProfileAndClearLivePreview() {
        let engine = DropletAudioEngine()
        let uid1 = "device-1"
        let uid2 = "device-2"
        let profile = DropletAutoEQProfile(
            id: "custom-1",
            name: "Custom 1",
            source: .imported,
            preampDB: 0,
            filters: [DropletAutoEQFilter(type: .peaking, frequency: 1000, gainDB: 2, q: 1.0)]
        )
        engine.selectAutoEQProfile(profile, forDeviceUID: uid1)
        engine.selectAutoEQProfile(profile, forDeviceUID: uid2)
        #expect(engine.autoEQCatalogService.savedProfiles["custom-1"] != nil)
        #expect(engine.autoEQSelections[uid1]?.profileID == "custom-1")
        #expect(engine.autoEQSelections[uid2]?.profileID == "custom-1")

        engine.deleteSavedAutoEQProfile(id: "custom-1")
        #expect(engine.autoEQCatalogService.savedProfiles["custom-1"] == nil)
        #expect(engine.autoEQSelections[uid1] == nil)
        #expect(engine.autoEQSelections[uid2] == nil)

        let preview = DropletAutoEQProfile(
            id: "__live_preview__",
            name: "Preview",
            source: .imported,
            preampDB: 0,
            filters: [DropletAutoEQFilter(type: .peaking, frequency: 1000, gainDB: 4, q: 1.0)]
        )
        engine.selectAutoEQProfile(preview, forDeviceUID: uid1)
        engine.clearLivePreviewAutoEQ(forDeviceUID: uid1)
        #expect(engine.autoEQSelections[uid1] == nil)
        #expect(engine.autoEQCatalogService.savedProfiles["__live_preview__"] == nil)
    }

    @Test("DropletAutoEQMath.combinedMagnitudeDB evaluates peaking filter gain")
    func combinedMagnitudeDB() {
        let filters = [DropletAutoEQFilter(type: .peaking, frequency: 1000, gainDB: 6.0, q: 1.4)]
        let coeffs = DropletAutoEQMath.coefficientsForAutoEQFilters(filters, sampleRate: 48_000)
        let dbAtCenter = DropletAutoEQMath.combinedMagnitudeDB(at: 1000, coefficients: coeffs, sampleRate: 48_000)
        #expect(abs(dbAtCenter - 6.0) < 0.05)
        #expect(DropletAutoEQMath.combinedMagnitudeDB(at: 1000, coefficients: [], sampleRate: 48_000) == 0)
    }
}
