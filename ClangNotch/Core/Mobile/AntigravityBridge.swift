import Foundation

/// ClangNotch Bridge, the sidecar the Antigravity app runs (`~/.gemini/config/sidecars/clangnotch-bridge`):
/// it hands a message to `agentapi send-message`, which wakes a resting conversation. ClangNotch can
/// place its files when asked in Settings, and never turns it on in Antigravity's config. The calls block,
/// so never on the main thread. A message's text and the bridge's `output`, which can quote it, are not to be logged.
enum AntigravityBridge {
    enum Outcome: Equatable, Sendable {
        /// agentapi took it. Only the transcript says that the conversation did.
        case accepted
        /// No conversation got it.
        case refused(String)
        /// It may be in, so it is not to be sent again.
        case unknown(String)
    }

    private struct Reply: Decodable {
        let ok: Bool
        var agentapi: Bool?
        var error: String?
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static let folder = home.appendingPathComponent(".gemini/config/sidecars/clangnotch-bridge")
    static let socket = home.appendingPathComponent("Library/Application Support/ClangNotch/sidecar.sock").path

    static var isInstalled: Bool { isInstalled(in: folder) }

    /// Installed, it can always be removed, whatever was turned off since.
    static func showsRow(installed: Bool, sends: Bool, hasApp: Bool) -> Bool { installed || sends && hasApp }

    static func isInstalled(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("sidecar.json").path)
    }

