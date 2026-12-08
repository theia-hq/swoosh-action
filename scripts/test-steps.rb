#!/usr/bin/env ruby
# frozen_string_literal: true

# Exercise the action's own decisions by RUNNING them. The action is a wrapper: it installs a pinned
# binary, joins with an invite or self-roots, calls `swoosh serve`, and emits two outputs. Everything about a
# service, a target, or a public name belongs to swoosh and is proven at `serve` before the node is
# announced, so nothing here re-checks it. What is left is the handful of rules the action alone can make,
# because they happen before swoosh exists or concern files swoosh does not write.
#
# The step bodies live in `run:` blocks, so the test extracts each block from action.yml and executes it
# against a stub `swoosh` on PATH and scratch $GITHUB_OUTPUT / $GITHUB_ENV files, then asserts what the
# stub actually received and what was actually written. Nothing here matches on the step's TEXT: a rule
# proved by substring is a rule that survives being rewritten in another spelling, or gutted to `:`, with
# the test still green.
#
# Run: ruby scripts/test-steps.rb

require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
ACTION_PATH = File.join(ROOT, "action.yml")
# One token per argv word, joined by a byte no service entry can hold, so the stub's record of what serve
# received survives spaces and quoting intact.
ARGV_SEPARATOR = "\u001F"
INSTALL_STEP = 0
NODE_STEP = 1

# The action's own `services` default: what the node serves when a caller sets only `public`.
DEFAULT = ["ssh=sshd:", "ping=ping:", "speed=speed:"].freeze
# What the stub `key` prints, and the invite every scenario passes unless it runs self-rooted. The invite
# spans two lines, split by CR then LF, so every invited run also proves that each line is masked.
KEY = "ed01deadbeefcafe"
INVITE = "invite-one\r\ninvite-two"
INVITE_LINES = ["invite-one", "invite-two"].freeze
# Where the install step puts the verified binary, and the one path the node step may run it from.
INSTALLED = "/usr/local/bin/swoosh"
# Variables no swoosh child may see: the invite, a stray `invite` an earlier step exported, and the ones
# swoosh reads as defaults for its own flags, which only the action's inputs may decide.
WITHHELD = %w[SWOOSH_INVITE invite SWOOSH_RELAY SWOOSH_RESOLVER SWOOSH_LOCAL SWOOSH_PEER SWOOSH_QUIET].freeze
# What an earlier step in the job left in the environment.
INHERITED = {
  "invite" => "inherited", "SWOOSH_RELAY" => "https://inherited.example", "SWOOSH_RESOLVER" => "https://inherited.example/pkarr",
  "SWOOSH_LOCAL" => "1", "SWOOSH_PEER" => "ed01peer=127.0.0.1:1", "SWOOSH_QUIET" => "1"
}.freeze
# What the stub `join` prints once it has read stdin, so the log shows what came before it.
JOINED = "stub: join ran"

Result = Struct.new(:code, :log, :outputs, :environment, :invocations, :homes, :joined, :decoyed)

def step_body(index)
  YAML.safe_load(File.read(ACTION_PATH))["runs"]["steps"][index]["run"]
end

