import Foundation

@main struct CheckThirdPartyNotices {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let data = try Data(contentsOf: root.appendingPathComponent("ThirdPartyNotices.json"))
        let catalog = try AppThirdPartyNotices.load(data)
        precondition(catalog.components.count == 5)
        precondition(catalog.components[0].name == "Firebase iOS SDK")
        precondition(catalog.components[0].version == "13.2.0")
        precondition(catalog.components.last?.license == "zlib")
        let bundle = Bundle(path: root.path)!
        let packaged = try AppThirdPartyNotices.bundled(in: bundle)
        precondition(packaged.components.map(\.id) == catalog.components.map(\.id))
        let mikaOnly = AppLicensePageState.load(mika: { ("Mika license", "Mika notice") },
                                                thirdParty: { throw AppThirdPartyNotices.Failure.missing })
        precondition(mikaOnly.mika?.license == "Mika license" && mikaOnly.thirdParty == nil)
        let SDKOnly = AppLicensePageState.load(mika: { throw AppThirdPartyNotices.Failure.missing },
                                               thirdParty: { catalog.components })
        precondition(SDKOnly.mika == nil && SDKOnly.thirdParty?.count == 5)
        let unavailable = AppLicensePageState.load(mika: { throw AppThirdPartyNotices.Failure.missing },
                                                   thirdParty: { throw AppThirdPartyNotices.Failure.missing })
        precondition(unavailable.mika == nil && unavailable.thirdParty == nil)
        for invalid in [Data(), data + Data(" ".utf8), Data(repeating: 120, count: AppThirdPartyNotices.maximumBytes + 1)] {
            do { _ = try AppThirdPartyNotices.load(invalid); fatalError("Invalid resource accepted") }
            catch AppThirdPartyNotices.Failure.invalid { }
        }
        try FileManager.default.removeItem(at: root.appendingPathComponent("ThirdPartyNotices.json"))
        do { _ = try AppThirdPartyNotices.bundled(in: bundle); fatalError("Missing resource accepted") }
        catch AppThirdPartyNotices.Failure.missing { }
        print("ThirdPartyNotices: real resource, bundled load, tamper/size/missing rejection passed")
    }
}
