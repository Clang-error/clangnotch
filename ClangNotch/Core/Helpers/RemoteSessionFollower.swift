import Foundation

/// One SSH connection to a host, on which a follower script (POSIX `sh`, else PowerShell 5.1)
/// sends what an agent appends to its session files. It travels with the command and only reads.
@MainActor
final class RemoteSessionFollower {
    struct Source: Sendable {
        let environmentVariable: String
        let homeFolder: String
        let subfolder: String
        let fileFilter: String
        /// A folder of small `*.json` files sent whole whenever one changes; empty for none.
        let stateSubfolder: String
        /// A word in the command line of the agent's processes.
        let processWord: String
        let accepts: @Sendable (String) -> Bool

        static let codex = Source(environmentVariable: "CODEX_HOME", homeFolder: ".codex", subfolder: "sessions",
                                  fileFilter: "rollout-*.jsonl", stateSubfolder: "", processWord: "codex",
                                  accepts: { $0.hasPrefix("rollout-") })
        /// Only the registry records (`~/.claude/sessions/<pid>.json`, which say when a process
        /// waits on the user): for a host whose hooks already report the rest.
        static let claudeRegistry = Source(environmentVariable: "CLAUDE_CONFIG_DIR", homeFolder: ".claude", subfolder: "sessions",
                                           fileFilter: "", stateSubfolder: "sessions", processWord: "",
                                           accepts: { _ in false })
        static let claude = Source(environmentVariable: "CLAUDE_CONFIG_DIR", homeFolder: ".claude", subfolder: "projects",
                                   fileFilter: "*.jsonl", stateSubfolder: "sessions", processWord: "claude",
                                   accepts: { !$0.hasPrefix("agent-") })
    }

    nonisolated static func shScript(for source: Source) -> String {
        fill(shTemplate, with: source)
    }

    /// The PowerShell follower with only the lines its source uses: `~S` ones with a state
    /// folder, `~D` ones without.
    nonisolated static func powerShellScript(for source: Source) -> String {
        let keep = source.stateSubfolder.isEmpty ? "~D" : "~S", drop = source.stateSubfolder.isEmpty ? "~S" : "~D"
        return fill(powerShellTemplate, with: source)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .compactMap { line in
                line.hasPrefix(drop) ? nil : line.hasPrefix(keep) ? String(line.dropFirst(2)) : String(line)
            }
            .joined(separator: "\n")
    }

    enum Sink: Sendable {
        case files(URL)
        /// `history`: what the file already held when the connection opened.
        case lines(@Sendable (_ file: String, _ lines: Data, _ skew: TimeInterval, _ history: Bool) -> Void)
    }

    enum Event {
        case status(String)
        /// `skew`: this Mac's clock minus the host's when they differ by 30 s or more, else 0.
        case connected(skew: TimeInterval)
        case agentRunning(Bool)
        case sessionFile
        /// `content` is nil when the file is gone.
        case stateFile(name: String, content: Data?)
        case dropped
    }

    private enum Shell { case sh, powershell }

    let host: String
    private let source: Source
    private let sink: Sink
    private let onEvent: (Event) -> Void

    private var process: Process?
    private var stream: RemoteFollowerStream?
    /// Write end of the pipe a PowerShell follower's `sshWatch` reads, held open for its lifetime.
    private var input: Pipe?
    private var shell: Shell?
    private var greeted = false
    private var retryTask: Task<Void, Never>?
    private var failures = 0

    init(host: String, source: Source, sink: Sink, onEvent: @escaping (Event) -> Void) {
        self.host = host
        self.source = source
        self.sink = sink
        self.onEvent = onEvent
    }

    /// `interactive`: ssh's questions (trust this host? password?) may open a window.
    func start(interactive: Bool = false) {
        launch(shell ?? .sh, interactive: interactive)
    }

    /// Ends the connection for good; no `dropped` follows.
    func stop() {
        retryTask?.cancel()
        retryTask = nil
        // Cleared before terminating so `closed` treats this exit as intentional.
        let running = process
        process = nil
        closeInput()
        running?.terminate()
        stream?.stop()
        stream = nil
        failures = 0
    }

    // MARK: - Connection