# `swoosh`, replaced by a recorder. `serve` holds the process open so the step's liveness check passes,
# unless `--expires` puts serve in the foreground, where the real binary returns when the node ends, or
# `SWOOSH_SERVE_FAIL` makes it die at startup the way a bad gate or a taken port would. Every call also
# records the home it ran in, whether that home was empty, and which WITHHELD variables it inherited;
# `key` leaves a file in the home, the way the real one makes a key; `join` keeps what it read on stdin.
# The recorder sits at its own path, swapped in for INSTALLED; a decoy `swoosh` on PATH records any call
# that went through PATH instead.
def install_stub(work)
  bin = File.join(work, "bin")
  pinned = File.join(work, "pinned")
  [bin, pinned].each { |dir| Dir.mkdir(dir) }
  decoy = File.join(bin, "swoosh")
  File.write(decoy, <<~DECOY)
    #!/usr/bin/env bash
    printf '%s\\n' "$1" >> "$SWOOSH_DECOY_LOG"
    exit 99
  DECOY
  path = File.join(pinned, "swoosh")
  File.write(path, <<~STUB)
    #!/usr/bin/env bash
    printf '%s\\037' "$@" >> "$SWOOSH_ARGV_LOG"
    printf '\\n' >> "$SWOOSH_ARGV_LOG"
    if [ -n "$(ls -A "${SWOOSH_HOME:-/nonexistent}" 2>/dev/null)" ]; then state=used; else state=empty; fi
    inherited=
    for name in #{WITHHELD.join(' ')}; do
      if [ -n "${!name+set}" ]; then inherited="$inherited $name"; fi
    done
    printf '%s\\037%s\\037%s\\037%s\\n' "$1" "${SWOOSH_HOME:-}" "$state" "${inherited# }" >> "$SWOOSH_HOME_LOG"
    case "$1" in
      key)
        : > "$SWOOSH_HOME/key"
        echo #{KEY}
        ;;
      join)
        cat > "$SWOOSH_JOIN_STDIN"
        echo "#{JOINED}"
        ;;
      serve)
        printf '%s' "$$" > "$SWOOSH_SERVE_PID"
        if [ -n "${SWOOSH_SERVE_FAIL:-}" ]; then
          echo "#{KEY} failed to bind" >&2
          exit 7
        fi
        case " $* " in *" --expires "*) exit 0 ;; esac
        sleep 30
        ;;
    esac
  STUB
  [decoy, path].each { |file| File.chmod(0o755, file) }
  path
end

# `scratch` is the run's RUNNER_TEMP: a new one per run, or an earlier run's, for a second run in one job.
def run_step(work, body, inputs, scratch = nil)
  scratch ||= Dir.mktmpdir("scenario", work)
  paths = %w[log out env argv pid homes joined decoy].to_h { |name| [name.to_sym, File.join(scratch, name)] }
  script = File.join(scratch, "step.sh")
  File.write(script, body.gsub(INSTALLED, File.join(work, "pinned", "swoosh")))
  File.delete(paths[:joined]) if File.exist?(paths[:joined])
  environment = INHERITED.merge({
    "PATH" => "#{File.join(work, 'bin')}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH', '')}",
    "GITHUB_ACTION_PATH" => ROOT, "RUNNER_TEMP" => scratch,
    "GITHUB_OUTPUT" => paths[:out], "GITHUB_ENV" => paths[:env],
    "SWOOSH_ARGV_LOG" => paths[:argv], "SWOOSH_SERVE_PID" => paths[:pid],
    "SWOOSH_HOME_LOG" => paths[:homes], "SWOOSH_JOIN_STDIN" => paths[:joined], "SWOOSH_DECOY_LOG" => paths[:decoy],
    "RUNNER_ENVIRONMENT" => "github-hosted", "SWOOSH_INVITE" => INVITE, "THEIA_SERVICES" => "",
    "THEIA_PUBLIC" => "", "EXPIRES" => "", "GH_TOKEN" => "token", "SWOOSH_REF" => "latest",
    "SWOOSH_SERVE_FAIL" => "", "RELAY" => "", "RESOLVER" => ""
  }).merge(inputs)
  [paths[:out], paths[:env], paths[:argv], paths[:homes], paths[:decoy]].each { |file| File.write(file, "") }

  pid = Process.spawn(environment, "bash", script, out: paths[:log], err: %i[child out])
  _, status = Process.wait2(pid)
  # A backgrounded stub serve outlives the step. Kill the ONE pid it recorded, never by name: another
  # agent or the founder may be running the real binary on this machine.
  if File.size?(paths[:pid])
    begin
      Process.kill("KILL", File.read(paths[:pid]).to_i)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
  end
  invocations = File.read(paths[:argv]).lines.map { |line| line.chomp.split(ARGV_SEPARATOR, -1)[0..-2] }
  homes = File.read(paths[:homes]).lines.map { |line| line.chomp.split(ARGV_SEPARATOR, -1) }
  joined = File.exist?(paths[:joined]) ? File.read(paths[:joined]) : nil
  Result.new(status.exitstatus, File.read(paths[:log]), parse_kv(paths[:out]), parse_kv(paths[:env]), invocations,
             homes, joined, File.read(paths[:decoy]).lines.map(&:chomp))
