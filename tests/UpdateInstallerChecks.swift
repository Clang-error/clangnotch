import Foundation

/// A download that fails leaves the update staged before it.
@main
struct UpdateInstallerChecks {
    static func main() async {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent("update-installer-checks-\(getpid())")
        setenv("CFFIXED_USER_HOME", home.path, 1)
        defer { try? files.removeItem(at: home) }
        let staged = UpdateInstaller.stagedImage
        precondition(staged.path.hasPrefix(home.path), "the real staging folder: \(staged.path)")
        try! files.createDirectory(at: UpdateInstaller.stagingFolder, withIntermediateDirectories: true)
        try! Data("earlier".utf8).write(to: staged)
        try! Data().write(to: UpdateInstaller.stagingFolder.appendingPathComponent("left over"))

        URLProtocol.registerClass(Answer.self)
        for (name, failure) in [("missing.dmg", "download answered 404"), ("broken.dmg", "hdiutil failed")] {
            do {
                try await UpdateInstaller.prepare(from: URL(string: "https://update.invalid/\(name)")!, version: "9.9.9", team: "TEAM")
                preconditionFailure("\(name) was taken")
            } catch let error as UpdateInstaller.Failure {
                precondition(error.description.hasPrefix(failure), error.description)
            } catch {
                preconditionFailure("\(error)")
            }
            precondition((try? Data(contentsOf: staged)) == Data("earlier".utf8), "\(name) took the staged image")
            let left = try! files.contentsOfDirectory(atPath: UpdateInstaller.stagingFolder.path)
            precondition(left == [staged.lastPathComponent], "\(left)")
        }
        print("UpdateInstallerChecks: ok")
    }
}

private final class Answer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let status = request.url!.lastPathComponent == "missing.dmg" ? 404 : 200
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("not a disk image".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
