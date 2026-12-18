import Foundation
import Testing

@testable import SwiftMutationTesting

@Suite("IncompatibleMutantExecutor — SPM test runs")
struct IncompatibleMutantSPMTestRunTests {
    @Test("Given a survivor whose file has its own suite, when tested, then that suite runs first, both stopping early")
    func theOwnSuiteRunsFirstAndBothStopAtTheFirstFailure() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }
        let launcher = CountingLauncher(wrapping: MockProcessLauncher(exitCode: 0))

        let results = try await run(in: dir, launcher: launcher, testTarget: "AppTests")

        let tests = await testRequests(of: launcher)
        #expect(results.first?.status == .survived)
        #expect(tests.map(filter(of:)) == ["FooTests", "AppTests"])
        #expect(tests.allSatisfy { $0.stopRule == .firstTestFailure })
    }

    @Test("Given a mutant its own suite kills, when tested, then the whole suite never runs")
    func aKillInTheOwnSuiteSkipsTheFullRun() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }
        let launcher = CountingLauncher(
            wrapping: SPMBuildSuccessTestFailureMock(failureOutput: #"Test "myTest" failed after 0.001 seconds."#)
        )

        let results = try await run(in: dir, launcher: launcher, testTarget: nil)

        #expect(results.first?.status == .killed(by: "myTest"))
        #expect(await testRequests(of: launcher).map(filter(of:)) == ["FooTests"])
    }

    @Test("Given a mutant whose own suite times out, when tested, then it times out without the whole suite")
    func aTimeoutInTheOwnSuiteSkipsTheFullRun() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }
        let launcher = CountingLauncher(
            wrapping: SPMBuildSuccessTestFailureMock(failureOutput: "", exitCode: SPMResultParser.timedOutExitCode)
        )

        let results = try await run(in: dir, launcher: launcher, testTarget: "AppTests")

        #expect(results.first?.status == .timeout)
        #expect(await testRequests(of: launcher).map(filter(of:)) == ["FooTests"])
    }

    @Test("Given a reproduction, when tested, then only the whole suite runs, to its end")
    func aReproductionRunsTheWholeSuiteToItsEnd() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        let reproduction = Reproduction()
        defer {
            for path in reproduction.keptSandboxes { try? FileManager.default.removeItem(atPath: path) }
            FileHelpers.cleanup(dir)
        }
        let launcher = CountingLauncher(wrapping: MockProcessLauncher(exitCode: 0))

        _ = try await run(in: dir, launcher: launcher, testTarget: nil, reproduction: reproduction)

        let tests = await testRequests(of: launcher)
        #expect(tests.map(filter(of:)) == [nil])
        #expect(tests.first?.stopRule == nil)
    }

    @Test("Given a coverage map naming the tests reaching a mutant, when tested, then only those tests run")
    func aMutantWithKnownReachRunsOnlyItsReachingTests() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }
        let launcher = CountingLauncher(wrapping: MockProcessLauncher(exitCode: 0))

        let results = try await run(
            in: dir, launcher: launcher, testTarget: "AppTests",
            reach: [TestReference(library: .swiftTesting, id: "AppTests.S/a()"),
                    TestReference(library: .xctest, id: "AppTests.FooTests/testB")]
        )

        let tests = await testRequests(of: launcher)
        #expect(results.first?.status == .survived)
        #expect(tests.map(filters(of:)) == [[#"^AppTests\.S\/a\(\)/"#, #"^AppTests\.FooTests\/testB$"#]])
        #expect(tests.allSatisfy { $0.stopRule == .firstTestFailure })
    }

    @Test("Given a reaching test that fails, when tested, then the mutant is killed by it and nothing else runs")
    func aFailingReachingTestKillsTheMutant() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }
        let reaching = #"^AppTests\.S\/a\(\)/"#
        let launcher = CountingLauncher(
            wrapping: SPMBuildSuccessTestFailureMock(
                failureOutput: #"Test "a()" failed after 0.001 seconds."#, failingFilter: reaching
            )
        )

        let results = try await run(
            in: dir, launcher: launcher, testTarget: nil,
            reach: [TestReference(library: .swiftTesting, id: "AppTests.S/a()")]
        )

        #expect(results.first?.status == .killed(by: "a()"))
        #expect(await testRequests(of: launcher).map(filters(of:)) == [[reaching]])
    }

    @Test("Given a measured site no test reaches, when its mutant builds, then it is noCoverage without a test run")
    func anUnreachedMutantThatBuildsIsNoCoverage() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }
        let launcher = CountingLauncher(wrapping: MockProcessLauncher(exitCode: 0))

        let results = try await run(in: dir, launcher: launcher, testTarget: nil, reach: [])

        #expect(results.first?.status == .noCoverage)
        #expect(await testRequests(of: launcher).isEmpty)
        #expect(await launcher.requests.contains { $0.arguments.contains("--build-tests") })
    }

    @Test("Given a measured site no test reaches, when its mutant does not build, then it is unviable")
    func anUnreachedMutantThatDoesNotBuildIsUnviable() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }

        let results = try await run(
            in: dir, launcher: SPMInitialBuildSuccessThenFailMock(), testTarget: nil, reach: []
        )

        #expect(results.first?.status == .unviable)
    }

    @Test("Given a map that never measured the mutant's function, when tested, then the suites run as before")
    func aMutantOfUnmeasuredSiteRunsTheSuites() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }
        let launcher = CountingLauncher(wrapping: MockProcessLauncher(exitCode: 0))

        _ = try await run(
            in: dir, launcher: launcher, testTarget: "AppTests",
            reach: [TestReference(library: .swiftTesting, id: "AppTests.S/a()")], measured: false
        )

        #expect(await testRequests(of: launcher).map(filter(of:)) == ["FooTests", "AppTests"])
    }

    @Test("Given a reproduction, when a map names the reaching tests, then the whole suite still runs to its end")
    func aReproductionIgnoresTheMap() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        let reproduction = Reproduction()
        defer {
            for path in reproduction.keptSandboxes { try? FileManager.default.removeItem(atPath: path) }
            FileHelpers.cleanup(dir)
        }
        let launcher = CountingLauncher(wrapping: MockProcessLauncher(exitCode: 0))

        _ = try await run(
            in: dir, launcher: launcher, testTarget: nil, reproduction: reproduction,
            reach: [TestReference(library: .swiftTesting, id: "AppTests.S/a()")]
        )

        #expect(await testRequests(of: launcher).map(filters(of:)) == [[]])
    }

    @Test("Given an SPM mutant whose file lies outside the project, when executed, then it is unviable")
    func anSPMMutantOutsideTheProjectIsUnviable() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }
        let launcher = CountingLauncher(wrapping: MockProcessLauncher(exitCode: 0))
        let executor = makeIncompatibleMutantExecutorSPM(in: dir, launcher: launcher)
        let pool = makeSimulatorPool()
        try await pool.setUp()

        let results = try await executor.execute(
            [makeMutantDescriptor(filePath: "/elsewhere/Foo.swift", mutatedSourceContent: "let x = 1")],
            configuration: makeRunnerConfiguration(projectPath: dir.path, projectType: .spm),
            pool: pool
        )

        #expect(results.map(\.status) == [.unviable])
        #expect(await testRequests(of: launcher).isEmpty)
    }

    @Test("Given an SPM test run that throws, when executed, then the error ends the pass")
    func aThrowingSPMRunEndsThePass() async throws {
        let dir = try FileHelpers.makeTemporaryDirectory()
        defer { FileHelpers.cleanup(dir) }

        await #expect(throws: CocoaError.self) {
            _ = try await run(in: dir, launcher: ThrowingDuringTestMock(throwingOnTestCall: 1), testTarget: nil)
        }
    }

    // MARK: - Private

    /// `reach` stores a coverage map for the mutant's function before the run: those tests reach it (none: no test
    /// does), measured unless `measured` is false. `nil` stores no map.
    private func run(
        in dir: URL, launcher: any ProcessLaunching, testTarget: String?, reproduction: Reproduction? = nil,
        reach: [TestReference]? = nil, measured: Bool = true
    ) async throws -> [ExecutionResult] {
        let sourceFile = dir.appendingPathComponent("Foo.swift")
        try "let x = true".write(to: sourceFile, atomically: true, encoding: .utf8)
        let mutant = makeMutantDescriptor(
            filePath: sourceFile.path, mutatedSourceContent: "let x = false", functionBodyStart: 4
        )
        var deps = makeExecutionDeps(launcher: launcher, cacheStorePath: dir.appendingPathComponent("c.json").path)
        if let reach, let key = TestCoverage.key(for: mutant) {
            await deps.cacheStore.storeCoverage(
                TestCoverage(sites: reach.isEmpty ? [:] : [key: reach], measured: measured ? [key] : [])
            )
        }
        deps.targetedSuites = ["FooTests": TargetedSuite(name: "FooTests", testTarget: "AppTests")]
        let executor = IncompatibleMutantExecutor(deps: deps, sandboxFactory: SandboxFactory())
        var configuration = makeRunnerConfiguration(projectPath: dir.path, projectType: .spm, testTarget: testTarget)
        configuration.build.reproduction = reproduction
        let pool = makeSimulatorPool()
        try await pool.setUp()

        return try await executor.execute(
            [mutant],
            configuration: configuration,
            pool: pool
        )
    }

    private func testRequests(of launcher: CountingLauncher) async -> [ProcessRequest] {
        await launcher.requests.filter { $0.arguments.first == "test" }
    }

    private func filters(of request: ProcessRequest) -> [String] {
        let arguments = request.arguments
        return arguments.indices.filter { arguments[$0] == "--filter" }.map { arguments[$0 + 1] }
    }

    private func filter(of request: ProcessRequest) -> String? {
        guard let index = request.arguments.firstIndex(of: "--filter") else { return nil }
        return request.arguments[index + 1]
    }
}