end

# Read a runner file the way the runner does: `key=value` lines, plus the multi-line `key<<delimiter`
# form. A `nil` delimiter records that the value was written UNFENCED, which is the finding.
def parse_kv(path)
  pairs = {}
  lines = File.read(path).lines.map(&:chomp)
  index = 0
  while index < lines.size
    line = lines[index]
    index += 1
    if (fenced = line.match(/\A([^=<]+)<<(.+)\z/))
      body = []
      while index < lines.size && lines[index] != fenced[2]
        body << lines[index]
        index += 1
      end
      index += 1
      pairs[fenced[1]] = { value: body.join("\n"), delimiter: fenced[2] }
    else
      key, _, value = line.partition("=")
      pairs[key] = { value: value, delimiter: nil }
    end
  end
  pairs
end

def serve_argv(result)
  result.invocations.select { |argv| argv.first == "serve" }
end

# A written value is safe only if it went inside a block whose delimiter is unguessable and drawn per
# write: a constant (or a small random) delimiter is a value an input can close.
def check_written(result, key, expected, where, findings)
  written = result.outputs[key] || result.environment[key]
  return findings << "#{where}: nothing wrote `#{key}`" if written.nil?

  findings << "#{where}: `#{key}` was written unfenced, so a value with a line break appends its own keys" if written[:delimiter].nil?
  unless written[:delimiter].nil? || written[:delimiter].match?(/\Agha_[0-9a-f]{32}\z/)
    findings << "#{where}: `#{key}` was fenced with #{written[:delimiter].inspect}, not 16 fresh urandom bytes"
  end
  findings << "#{where}: `#{key}` is #{written[:value].inspect}, expected #{expected.inspect}" unless written[:value] == expected
  written[:delimiter]
end

# Every `::` line the runner would honour as a workflow command.
def commands(log)
  log.lines.map(&:chomp).select { |line| line.start_with?("::") }
end

# What serve RECEIVED: every service entry as a positional after `--`, and no service word before it.
def check_serve_argv(result, services, flags, where, findings)
  calls = serve_argv(result)
  # Exactly one: a second call, however it is spelled (`timeout 3600 swoosh serve ...`), is a second argv
  # nothing above proved.
  return findings << "#{where}: serve was called #{calls.size} times, expected once: #{calls.inspect}" unless calls.size == 1

  argv = calls.first
  separator = argv.index("--")
  return findings << "#{where}: serve got #{argv.inspect} with no `--`, so a dash-leading services token is a FLAG" if separator.nil?

  findings << "#{where}: serve got #{argv[(separator + 1)..].inspect} after `--`, expected #{services.inspect}" unless argv[(separator + 1)..] == services
  before = argv[1...separator]
  findings << "#{where}: serve got #{before.inspect} before `--`, expected #{(['--quiet'] + flags).inspect}" unless before == ["--quiet"] + flags
end

def check_syntax(findings)
  [INSTALL_STEP, NODE_STEP].each do |index|
    Dir.mktmpdir do |work|
      script = File.join(work, "step.sh")
      File.write(script, step_body(index))
      _, error, status = Open3.capture3("bash", "-n", script)
      findings << "action.yml step #{index}: does not parse: #{error.strip}" unless status.success?
    end
  end
end

