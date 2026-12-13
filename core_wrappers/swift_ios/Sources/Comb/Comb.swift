import CComb
import Foundation

/// The version of the library, such as `"0.1.0"`.
public var version: String { String(cString: comb_version()) }

/// The version of the library's ABI.
public var abiVersion: UInt32 { comb_abi_version() }

/// The `COMB_ABI_VERSION` this package was written against. Not read from
/// comb.h, which comes with the library and so always agrees with it.
let supportedABIVersion: UInt32 = 1

/// What is wrong with the linked library, worked out once, on first use.
let abiProblem = checkABI(found: abiVersion)

func checkABI(found: UInt32) -> CombError? {
    if found == supportedABIVersion { return nil }
    return CombError(
        code: Int(COMB_ERR_OPEN_FAILED.rawValue),
        message: "libcomb in \(libraryPath()) has ABI version \(found), "
            + "but this package needs ABI version \(supportedABIVersion)"
    )
}

/// The file the library was linked into: the app, or a framework inside it.
func libraryPath() -> String {
    let function: @convention(c) () -> UInt32 = comb_abi_version
    var info = Dl_info()
    guard dladdr(unsafeBitCast(function, to: UnsafeRawPointer.self), &info) != 0,
        let path = info.dli_fname
    else { return "an unknown file" }
    return String(cString: path)
}