    /// True when the Antigravity app or its data folder is present on this Mac.
    static var isAntigravityAppInstalled: Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/antigravity").path)
            || FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
    }

    /// Writes `sidecar.json` and `bridge.py` into `~/.gemini/config/sidecars/clangnotch-bridge/`.
    /// Never edits Antigravity's `config.json`: the person enables it in Automations.
    static func install(in directory: URL = folder) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(sidecarJSON.utf8).write(to: directory.appendingPathComponent("sidecar.json"), options: .atomic)
        try Data(bridgeScript.utf8).write(to: directory.appendingPathComponent("bridge.py"), options: .atomic)
    }

    static func remove(in directory: URL = folder) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    private static let sidecarJSON = """
    {
      "display_name": "ClangNotch Bridge",
      "description": "Passes messages you send from ClangNotch to an existing Antigravity conversation with agentapi send-message.",
      "command": "python3",
      "args": ["-I", "bridge.py"],
      "restart_policy": "always"
    }
    """

    private static let bridgeScript = #"""
    """ClangNotch bridge: an Antigravity App sidecar that hands messages to `agentapi send-message`.

    One JSON object per connection, ended by a newline, answered by one JSON line:

        {"op": "ping"}
        {"op": "send", "conversationId": "<uuid>", "text": "..."}

    A message's text is never written to a file, stdout or stderr. (Antigravity itself records agentapi
    calls under sidecar_data/<id>/events/.) Must run on the system's Python 3.9 too.
    """

    import errno
    import json
    import os
    import re
    import shutil
    import signal
    import socket
    import socketserver
    import stat
    import struct
    import subprocess
    import sys
    import threading
    from pathlib import Path

    VERSION = "0.1.0"
    SOCKET = Path.home() / "Library/Application Support/ClangNotch/sidecar.sock"
    MAX_REQUEST = 256 * 1024
    MAX_OUTPUT = 500
    READ_TIMEOUT = 5
    SEND_TIMEOUT = 20
    UUID = re.compile(r"[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")

    # <sys/un.h>; Python has no names for them.
    SOL_LOCAL = 0
    LOCAL_PEERCRED = 1
    XUCRED = struct.Struct("IIh16I")


    def log(message):
        print(f"clangnotch-bridge: {message}", file=sys.stderr, flush=True)  # allow-print


    def peer_uid(connection):
        credentials = connection.getsockopt(SOL_LOCAL, LOCAL_PEERCRED, XUCRED.size)
        return XUCRED.unpack(credentials)[1]


    def failure(error, exit_code=None, output=""):
        return {"ok": False, "exitCode": exit_code, "error": error, "output": output}


    def ping():
        return {"ok": True, "agentapi": shutil.which("agentapi") is not None, "version": VERSION}


    def send(conversation, text):
        if not isinstance(conversation, str) or not UUID.fullmatch(conversation):
            return failure("invalid_conversation")
        if not isinstance(text, str) or not text.strip() or "\0" in text:
            return failure("invalid_text")
        try:
            text.encode()
        except UnicodeEncodeError:  # A lone surrogate, which JSON can carry.
            return failure("invalid_text")
        agentapi = shutil.which("agentapi")
        if agentapi is None:
            return failure("agentapi_missing")

        arguments = [conversation, text]
        if text.startswith("-"):
            # The docs show `--` for new-conversation only. Where send-message doesn't know it, it stands
            # in the conversation's place and no conversation gets the message.
            arguments.insert(0, "--")
        try:
            done = subprocess.run([agentapi, "send-message", *arguments], stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=SEND_TIMEOUT)
        except subprocess.TimeoutExpired:  # Its description has the text in it.
            return failure("timeout")
        except OSError as error:
            return failure("launch_" + errno.errorcode.get(error.errno, "failed"))
        output = done.stdout.decode(errors="replace").replace(text, "<text>").strip()[-MAX_OUTPUT:]
        if done.returncode != 0:
            return failure("agentapi_failed", done.returncode, output)
        return {"ok": True, "exitCode": 0, "error": None, "output": output}


    def answer(line):
        if not line.endswith(b"\n"):  # Longer than MAX_REQUEST, or its client is gone.
            return failure("incomplete")
        try:
            request = json.loads(line)
        except ValueError:
            return failure("invalid_json")
        if not isinstance(request, dict):
            return failure("invalid_json")
        if request.get("op") == "ping":
            return ping()
        if request.get("op") == "send":
            return send(request.get("conversationId"), request.get("text"))
        return failure("unknown_op")


    class Handler(socketserver.StreamRequestHandler):
        timeout = READ_TIMEOUT

        def handle(self):
            reply = answer(self.rfile.readline(MAX_REQUEST))
            self.wfile.write(json.dumps(reply, ensure_ascii=False).encode() + b"\n")


    class Bridge(socketserver.ThreadingUnixStreamServer):
        def __init__(self, path):
            self.path = Path(path)
            self.parent = os.getppid()
            super().__init__(str(path), Handler)

        def server_bind(self):
            folder = self.path.parent
            folder.mkdir(mode=0o700, parents=True, exist_ok=True)
            owner = folder.lstat()
            if not stat.S_ISDIR(owner.st_mode) or owner.st_uid != os.getuid():
                raise PermissionError(errno.EPERM, "not this user's folder")
            folder.chmod(0o700)
            # Left by a bridge that was killed, or held by one whose app is gone: the newest takes over.
            if self.path.is_socket():
                self.path.unlink()
            before = os.umask(0o177)
            try:
                super().server_bind()
            finally:
                os.umask(before)
            self.inode = self.path.lstat().st_ino

        def verify_request(self, request, client_address):
            try:
                return peer_uid(request) == os.getuid()
            except OSError:
                return False

        def service_actions(self):
            if os.getppid() != self.parent:  # The app died without stopping its sidecars.
                self.stop()

        def handle_error(self, request, client_address):
            log(f"request failed: {sys.exc_info()[0].__name__}")

        def stop(self, *_):
            # shutdown() waits for the loop, which runs on the thread that calls this.
            threading.Thread(target=self.shutdown).start()

        def remove_socket(self):
            try:
                if self.path.lstat().st_ino == self.inode:
                    self.path.unlink()
            except FileNotFoundError:
                pass


    def main():
        if "ANTIGRAVITY_EXECUTABLE_DATA_DIR" not in os.environ:
            sys.exit("clangnotch-bridge: runs only as an Antigravity App sidecar")
        bridge = Bridge(SOCKET)
        signal.signal(signal.SIGTERM, bridge.stop)
        signal.signal(signal.SIGINT, bridge.stop)
        log(f"{VERSION} ready")
        try:
            bridge.serve_forever()
        finally:
            bridge.remove_socket()
            bridge.server_close()  # Waits for a message that is on its way.
        log("stopped")


    if __name__ == "__main__":
        main()
    """#

    static func isReady(at path: String = socket) -> Bool {
        guard case .reply(let reply) = ask(["op": "ping"], at: path, within: 2) else { return false }
        return reply.ok && reply.agentapi == true
    }

    /// Sent only once the transcript has it, in a step after `step`.
    static func deliver(_ text: String, to conversation: String, transcript: URL, after step: Int,
                        at path: String = socket, shownWithin limit: TimeInterval = 5) -> MobilePromptReply {
        if case .refused = send(text, to: conversation, at: path) { return .init(.refused, .unavailable) }
        let end = Date().addingTimeInterval(limit)
        repeat {
            if GeminiTranscript.prompts(transcript).contains(where: { $0.step > step && $0.holds(text) }) { return .init(.sent) }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        return .init(.unknown)
    }

    /// `limit`: longer than the bridge waits for agentapi (20 s).
    static func send(_ text: String, to conversation: String, at path: String = socket, within limit: Int = 25) -> Outcome {
        switch ask(["op": "send", "conversationId": conversation, "text": text], at: path, within: limit) {
        case .unsent: return .refused("no_bridge")
        case .silent: return .unknown("no_reply")
        case .reply(let reply):
            if reply.ok { return .accepted }
            let error = reply.error ?? "no_reason"
            return ["agentapi_failed", "timeout", "no_reason"].contains(error) ? .unknown(error) : .refused(error)
        }
    }

    private enum Answer { case unsent, silent, reply(Reply) }

    private static func ask(_ request: [String: String], at path: String, within seconds: Int) -> Answer {
        guard var line = try? JSONEncoder().encode(request) else { return .unsent }
        line.append(UInt8(ascii: "\n"))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return .unsent }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return .unsent }
        defer { close(descriptor) }
        var on: Int32 = 1
        var wait = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        var uid = uid_t.max, gid = gid_t.max
        guard connected == 0, getpeereid(descriptor, &uid, &gid) == 0, uid == getuid() else { return .unsent }

        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        // The bridge acts only on a whole line, so one cut short went nowhere.
        guard (try? file.write(contentsOf: line)) != nil else { return .unsent }
        guard let data = try? file.readToEnd(), let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return .silent }
        return .reply(reply)
    }
}