# How the step reached swoosh: only the verified binary, never one found on PATH; `join` only with an
# invite, with no argument but the reach flags and the invite on stdin; every line of the invite masked
# before `join`, and printed nowhere else; the invite in no argv word and no child's environment; no call
# to a retired verb; and every call in one fresh home, the one exported.
def check_calls(result, invited, where, findings, reach = [])
  findings << "#{where}: ran a `swoosh` found on PATH: #{result.decoyed.inspect}" unless result.decoyed.empty?
  retired = result.invocations.map(&:first) & %w[identity adopt]
  findings << "#{where}: called the retired #{retired.inspect}" unless retired.empty?
  joins = result.invocations.select { |argv| argv.first == "join" }
  if invited
    findings << "#{where}: join was called #{joins.size} times, expected once" unless joins.size == 1
    findings << "#{where}: join got #{joins.first[1..].inspect}, expected #{reach.inspect}" if joins.size == 1 && joins.first[1..] != reach
    findings << "#{where}: join read #{result.joined.inspect} on stdin, expected the invite" unless result.joined == INVITE
    check_masks(result, where, findings)
  else
    findings << "#{where}: self-rooted, but called join" unless joins.empty?
  end
  leaked = result.invocations.flatten.select { |word| INVITE_LINES.any? { |line| word.include?(line) } }
  findings << "#{where}: the invite reached argv: #{leaked.inspect}" unless leaked.empty?
  result.homes.each do |verb, _, _, inherited|
    findings << "#{where}: `#{verb}` inherited #{inherited}" unless inherited.to_s.empty?
  end

  home = result.environment["SWOOSH_HOME"]
  return findings << "#{where}: nothing exported SWOOSH_HOME" if home.nil?

  findings << "#{where}: SWOOSH_HOME was written unfenced into $GITHUB_ENV" if home[:delimiter].nil?
  findings << "#{where}: no call recorded its home" if result.homes.empty?
  result.homes.each do |verb, seen, _, _|
    findings << "#{where}: `#{verb}` ran in #{seen.inspect}, not the exported #{home[:value].inspect}" unless seen == home[:value]
  end
  first = result.homes.first
  findings << "#{where}: `#{first[0]}` ran in a home that was not fresh" if first && first[2] != "empty"
  home[:delimiter]
end

# A mask is one log line and covers one line: each line of the invite needs its own, before `join` can
# print anything, and no other log line may carry any part of it.
def check_masks(result, where, findings)
  log = result.log.lines.map(&:chomp)
  joined_at = log.index(JOINED)
  INVITE_LINES.each do |part|
    masked_at = log.index("::add-mask::#{part}")
    if masked_at.nil?
      findings << "#{where}: no `::add-mask::` for the invite line #{part.inspect}"
    elsif joined_at.nil? || masked_at > joined_at
      findings << "#{where}: the invite line #{part.inspect} was masked after `join` ran"
    end
  end
  shown = log.select { |line| INVITE_LINES.any? { |part| line.include?(part) } && !line.start_with?("::add-mask::") }
  findings << "#{where}: printed the invite outside a mask: #{shown.inspect}" unless shown.empty?
end