    private func launch(_ shell: Shell, interactive: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        let input = Pipe(), output = Pipe(), errors = Pipe()
        switch shell {
        case .sh:
            // The script goes in on stdin: whatever the login shell is (fish, csh), nothing of
            // it has to survive that shell's quoting.
            process.arguments = SSHHost.arguments(host, interactive: interactive) + ["sh"]
        case .powershell:
            // -EncodedCommand reads the same from cmd.exe and from PowerShell as the default shell.
            let encoded = Self.powerShellScript(for: source).data(using: .utf16LittleEndian)!.base64EncodedString()
            // cmd.exe, the usual default shell there, takes 8191 characters (short flags save room).
            // No `-ExecutionPolicy`: the policy is about script files, and this one comes on the
            // command line (ran under Restricted and AllSigned, 2026-12-06). Until then `Bypass`.
            let command = "powershell -NoP -NonI -e \(encoded)"
            assert(command.count < 8150, "the PowerShell follower no longer fits cmd.exe's command line")
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", Self.sshWatch, "sh"] + SSHHost.arguments(host, interactive: interactive) + [command]
        }
        process.environment = SSHHost.environment(for: host)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        let stream = RemoteFollowerStream(sink: sink, accepts: source.accepts) { [weak self] event in
            Task { @MainActor in self?.handle(event, shell: shell, process: process) }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { stream.receive(data) }
        }
        process.terminationHandler = { [weak self] process in
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in
                self?.closed(shell: shell, interactive: interactive, process: process, stderr: message)
            }
        }
        do {
            try process.run()
        } catch {
            retry(reason: error.localizedDescription)
            return
        }
        // A failed login closes ssh's stdin early; get an error instead of a fatal SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        switch shell {
        case .sh:
            try? input.fileHandleForWriting.write(contentsOf: Data(script(Self.shTemplate).utf8))
            try? input.fileHandleForWriting.close()
        case .powershell:
            // Left open for `sshWatch`. An sh follower needs none: it dies on its next write.
            self.input = input
        }

        self.process = process
        self.stream = stream
        greeted = false
        onEvent(.status(L("연결 중…", "Connecting…")))
    }

    private func handle(_ event: RemoteFollowerStream.Event, shell: Shell, process: Process) {
        guard self.process === process else { return }
        switch event {
        case .hello(let skew):
            greeted = true
            self.shell = shell
            onEvent(.connected(skew: skew))
            // Back off from scratch only once the connection has proven stable.
            Task {
                try? await Task.sleep(for: .seconds(60))
                guard self.process === process else { return }
                failures = 0
            }
        case .heartbeat(let agentRunning):
            onEvent(.agentRunning(agentRunning))
        case .sessionFile:
            onEvent(.sessionFile)
        case .stateFile(let name, let content):
            onEvent(.stateFile(name: name, content: content))
        case .failed:
            process.terminate()
        }
    }

    private func closed(shell: Shell, interactive: Bool, process: Process, stderr: String) {
        guard self.process === process else { return }
        let hadGreeted = greeted
        self.process = nil
        closeInput()
        stream?.stop()
        stream = nil
        // No more lines can arrive; the owner must not leave rows reading as working.
        onEvent(.dropped)
        // ssh itself failing is 255. Anything else before the hello is the host not having this
        // shell (Windows has no sh): the other one gets its turn before giving up.
        if !hadGreeted, process.terminationStatus != 255, shell == .sh, self.shell == nil {
            launch(.powershell, interactive: interactive)
            return
        }
        if !hadGreeted, process.terminationStatus != 255 {
            self.shell = nil
            retry(reason: L("호스트에서 sh 또는 PowerShell을 실행하지 못했습니다", "Neither sh nor PowerShell ran on the host"))
            return
        }
        let failure = SSHHost.failure(stderr, host: host, arguments: process.arguments ?? [])
        // Waiting on the user (a host to confirm, a password): trying again alone can't help.
        if failure.needsUser, !hadGreeted {
            onEvent(.status(failure.message))
            return
        }
        retry(reason: failure.message)
    }

    /// Closed by hand: the `Process` keeps its pipe alive, and `sshWatch` waits on this end.
    private func closeInput() {
        try? input?.fileHandleForWriting.close()
        input = nil
    }

    private func retry(reason: String) {
        let attempt = failures
        failures += 1
        let delay = min(60, 5 << min(attempt, 4))
        onEvent(.status(L("\(reason) — \(delay)초 후 재시도", "\(reason) — retrying in \(delay)s")))
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.start()
        }
    }

    // MARK: - Followers

    // Both speak the same lines on stdout, read by `RemoteFollowerStream`:
    //   @C <shell> <unix time>          once, at the start
    //   @F <file name> <kind> <bytes>   followed by that many bytes of the file
    //   @H <0|1>                        every 3 s (15 s from PowerShell): whether a process of the agent runs on the host
    //   @S <file name> <bytes>          a state file's whole content, whenever it changes
    //   @X <file name>                  a state file is gone
    // The files are looked at every second, and every 3 s once nothing has changed for a minute
    // (at one second the Linux follower took 1.4% of a core, the Windows one 0.4 to 0.6%).
    // A recent file is sent as `meta` (its first line), then `tail` (the rest) or `part` (its last
    // 256 KB, starting mid-line), and what it grows by as `data`. Files are followed by their size:
    // one its writer holds open keeps a stale modification time in a Windows folder listing.

    private func script(_ template: String) -> String {
        Self.fill(template, with: source)
    }

    private nonisolated static func fill(_ template: String, with source: Source) -> String {
        template
            .replacingOccurrences(of: "__ENV__", with: source.environmentVariable)
            .replacingOccurrences(of: "__HOME__", with: source.homeFolder)
            .replacingOccurrences(of: "__SUB__", with: source.subfolder)
            .replacingOccurrences(of: "__FILTER__", with: source.fileFilter)
            .replacingOccurrences(of: "__STATE__", with: source.stateSubfolder)
            .replacingOccurrences(of: "__WORD__", with: source.processWord)
    }

    /// Ends by itself when the connection goes: the next write fails (SIGPIPE).
    private nonisolated static let shTemplate = #"""
        d="${__ENV__:-$HOME/__HOME__}/__SUB__"
        sd="${__ENV__:-$HOME/__HOME__}/__STATE__"
        umask 077
        t=$(mktemp -d) || exit 1
        trap 'rm -rf "$t"' EXIT
        trap 'exit 0' HUP INT TERM PIPE
        printf '@C sh %s\n' "$(date +%s)" || exit 0
        first=1
        q=0
        e=3
        su=
        while :; do
          if [ -n "__FILTER__" ]; then
            touch "$t/next"
            if [ $first = 1 ]; then set -- -mmin -5; else set -- -newer "$t/mark"; fi
            find "$d" -type f -name '__FILTER__' ! -name 'agent-*' ! -path '*/subagents/*' "$@" 2>/dev/null | while IFS= read -r f; do
              k=${f##*/}
              s=$(wc -c < "$f" 2>/dev/null) || continue
              s=$((s))
              send() {
                tail -c "+$(($2 + 1))" "$f" 2>/dev/null | head -c "$(($3 - $2))" > "$t/buf"
                c=$(wc -c < "$t/buf"); c=$((c))
                printf '@F %s %s %s\n' "$k" "$1" "$c"
                cat "$t/buf"
              }
              if [ -f "$t/o-$k" ]; then
                o=$(cat "$t/o-$k")
                [ "$s" -gt "$o" ] || continue
                send data "$o" "$s"
              else
                m=$(head -n 1 "$f" | wc -c); m=$((m))
                send meta 0 "$m"
                o=$((s - 262144))
                if [ "$o" -gt "$m" ]; then send part "$o" "$s"; else send tail "$m" "$s"; fi
              fi
              echo "$s" > "$t/o-$k"
              : > "$t/hit"
            done
            mv -f "$t/next" "$t/mark"
            first=0
          fi
          if [ -n "__STATE__" ]; then
            u=$(cksum "$sd"/*.json 2>/dev/null)
            if [ "$u" != "$su" ]; then
              su=$u
              for f in "$sd"/*.json; do
                [ -f "$f" ] || continue
                k=${f##*/}
                c=$(cksum < "$f" 2>/dev/null) || { su=; continue; }
                [ "$c" = "$(cat "$t/s-$k" 2>/dev/null)" ] && continue
                cat "$f" > "$t/buf" 2>/dev/null || { su=; continue; }
                b=$(wc -c < "$t/buf"); b=$((b))
                printf '@S %s %s\n' "$k" "$b"
                cat "$t/buf"
                echo "$c" > "$t/s-$k"
                : > "$t/hit"
              done
              for g in "$t"/s-*; do
                [ -f "$g" ] || continue
                k=${g##*/s-}
                [ -f "$sd/$k" ] || { printf '@X %s\n' "$k"; rm -f "$g"; }
              done
            fi
          fi
          q=$((q + 1))
          if [ -f "$t/hit" ]; then rm -f "$t/hit"; q=0; fi
          if [ "$e" -ge 3 ]; then
            e=0
            if [ -z "__WORD__" ] || pgrep -f __WORD__ >/dev/null 2>&1; then a=1; else a=0; fi
            printf '@H %s\n' "$a" || exit 0
          fi
          if [ "$q" -lt 60 ]; then w=1; else w=3; fi
          e=$((e + w))
          sleep "$w"
        done </dev/null

        """#

    /// Ends ssh when stdin closes, which it does however this app exits. Windows needs this: a closed
    /// stdin never reaches a Windows command, so ssh and the follower would stay up for good.
    private static let sshWatch =
        #"exec 3<&0; /usr/bin/ssh "$@" </dev/null 3<&- & s=$!; (cat <&3; kill $s) >/dev/null 2>&1 & exec 3<&-; wait $s"#

    /// Windows' sshd leaves the command running when the connection goes, and its writes can go
    /// on succeeding or block instead of failing (both seen under a default shell that is
    /// PowerShell, for two days). So a second runspace ends the process once the sshd above is gone (matched by
    /// start time too: Windows reuses process ids). It is started before the first write and
    /// finds that sshd itself: an ancestor already gone, or a "parent" younger than its child (a
    /// reused id), ends the process at once; while WMI gives nothing it looks again every 15 s.
    /// 2026-12-06: 45 followers were found on a Windows host, about 4 GB between them. The app
    /// had been started and ended every 4 s for a while two days before, so each connection went
    /// within a second or two. Until then the main script walked up to sshd once, before starting
    /// the watch: with sshd already gone the walk came back empty and no watch was started at all
    /// (dropping the connection 0.7 or 1.2 s after its start left the pair behind 6 times of 6;
    /// with the watch as it is now, 0 of 6, and 0 of 27 over every way a connection ends).
    /// Kept short to fit cmd.exe's 8191 characters: aliases and enum numbers, and lines marked
    /// `~S` (the state folder's) or `~D` (the dated session folder's, when there is no state
    /// folder) go only to the source that uses them (`powerShellScript`).
    /// A pass a second apart costs ten times the same code run back to back, so the process listing
    /// runs every 15 s and the tree walk as often as its own time allows (about 1% of a core).
    /// `GetFiles` gives up on a folder it may not read, hence the `gci -Recurse` fallback.
    private nonisolated static let powerShellTemplate = #"""
        $h=$env:__ENV__;if(!$h){$h=Join-Path $env:USERPROFILE '__HOME__'}
        $d=Join-Path $h '__SUB__'
        $o=[Console]::OpenStandardOutput()
        $null=[powershell]::Create().AddScript('param($p)$z=0;for(;;){if(!$z){$q=$p;for($y=0;$y -lt 4;$y++){$c=gcim Win32_Process -F "ProcessId=$q";if(!$c){if($y -and !(ps -Id $q -EA 0)){$z=-1};break};if($y -and $c.CreationDate -gt $t){$z=-1;break};$t=$c.CreationDate;if($c.Name -eq ''sshd.exe''){$z=$q;$s=(ps -Id $q).StartTime;break};$q=$c.ParentProcessId};if($y -ge 4){$z=-2}};$x=if($z -gt 0){ps -Id $z -EA 0};if($z -eq -1 -or ($z -gt 0 -and (!$x -or $x.StartTime -ne $s))){[Environment]::Exit(0)};sleep 15}').AddArgument($PID).BeginInvoke()
        function W($s){try{$b=[Text.Encoding]::ASCII.GetBytes($s+"`n");$o.Write($b,0,$b.Length);$o.Flush()}catch{exit}}
        function F($p){[IO.FileStream]::new($p,3,1,7)}
        function L($p){try{$f=F $p;$l=$f.Length;$f.Close();$l}catch{-1}}
        function S($k,$y,$p,$a,$e){$n=[int]($e-$a);$b=[byte[]]::new($n);$r=0
        try{$f=F $p;$f.Position=$a;while($r -lt $n){$c=$f.Read($b,$r,$n-$r);if($c -le 0){break};$r+=$c};$f.Close()}catch{}
        W "@F $k $y $r";try{$o.Write($b,0,$r);$o.Flush()}catch{exit}}
        function N($q){$p=$q.FullName;if($t.ContainsKey($p) -or $p -like '*\subagents\*' -or $q.Name -like 'agent-*'){return};$t[$p]=-1;$g[$p]=$w}
        W("@C ps "+[DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
        $t=@{};$g=@{};$m=(Get-Date).AddMinutes(-5);$n=0;$i=0;$e=15;$sd=Join-Path $h '__STATE__';$st=@{};$v=0;$nx=$m;$nf=$m
        for(;;){
        $w=Get-Date;$y=($w -ge $nx -or ($v -and $w -ge $nf))
        ~Dforeach($q in @(gci (Join-Path $d $w.ToString('yyyy\\MM\\dd')) -Filter '__FILTER__' -EA 0|?{$_.LastWriteTime -gt $m -or $_.CreationTime -gt $m})){N $q}
        if($y){$v=0;$x=$w.AddSeconds(-120);$c=$w.AddDays(-30)
        try{$fs=[IO.DirectoryInfo]::new($d).GetFiles('__FILTER__','AllDirectories')}catch{$fs=@(gci $d -Recurse -Filter '__FILTER__' -EA 0)}
        foreach($q in $fs){if($q.LastWriteTime -gt $m -or $q.CreationTime -gt $m -or ($q.CreationTime -gt $c -and [IO.File]::GetLastWriteTime($q.FullName) -gt $x)){N $q}}
        $j=[Math]::Min(60,[Math]::Max(5,[int](((Get-Date)-$w).TotalMilliseconds/10)));$nx=$w.AddSeconds($j);$nf=$w.AddSeconds($j/5);$m=$w.AddSeconds(-5)}
        foreach($p in @($t.Keys)){$a=$t[$p]
        if($a -ge 0 -and $g[$p] -lt $w.AddHours(-2) -and $n%10){continue}
        $s=L $p;if($s -lt 0){$t.Remove($p);continue}
        $k=Split-Path $p -Leaf
        if($a -lt 0){$c=0;$b=0;try{$f=F $p;while(($c=$f.ReadByte()) -ge 0){$b++;if($c -eq 10){break}};$f.Close()}catch{}
        S $k meta $p 0 $b;$a=$s-262144;if($a -gt $b){S $k part $p $a $s}else{S $k tail $p $b $s};$t[$p]=$s;$g[$p]=$w;$i=0}
        elseif($s -gt $a){S $k data $p $a $s;$t[$p]=$s;$g[$p]=$w;$i=0}}
        ~S$sn=@{};gci $sd -Filter '*.json' -EA 0|%{$k=$_.Name;if($_.Extension -ne '.json'){return};$sn[$k]=1
        ~Stry{$b=[IO.File]::ReadAllBytes($_.FullName)}catch{return};$q=[Convert]::ToBase64String($b)
        ~Sif($st[$k] -ne $q){$st[$k]=$q;W "@S $k $($b.Length)";try{$o.Write($b,0,$b.Length);$o.Flush()}catch{exit};$i=0;$v=1}}
        ~Sforeach($k in @($st.Keys)){if(!$sn[$k]){$st.Remove($k);W "@X $k"}}
        $n++;$i++
        if($e -ge 15){$e=0;$u=[int]!!(ps *__WORD__* -EA 0);W "@H $u"}
        $j=1;if($i -ge 60){$j=3};$e+=$j
        sleep $j}
        """#
}

/// Reads one follower's output and hands on the session files it carries, whole lines only.
/// Runs on its own queue: a first `part` is 256 KB and a tool's output can be megabytes.
final class RemoteFollowerStream: @unchecked Sendable {
    enum Event: Sendable {
        case hello(skew: TimeInterval)
        case heartbeat(agentRunning: Bool)
        case sessionFile
        case stateFile(name: String, content: Data?)
        case failed
    }

    private struct Frame {
        let name: String
        let kind: String
        var remaining: Int
        /// A file this connection already has (sent again), or the rest of one that was skipped.
        let discard: Bool
    }

    private let queue = DispatchQueue(label: "RemoteFollowerStream", qos: .utility)
    private let sink: RemoteSessionFollower.Sink
    private let accepts: @Sendable (String) -> Bool
    private let onEvent: @Sendable (Event) -> Void
    private var buffer = Data()
    private var stateBody = Data()
    private var frame: Frame?
    /// Files this connection has had the first line of.
    private var known: Set<String> = []
    /// The unfinished last line of each file.
    private var carries: [String: Data] = [:]
    private var carried = 0
    /// Files that have their first line and wait for the rest.
    private var fresh: Set<String> = []
    /// Files whose next bytes start mid-line: dropped up to the first line break.
    private var midLine: Set<String> = []
    private var skew: TimeInterval = 0
    private var agentRunning: Bool?
    private var stopped = false

    private static let maxFrame = 64 * 1024 * 1024
    /// A line longer than this is dropped, up to its line break: a host sending bytes with no
    /// line break would otherwise grow the carry without end. Codex lines of 46 MB exist.
    private static let maxLine = 64 * 1024 * 1024
    private static let maxState = 256 * 1024
    /// What one connection may make this Mac hold: a host sending file names without end, or
    /// lines that never end in many files at once, is cut off (`failed`) instead.
    static let maxFiles = 2048
    static let maxCarried = 256 * 1024 * 1024
    private static let timestampPrefix = Data(#"{"timestamp":""#.utf8)
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    init(sink: RemoteSessionFollower.Sink, accepts: @escaping @Sendable (String) -> Bool,
         onEvent: @escaping @Sendable (Event) -> Void) {
        self.sink = sink
        self.accepts = accepts
        self.onEvent = onEvent
    }

    func receive(_ data: Data) {
        queue.async {
            guard !self.stopped else { return }
            self.buffer.append(data)
            self.drain()
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            buffer = Data()
        }
    }

    private func drain() {
        while !stopped {
            if var current = frame {
                guard !buffer.isEmpty else { return }
                let count = min(current.remaining, buffer.count)
                let range = buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: count)
                if current.kind == "state" {
                    stateBody.append(buffer.subdata(in: range))
                } else if !current.discard {
                    append(buffer.subdata(in: range), to: current.name, history: current.kind != "data")
                    // Cut off for holding too much: the buffer is gone.
                    if stopped { return }
                }
                buffer.removeSubrange(range)
                current.remaining -= count
                frame = current.remaining == 0 ? nil : current
                if current.remaining == 0 { finished(current) }
                continue
            }
            guard let newline = buffer.firstIndex(of: 0x0A) else {
                // Not a line of ours and no end in sight.
                if buffer.count > 8192 { fail() }
                return
            }
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(buffer.startIndex...newline)
            header(line)
        }
    }

    private func header(_ line: String) {
        let parts = line.split(separator: " ").map(String.init)
        switch parts.first {
        case "@C":
            guard parts.count == 3, let remote = TimeInterval(parts[2]) else { return fail() }
            let difference = Date().timeIntervalSince1970 - remote
            skew = abs(difference) >= 30 ? difference.rounded() : 0
            onEvent(.hello(skew: skew))
        case "@H":
            // Every 3 s; only a change is worth the main thread.
            let running = parts.count > 1 && parts[1] == "1"
            if running != agentRunning {
                agentRunning = running
                onEvent(.heartbeat(agentRunning: running))
            }
        case "@S":
            guard parts.count == 3, let length = Int(parts[2]), (0...Self.maxState).contains(length),
                  Self.isStateName(parts[1]) else { return fail() }
            stateBody = Data()
            let next = Frame(name: parts[1], kind: "state", remaining: length, discard: false)
            if length == 0 { finished(next) } else { frame = next }
        case "@X":
            guard parts.count == 2, Self.isStateName(parts[1]) else { return fail() }
            onEvent(.stateFile(name: parts[1], content: nil))
        case "@F":
            guard parts.count == 4, let length = Int(parts[3]), (0...Self.maxFrame).contains(length),
                  Self.isFileName(parts[1]) else { return fail() }
            let name = parts[1], kind = parts[2]
            let unwanted = !accepts(name)
            var discard = false
            switch kind {
            case "meta":
                discard = known.contains(name)
                if !discard, !unwanted {
                    guard known.count < Self.maxFiles else { return fail() }
                    open(name)
                }
            case "tail", "part":
                discard = !fresh.contains(name)
                if kind == "part", !discard { midLine.insert(name) }
            case "data":
                discard = !known.contains(name) || fresh.contains(name)
            default:
                return fail()
            }
            let next = Frame(name: name, kind: kind, remaining: length, discard: discard || unwanted)
            if length == 0 { finished(next) } else { frame = next }
        default:
            // Anything else a shell prints before the script runs (a banner, a profile's echo).
            break
        }
    }

    private func finished(_ frame: Frame) {
        if frame.kind == "state" {
            onEvent(.stateFile(name: frame.name, content: stateBody))
            stateBody = Data()
            return
        }
        guard !frame.discard, frame.kind == "tail" || frame.kind == "part" else { return }
        fresh.remove(frame.name)
        onEvent(.sessionFile)
    }

    private static func isStateName(_ name: String) -> Bool {
        name.count <= 80 && name.hasSuffix(".json")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    /// The name can become a path: nothing but a plain `.jsonl` file name passes.
    private static func isFileName(_ name: String) -> Bool {
        name.count <= 160 && name.hasSuffix(".jsonl") && !name.contains("..")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    /// No file is held open: the app may have 256 at once, and a connection that lasts days
    /// sees more session files than that.
    private func open(_ name: String) {
        if case .files(let directory) = sink,
           !FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: nil) { return }
        known.insert(name)
        fresh.insert(name)
    }

    private func keep(_ rest: Data, for name: String) {
        guard !rest.isEmpty else { return }
        carries[name] = rest
        carried += rest.count
        if carried > Self.maxCarried { fail() }
    }

    /// A line of tens of megabytes comes in 64 KB pieces: only the new bytes are searched, and
    /// the carry is taken out of the dictionary so it grows in place instead of being copied.
    private func append(_ data: Data, to name: String, history: Bool) {
        guard known.contains(name) else { return }
        var data = data
        if midLine.contains(name) {
            guard let newline = data.firstIndex(of: 0x0A) else { return }
            data = data.subdata(in: data.index(after: newline)..<data.endIndex)
            midLine.remove(name)
        }
        var carry = carries.removeValue(forKey: name) ?? Data()
        carried -= carry.count
        guard let last = data.lastIndex(of: 0x0A) else {
            carry.append(data)
            if carry.count > Self.maxLine { midLine.insert(name) } else { keep(carry, for: name) }
            return
        }
        carry.append(data.subdata(in: data.startIndex..<data.index(after: last)))
        let lines = carry
        keep(data.subdata(in: data.index(after: last)..<data.endIndex), for: name)
        switch sink {
        case .files(let directory):
            // Gone when the mirror was emptied meanwhile: nothing to write to.
            guard let file = try? FileHandle(forWritingTo: directory.appendingPathComponent(name)) else { return }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: skew == 0 ? lines : shifted(lines))
            try? file.close()
        case .lines(let receive):
            receive(name, lines, skew, history)
        }
    }

    /// Every record starts `{"timestamp":"…"`; moved onto this Mac's clock.
    private func shifted(_ lines: Data) -> Data {
        var result = Data(capacity: lines.count)
        var start = lines.startIndex
        while start < lines.endIndex {
            let end = lines[start...].firstIndex(of: 0x0A).map { lines.index(after: $0) } ?? lines.endIndex
            let line = lines[start..<end]
            let prefix = Self.timestampPrefix
            if line.starts(with: prefix),
               let quote = line.dropFirst(prefix.count).prefix(40).firstIndex(of: UInt8(ascii: "\"")),
               let date = formatter.date(from: String(decoding: line[line.index(line.startIndex, offsetBy: prefix.count)..<quote], as: UTF8.self)) {
                result.append(prefix)
                result.append(Data(formatter.string(from: date.addingTimeInterval(skew)).utf8))
                result.append(line[quote...])
            } else {
                result.append(line)
            }
            start = end
        }
        return result
    }

    private func fail() {
        stopped = true
        buffer = Data()
        onEvent(.failed)
    }
}
