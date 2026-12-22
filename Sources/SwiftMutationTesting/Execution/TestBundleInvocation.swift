import Foundation

struct TestBundleInvocation: Sendable {

    static let noTestsExitCode: Int32 = 69

    // Stay below Foundation's 4,096 argument limit and leave half of macOS ARG_MAX for the environment.
    static let maximumArguments = 2_048
    static let maximumArgumentBytes = 512 * 1_024

    static func reportsNoTests(exitCode: Int32, output: String) -> Bool {
        exitCode == noTestsExitCode || output.contains("Executed 0 tests")
    }

    static func bundleURLs(in sandbox: Sandbox) -> [URL] {
        let products = sandbox.rootURL.appendingPathComponent(".build/out/Products/Debug")
        let candidates =
            (try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)) ?? []

        return
            candidates
            .filter { $0.pathExtension == "xctest" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    struct Options: Sendable {
        var libraries: Set<TestingFramework> = TestBundle.allLibraries
        var stoppingAtFirstFailure = true
        var activationFile: String?
        var reaching: [TestReference]?
        var coverageDirectory: URL?
    }

    let bundleURL: URL
    let framework: TestingFramework

    func requests(
        filter: String?,
        mutantID: String,
        workingDirectory: URL,
        timeout: Double,
        options: Options = Options()
    ) -> [ProcessRequest] {
        selections(
            filter: filter, mutantID: mutantID, workingDirectory: workingDirectory, timeout: timeout, options: options
        ).map(\.request)
    }

    struct Selection {
        let request: ProcessRequest
        let bundleURL: URL
        let tests: [TestReference]
    }

    func selections(
        filter: String?, mutantID: String, workingDirectory: URL, timeout: Double, options: Options
    ) -> [Selection] {
        let environment = Self.environment(mutantID: mutantID, activationFile: options.activationFile)
        let order: [TestingFramework] = framework == .xctest ? [.xctest, .swiftTesting] : [.swiftTesting, .xctest]

        return order.filter { options.libraries.contains($0) }.flatMap { library -> [Selection] in
            switch library {
            case .xctest:
                return xctestSelections(
                    filter: filter, options: options, environment: environment,
                    workingDirectory: workingDirectory, timeout: timeout
                )
            case .swiftTesting:
                return swiftTestingSelections(
                    filter: filter, options: options, environment: environment,
                    workingDirectory: workingDirectory, timeout: timeout
                )
            }
        }
    }

    static func collecting(_ request: ProcessRequest, in directory: URL) -> ProcessRequest {
        let url = directory.appendingPathComponent("coverage-\(UUID().uuidString).log")
        var collecting = request.capturingOutput(at: url)
        collecting.additionalEnvironment[SupportDeclarations.coverageEnvironmentVariable] = url.path
        return collecting
    }

    static func environment(
        mutantID: String, activationFile: String?, coverageFile: String? = nil
    ) -> [String: String] {
        var environment = ["__SWIFT_MUTATION_TESTING_ACTIVE": mutantID]
        if let activationFile {
            environment[ActivationMarker.environmentVariable] = activationFile
        }
        if let coverageFile {
            environment[SupportDeclarations.coverageEnvironmentVariable] = coverageFile
            environment[SupportDeclarations.coverageRedirectVariable] = "1"
        }
        return environment
    }

    static let coverageEventStreamArguments = [
        "--no-parallel", "--event-stream-output-path", "/dev/fd/2", "--event-stream-version", "0",
    ]

    static func swiftTestingFilter(for id: String) -> String {
        "^" + NSRegularExpression.escapedPattern(for: id) + "/"
    }

    // MARK: - Private

    private var executableURL: URL {
        bundleURL
            .appendingPathComponent("Contents/MacOS")
            .appendingPathComponent(bundleURL.deletingPathExtension().lastPathComponent)
    }

    private func selection(_ request: ProcessRequest, tests: [TestReference], options: Options) -> Selection {
        var request = request
        if let coverageDirectory = options.coverageDirectory {
            request = Self.collecting(request, in: coverageDirectory)
        }
        if options.stoppingAtFirstFailure { request = request.stopping(at: .firstTestFailure) }
        return Selection(request: request, bundleURL: bundleURL, tests: tests)
    }

    private struct FilterBatch {
        var filters: [String] = []
        var tests: [TestReference] = []
    }

    private static func filterBatches(
        for library: TestingFramework, reaching: [TestReference]?, filter: String?, fixedArguments: [String]
    ) -> [FilterBatch] {
        guard let reaching else { return [FilterBatch(filters: filter.map { [$0] } ?? [])] }
        let tests = reaching.filter { $0.library == library }

        let swiftTesting = library == .swiftTesting
        let limit = swiftTesting ? (maximumArguments - fixedArguments.count) / 2 : Int.max
        let available = maximumArgumentBytes - fixedArguments.reduce(0) { $0 + $1.utf8.count + 1 }
        var batches: [FilterBatch] = []
        var batch = FilterBatch()
        var bytes = 0

        for test in tests {
            let value = swiftTesting ? swiftTestingFilter(for: test.id) : test.id
            // Each XCTest ID accounts for a comma or the final NUL. Swift Testing repeats the flag.
            let size = value.utf8.count + 1 + (swiftTesting ? "--filter".utf8.count + 1 : 0)
            // A single unsplittable ID requires one unfiltered run of this library.
            guard size <= available else { return [FilterBatch(tests: tests)] }
            if batch.filters.count == limit || bytes + size > available {
                batches.append(batch)
                batch = FilterBatch()
                bytes = 0
            }
            batch.filters.append(value)
            batch.tests.append(test)
            bytes += size
        }
        if !batch.tests.isEmpty { batches.append(batch) }
        return batches
    }

    private func xctestSelections(
        filter: String?,
        options: Options,
        environment: [String: String],
        workingDirectory: URL,
        timeout: Double
    ) -> [Selection] {
        let batches = Self.filterBatches(
            for: .xctest, reaching: options.reaching, filter: filter,
            fixedArguments: ["xctest", "-XCTest", bundleURL.path]
        )
        return batches.map { batch in
            let filters = batch.filters.isEmpty ? [] : ["-XCTest", batch.filters.joined(separator: ",")]
            let request = ProcessRequest(
                executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["xctest"] + filters + [bundleURL.path],
                environment: nil,
                additionalEnvironment: environment,
                workingDirectoryURL: workingDirectory,
                timeout: timeout
            )
            return selection(request, tests: batch.tests, options: options)
        }
    }

    private func swiftTestingSelections(
        filter: String?,
        options: Options,
        environment: [String: String],
        workingDirectory: URL,
        timeout: Double
    ) -> [Selection] {
        let arguments = [
            "--test-bundle-path", executableURL.path,
            executableURL.path,
            "--testing-library", "swift-testing",
        ]
        let coverage = options.coverageDirectory == nil ? [] : Self.coverageEventStreamArguments
        let batches = Self.filterBatches(
            for: .swiftTesting, reaching: options.reaching, filter: filter, fixedArguments: arguments + coverage
        )
        return batches.map { batch in
            let request = ProcessRequest(
                executableURL: URL(fileURLWithPath: DeveloperToolchain.testingHelperPath),
                arguments: arguments + batch.filters.flatMap { ["--filter", $0] } + coverage,
                environment: nil,
                additionalEnvironment: Uniquing.keepingFirst(
                    environment.map { ($0.key, $0.value) } + [
                        ("DYLD_FRAMEWORK_PATH", DeveloperToolchain.frameworksPath),
                        ("DYLD_LIBRARY_PATH", DeveloperToolchain.librariesPath),
                    ]
                ),
                workingDirectoryURL: workingDirectory,
                timeout: timeout
            )
            return selection(request, tests: batch.tests, options: options)
        }
    }
}

enum DeveloperToolchain {

    nonisolated(unsafe) static var developerPath: String = resolveDeveloperPath()

    static func resolveDeveloperPath(
        running executable: URL = URL(fileURLWithPath: "/usr/bin/xcode-select"),
        arguments: [String] = ["-p"]
    ) -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return (String(bytes: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var testingHelperPath: String {
        "\(developerPath)/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper"
    }

    static var frameworksPath: String {
        "\(developerPath)/Platforms/MacOSX.platform/Developer/Library/Frameworks"
    }

    static var librariesPath: String {
        "\(developerPath)/Platforms/MacOSX.platform/Developer/usr/lib"
    }
}