# The paths that DO something: what serve received, and what reached the two runner files.
def check_step_runs(findings)
  Dir.mktmpdir do |work|
    install_stub(work)
    body = step_body(NODE_STEP)
    findings << "the node step does not run swoosh from #{INSTALLED}" unless body.include?(INSTALLED)
    delimiters = []

    # The whole path, with a public list that passes through to serve as ONE argv (serve splits on the
    # commas and proves each name itself).
    happy = run_step(work, body, "THEIA_SERVICES" => DEFAULT.join(" "), "THEIA_PUBLIC" => "ping,speed")
    where = "step(services default, public ping,speed)"
    findings << "#{where}: exited #{happy.code}: #{happy.log}" unless happy.code.zero?
    delimiters << check_written(happy, "node-id", KEY, where, findings)
    delimiters << check_written(happy, "services", DEFAULT.join(" "), where, findings)
    check_serve_argv(happy, DEFAULT, ["--public", "ping,speed"], where, findings)
    delimiters << check_calls(happy, true, where, findings)

    # The action no longer narrows the public set: a forward the operator named is their own informed
    # choice, delivered verbatim, and the node rules on it at startup. This row is the reversal.
    forward = run_step(work, body, "THEIA_SERVICES" => "web=tcp:127.0.0.1:8080", "THEIA_PUBLIC" => "web")
    where = "step(a public forward)"
    findings << "#{where}: exited #{forward.code}: #{forward.log}" unless forward.code.zero?
    check_serve_argv(forward, ["web=tcp:127.0.0.1:8080"], ["--public", "web"], where, findings)

    # A services token that begins with a dash must arrive as DATA, whatever the call looks like.
    smuggle = ["raw=file:/etc/passwd", "--public-unsafe", "raw"]
    dashed = run_step(work, body, "THEIA_SERVICES" => smuggle.join(" "))
    check_serve_argv(dashed, smuggle, [], "step(a dash-leading services token)", findings)

    # A folded yaml block (`>`) collapses to one line and keeps a trailing newline: it is the same list a
    # `>-` writes, so it serves, and the trimmed value is what is written out.
    folded = run_step(work, body, "THEIA_SERVICES" => "ping=ping: speed=speed:\n")
    where = "step(a folded yaml block)"
    findings << "#{where}: exited #{folded.code}: #{folded.log}" unless folded.code.zero?
    check_serve_argv(folded, ["ping=ping:", "speed=speed:"], [], where, findings)
    delimiters << check_written(folded, "services", "ping=ping: speed=speed:", where, findings)

    # The two reach inputs pass through as their own flags, each as ONE argv, and an empty one adds
    # nothing: a `--relay ""` would be a flag the node has to rule on rather than the default it already
    # has. The values are opaque to this action by ruling, so they arrive verbatim and swoosh refuses a bad
    # one; a URL that begins with a dash must therefore still arrive as DATA, never as a flag.
    reach = run_step(work, body, "THEIA_SERVICES" => "ping=ping:",
                     "RELAY" => "https://relay.example", "RESOLVER" => "https://dns.example/pkarr")
    where = "step(relay and resolver)"
    findings << "#{where}: exited #{reach.code}: #{reach.log}" unless reach.code.zero?
    reach_flags = ["--relay", "https://relay.example", "--resolver", "https://dns.example/pkarr"]
    check_serve_argv(reach, ["ping=ping:"], reach_flags, where, findings)
    delimiters << check_calls(reach, true, where, findings, reach_flags)

    # Only one named: the other stays n0's, which is serve's own default and takes no flag.
    relay_only = run_step(work, body, "THEIA_SERVICES" => "ping=ping:", "RELAY" => "https://relay.example")
    where = "step(relay only)"
    findings << "#{where}: exited #{relay_only.code}: #{relay_only.log}" unless relay_only.code.zero?
    check_serve_argv(relay_only, ["ping=ping:"], ["--relay", "https://relay.example"], where, findings)
    if relay_only.log.include?("--resolver")
      findings << "#{where}: an unset resolver still reached serve's argv: #{relay_only.log}"
    end

    # `expires` runs serve in the foreground, and settles the outputs on its own path.
    timed = run_step(work, body, "THEIA_SERVICES" => "ping=ping:", "EXPIRES" => "10m")
    where = "step(expires 10m)"
    findings << "#{where}: exited #{timed.code}: #{timed.log}" unless timed.code.zero?
    delimiters << check_written(timed, "services", "ping=ping:", where, findings)
    check_serve_argv(timed, ["ping=ping:"], ["--expires", "10m"], where, findings)

    # Self-rooted: no invite and no join, the same fresh home exported, and the node's own key published.
    rooted = run_step(work, body, "THEIA_SERVICES" => "ping=ping:", "SWOOSH_INVITE" => "")
    where = "step(self-rooted)"
    findings << "#{where}: exited #{rooted.code}: #{rooted.log}" unless rooted.code.zero?
    delimiters << check_written(rooted, "node-id", KEY, where, findings)
    delimiters << check_calls(rooted, false, where, findings)

    # A second run in the same job (same RUNNER_TEMP): a home of its own, and the first node's left alone.
    again = run_step(work, body, { "THEIA_SERVICES" => "ping=ping:" }, File.dirname(rooted.homes.first&.at(1) || work))
    where = "step(a second run in one job)"
    findings << "#{where}: exited #{again.code}: #{again.log}" unless again.code.zero?
    delimiters << check_calls(again, true, where, findings)
    first, second = [rooted, again].map { |run| run.environment.dig("SWOOSH_HOME", :value) }
    findings << "#{where}: reused the first run's home #{first.inspect}" if first.nil? || first == second
    findings << "#{where}: deleted the first run's home" unless first && File.exist?(File.join(first, "key"))

    # A node that died at startup: the step fails with serve's own code, and NOTHING is published. An
    # output settled before the liveness check would name a node no peer can reach, and the echoed stderr
    # is the one place the node's key could reach a public log, so it goes through the redaction.
    died = run_step(work, body, "THEIA_SERVICES" => "ping=ping:", "SWOOSH_SERVE_FAIL" => "1")
    where = "step(serve dies at startup)"
    findings << "#{where}: expected serve's own exit 7, got #{died.code}: #{died.log}" unless died.code == 7
    findings << "#{where}: failed, but wrote #{died.outputs.keys.inspect}" unless died.outputs.empty?
    findings << "#{where}: echoed the node's key unredacted: #{died.log}" if died.log.include?(KEY)
    findings << "#{where}: did not echo serve's stderr: #{died.log}" unless died.log.include?("ed01<redacted>")

    # One delimiter per write, drawn fresh: a pinned one is a fence an input can close.
    drawn = delimiters.compact
    findings << "the delimiter is not drawn per write: #{drawn.inspect}" unless drawn.uniq.size == drawn.size

    check_refusals(work, findings)
  end
