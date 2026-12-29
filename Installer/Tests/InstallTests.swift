// swiftc Installer/Open/Install.swift Installer/Tests/InstallTests.swift -o /tmp/InstallTests
// Run once normally and once with --adhoc. Only the launcher team and Apple's
// certificate chain are simulated. Security still verifies the signed bundle,
// its identifier and its seal. No signing identity or real installation needed.
import Foundation
import Security

private let local = CommandLine.arguments.contains("--adhoc")

// A command-line test has no launcher bundle. Use its executable for that lookup.
func SecStaticCodeCreateWithPath(_ url: CFURL, _ flags: SecCSFlags,
                                 _ code: UnsafeMutablePointer<SecStaticCode?>) -> OSStatus {
    let path = url as URL == Bundle.main.bundleURL ? Bundle.main.executableURL! : url as URL
    return Security.SecStaticCodeCreateWithPath(path as CFURL, flags, code)
}

func SecCodeCopySigningInformation(_ code: SecStaticCode, _ flags: SecCSFlags,
                                   _ info: UnsafeMutablePointer<CFDictionary?>) -> OSStatus {
    if local { return Security.SecCodeCopySigningInformation(code, flags, info) }
    info.pointee = [kSecCodeInfoTeamIdentifier as String: "TESTTEAM"] as CFDictionary
    return errSecSuccess
}

func SecRequirementCreateWithString(_ text: CFString, _ flags: SecCSFlags,
                                    _ requirement: UnsafeMutablePointer<SecRequirement?>) -> OSStatus {
    let suffix = " and anchor apple generic and certificate leaf[subject.OU] = \"TESTTEAM\""
    var rule = text as String
    if !local {
        guard rule.hasSuffix(suffix) else { return errSecParam }
        rule.removeLast(suffix.count)
    }
    return Security.SecRequirementCreateWithString(rule as CFString, flags, requirement)
}

@main
struct InstallTests {
    static func main() {
        do { try run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }

        func app(_ url: URL, _ id: String, name: String = "Yab", build: String = "1") throws {
            let executable = id == "dev.serafim.fast.installer" ? "Open yab" : "yab"
            let macOS = url.appendingPathComponent("Contents/MacOS")
            try files.createDirectory(at: macOS, withIntermediateDirectories: true)
            try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent(executable))
            let info = ["CFBundleExecutable": executable, "CFBundleName": name, "CFBundleIdentifier": id,
                        "CFBundleVersion": build, "CFBundlePackageType": "APPL"]
            try (info as NSDictionary).write(to: url.appendingPathComponent("Contents/Info.plist"))
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--sign", "-", "--timestamp=none", url.path]
            try sign.run()
            sign.waitUntilExit()
            precondition(sign.terminationStatus == 0)
        }

        let source = root.appendingPathComponent("source.app")
        try app(source, Install.bundleID)
        let former = "dev.example.former"
        let development = "dev.serafim.fast.dev"
        let scenarios = ["former", "current", "upgrade", "rollback", "fresh", "tampered", "swapped", "changedID",
                         "installer", "development", "namedDev", "namedPreview", "cancel", "badSource", "badStage"]
        var failures = [String]()
        for scenario in scenarios {
            let folder = root.appendingPathComponent(scenario)
            let target = folder.appendingPathComponent(Install.name)
            let other = ["former": former, "installer": "dev.serafim.fast.installer",
                         "development": development, "namedDev": development,
                         "namedPreview": "dev.serafim.fast.launcharrival.dev"]
            let mutate = ["tampered", "swapped", "changedID"].contains(scenario)
            let old = other[scenario] ?? (mutate && !local ? former : Install.bundleID)
            let build = scenario == "current" || other[scenario] != nil ? "1" : scenario == "rollback" ? "2" : "0"
            if scenario == "fresh" {
                try files.createDirectory(at: folder, withIntermediateDirectories: false)
            } else {
                try app(target, old, name: scenario == "development" ? "Yab Dev" : "Yab", build: build)
            }
            let alternate = folder.appendingPathComponent("other.app")
            if scenario == "swapped" || scenario == "changedID" || scenario == "badSource" {
                try app(alternate, scenario == "swapped" ? old : "dev.example.another")
            }
            let original = try? Data(contentsOf: target.appendingPathComponent("Contents/Info.plist"))
            let marker = folder.appendingPathComponent("injected")
            let install = Install()
            let input = scenario == "badSource" ? alternate : source
            do {
                let result = try install.run(source: input, into: folder) { progress in
                    let files = FileManager.default
                    guard progress < 1, !files.fileExists(atPath: marker.path) else { return }
                    switch scenario {
                    case "tampered":
                        try! Data("bad".utf8).write(to: target.appendingPathComponent("Contents/MacOS/yab"))
                    case "swapped", "changedID":
                        let child = scenario == "swapped" ? "" : "Contents"
                        try! files.moveItem(at: target.appendingPathComponent(child), to: folder.appendingPathComponent("saved"))
                        try! files.moveItem(at: alternate.appendingPathComponent(child), to: target.appendingPathComponent(child))
                    case "cancel":
                        precondition(install.cancel())
                    case "badStage":
                        let staging = try! files.contentsOfDirectory(atPath: folder.path).first { $0.hasPrefix(".yab-install-") }!
                        let copy = folder.appendingPathComponent(staging).appendingPathComponent(Install.name)
                        try! Data("bad".utf8).write(to: copy.appendingPathComponent("unexpected.txt"))
                    default: return
                    }
                    try! Data().write(to: marker)
                }
                switch (scenario, result) {
                case ("current", .present): break
                case ("fresh", .installed), ("upgrade", .replaced), ("rollback", .replaced): break
                case ("former", .replaced) where !local: break
                default:
                    failures.append(scenario)
                    continue
                }
                try Install.validate(target)
                guard Install.build(at: target) == "1" else { throw TestFailure(scenario: scenario) }
            } catch Install.Failure.occupied where mutate || (other[scenario] != nil && (local || scenario != "former")) {
                if !mutate {
                    let plist = try Data(contentsOf: target.appendingPathComponent("Contents/Info.plist"))
                    guard plist == original else { throw TestFailure(scenario: scenario) }
                }
            } catch Install.Failure.canceled where scenario == "cancel" {
                guard Install.build(at: target) == build else { throw TestFailure(scenario: scenario) }
            } catch Install.Failure.invalidPayload where scenario == "badStage" || scenario == "badSource" {
                guard Install.build(at: target) == build else { throw TestFailure(scenario: scenario) }
            }
            if mutate || scenario == "cancel" || scenario == "badStage" {
                guard files.fileExists(atPath: marker.path) else { throw TestFailure(scenario: scenario) }
            }
            let leftovers = try files.contentsOfDirectory(atPath: folder.path)
            guard !leftovers.contains(where: { $0.hasPrefix(".yab-install-") }) else { throw TestFailure(scenario: scenario) }
            print("PASS", scenario)
        }
        if !failures.isEmpty { throw TestFailure(scenario: failures.joined(separator: ", ")) }
    }
    struct TestFailure: Error { let scenario: String }
}