end

# The three refusals the action still makes, and the only three: each fires before anything runs, exits 1,
# says why exactly once, serves nothing, and writes nothing to either runner file.
def check_refusals(work, findings)
  body = step_body(NODE_STEP)
  refusals = {
    # A literal yaml block (`|`) keeps its interior newlines, and `read` stops at the first one: line two
    # onward would be dropped silently, and the value is written to $GITHUB_OUTPUT besides.
    "a multi-line services list" => { "THEIA_SERVICES" => "ping=ping:\nnode-id=ed01ATTACKER" },
    # `expires` is echoed back by serve's own parse error, and the failure path re-emits that stderr into
    # the public log, so the shape is proven here instead.
    "a workflow command in expires" => { "THEIA_SERVICES" => "ping=ping:", "EXPIRES" => "30m\n::error::FORGED" },
    "a duration with no unit" => { "THEIA_SERVICES" => "ping=ping:", "EXPIRES" => "30" },
    # The log reader starts a line at a lone CR too, so each input this step prints, or that `read` splits,
    # refuses CR and LF alike, and never reprints the value.
    "a CR in services" => { "THEIA_SERVICES" => "ping=ping:\r::error::SMUGGLED" },
    "a line break in public" => { "THEIA_SERVICES" => "ping=ping:", "THEIA_PUBLIC" => "ping\n::error::SMUGGLED" },
    "a CR in relay" => { "THEIA_SERVICES" => "ping=ping:", "RELAY" => "https://x\r::error::SMUGGLED" },
    "a line break in resolver" => { "THEIA_SERVICES" => "ping=ping:", "RESOLVER" => "https://x\n::error::SMUGGLED" }
  }
  refusals.each do |why, inputs|
    result = run_step(work, body, inputs)
    where = "step(#{why})"
    findings << "#{where}: expected a refusal (exit 1), got #{result.code}: #{result.log}" unless result.code == 1
    findings << "#{where}: refused, but served anyway: #{serve_argv(result).inspect}" unless serve_argv(result).empty?
    findings << "#{where}: refused, but wrote #{result.outputs.keys.inspect}" unless result.outputs.empty?
    findings << "#{where}: refused, but wrote #{result.environment.keys.inspect} into the job environment" unless result.environment.empty?
    emitted = commands(result.log)
    findings << "#{where}: emitted #{emitted.size} workflow commands, not one refusal: #{emitted.inspect}" unless emitted.size == 1
    findings << "#{where}: the refusal reprinted the value: #{result.log}" if result.log.include?("SMUGGLED")
  end

  # The install step's own refusal. `version` is concatenated into a download URL before any binary
  # exists, so its shape is proven first; the refusal must not reprint the value, or the payload rides the
  # refusal into a log that honours `::` lines.
  payload = "v1\n::stop-commands::hax\n::notice::pwned"
  install = run_step(work, step_body(INSTALL_STEP), "SWOOSH_REF" => payload)
  where = "step(a workflow command in version)"
  findings << "#{where}: expected a refusal (exit 1), got #{install.code}: #{install.log}" unless install.code == 1
  emitted = commands(install.log)
  findings << "#{where}: emitted #{emitted.size} workflow commands, not one refusal: #{emitted.inspect}" unless emitted.size == 1
  leaked = payload.lines.map(&:chomp).reject(&:empty?).select { |part| install.log.include?(part) }
  findings << "#{where}: the refusal reprinted #{leaked.inspect} from the rejected value" unless leaked.empty?
end

# The one dependency the `--` separator rests on: that the binary treats everything after it as data.
# Runs only where a binary is present (CI installs none), so it corroborates the argv check above rather
# than replacing it. Never kills anything but the child it spawned.
def check_binary(findings)
  binary = ENV["SWOOSH_BIN"] || ENV["PATH"].to_s.split(File::PATH_SEPARATOR)
                                           .map { |dir| File.join(dir, "swoosh") }
                                           .find { |path| File.executable?(path) }
  return "skipped (no swoosh binary)" unless binary && File.executable?(binary)

  Dir.mktmpdir do |home|
    output, code = run_binary(binary, home, ["serve", "--quiet", "--", "--public-unsafe", "raw"])
    if code.nil? || code.zero?
      findings << "#{binary}: `serve -- --public-unsafe raw` did not refuse (exit #{code.inspect}): the `--` " \
                  "separator no longer makes a dash-leading services token data"
    elsif !output.include?("names no service")
      findings << "#{binary}: `serve -- --public-unsafe raw` refused, but not as an unknown service: #{output.strip}"
    end
  end
  "ran against #{binary}"
end

def run_binary(binary, home, args)
  Open3.popen2e({ "SWOOSH_HOME" => home, "RUST_LOG" => "error" }, binary, *args) do |stdin, out, wait|
    stdin.close
    # A regression here could BIND a node instead of failing, so bound the wait and kill this exact pid.
    watchdog = Thread.new do
      sleep 20
      begin
        Process.kill("KILL", wait.pid)
      rescue Errno::ESRCH
        nil
      end
    end
    output = out.read
    status = wait.value
    watchdog.kill
    [output, status.exitstatus]
  end
end

def main
  findings = []
  check_syntax(findings)
  check_step_runs(findings) if findings.empty?
  binary = check_binary(findings)

  if findings.empty?
    puts "the action's steps ran 16 scenarios (8 ran, 8 refused); live binary #{binary}"
  else
    findings.each { |finding| warn finding }
    exit 1
  end
end

main
