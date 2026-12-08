# swoosh-action

A GitHub Action that turns a CI runner into a node you reach by its public key: across GitHub's NAT, with
no port-forward and no SSH keys to manage. Create the runner's invite on your machine before the runner
exists, then dial `me/ci-runner` while the job runs.

This page describes the default branch; the released docs are at the newest tag.

## Quickstart

This workflow serves the default set (a keyless shell, `ping`, and `speed`) and holds the runner open for
`30m`:

```yaml
name: swoosh
on:
  workflow_dispatch: {}
jobs:
  node:
    runs-on: ubuntu-latest
    steps:
      - uses: theia-hq/swoosh-action@v2
        with:
          invite: ${{ secrets.THEIA_INVITE }}
          expires: 30m
```

Save it as `.github/workflows/swoosh.yml`, push it to your default branch, then run it from the Actions
tab or with `gh workflow run swoosh.yml`.

`invite` is optional. Set it to the invite `swoosh invite <name> --new-key` printed (see
[`swoosh invite`](https://github.com/theia-hq/swoosh/blob/main/docs/reference/commands/invite.md)). The runner
joins with it: it becomes the device `me/<name>` and trusts your root, so its gate admits your devices and
anyone you share a link with. The invite carries the device's key, and it is not one-time: whoever holds it
becomes `me/<name>` until its date, so keep it in a repository secret, never in the workflow file. The
action pipes the secret into `join` on stdin, so it never enters the command line or a file. It copies the
secret to a shell variable that is not exported and unsets `SWOOSH_INVITE` before any other process starts.
`join` prints your root's key, the device name and the invite's date in the job log, and the device's key
stays on the runner's disk for the rest of the job, readable by later steps. Omit the invite to
[run self-rooted](#self-rooted-nodes) instead. [Prerequisites](#prerequisites) has the commands that
produce it.

`services` is optional and defaults to `ssh=sshd: ping=ping: speed=speed:`.
[Serve more than a shell](#serve-more-than-a-shell) has the grammar, examples, and reference links.

`public` is optional and empty by default: every service stays behind your gate. Set it to a
comma-separated list of services to open to anyone, exactly as `swoosh serve --public` takes them (e.g.
`ping,speed`). A runner sits inside a network, and `public` means anyone on the internet can reach that
service with no credential. [Open a service to anyone](#open-a-service-to-anyone) has the details.

`expires` is optional and unset by default. Set a duration (`30m`, `2h`, `1d`, as `swoosh serve --expires`
parses) to bound the node: the step then runs serve in the foreground and lives exactly as long as the
node. Omit it and the step returns once the node is up, with the node serving until the job ends. It is
refused without an `invite` (a self-rooted node is reached by a link later steps mint).
[Hold the job open](#hold-the-job-open) has the details.

`relay` is optional and empty by default, so n0's public relays carry the fallback. Set it to a relay you
run (`iroh-relay`, e.g. `https://relay.example`) and this runner offers that relay in the record it
publishes, so peers dial it through yours.

`resolver` is optional and empty by default, so the runner publishes its address record to n0's public
discovery. Set it to the `/pkarr` URL of a resolver you run (`iroh-dns-server`, e.g.
`https://dns.example/pkarr`); your own machines find the runner only if they resolve through the same one.
[Run the relay and the resolver yourself](https://github.com/theia-hq/swoosh/blob/main/docs/transports.md#self-run)
covers both.

`version` is optional and defaults to `latest`, the newest swoosh release. Set a release tag such as
`v0.10.0` to pin it. [Choose the swoosh version](#choose-the-swoosh-version) covers the install check.

## Prerequisites

1. A machine with the [`swoosh`](https://github.com/theia-hq/swoosh) client installed. Get a binary from
   the [releases](https://github.com/theia-hq/swoosh/releases) page. Your first `swoosh invite` makes your
   root on that machine.
2. The invite: run `swoosh invite ci-runner --new-key --expires 1d` on that machine. It asks for your root's
   passphrase and prints an invite. The runner becomes the device `me/ci-runner`, the name you dial later.
   A [self-rooted node](#self-rooted-nodes) skips this.
3. A Linux or macOS runner and a GitHub repository you can set secrets on. With the [`gh`
   CLI](https://cli.github.com) installed, run `gh secret set THEIA_INVITE` and paste the invite; or add
   it in the repository under Settings > Secrets and variables > Actions. The workflow reads it as
   `${{ secrets.THEIA_INVITE }}`.

## Serve more than a shell

Every entry is `name=target`, space-separated. Replace the default set to add the services you need:

```yaml
- uses: theia-hq/swoosh-action@v2
  with:
    invite: ${{ secrets.THEIA_INVITE }}
    services: "ssh=sshd: proxy:https://news.example web=tcp:127.0.0.1:8080 sock=unix:/path"
```

The set you can serve depends on the swoosh release the action installs
([Choose the swoosh version](#choose-the-swoosh-version) pins it). The
[services catalog](https://github.com/theia-hq/swoosh/blob/main/docs/reference/services.md) lists every
target and how it is gated, and
[`swoosh serve`](https://github.com/theia-hq/swoosh/blob/main/docs/reference/commands/serve.md) has the
full `name=target` grammar.

## Reach a service the job runs

The job can serve a local port (a preview build, a dashboard): set `services: "web=tcp:127.0.0.1:8080"`,
which replaces the default set, and `expires: 4h` to hold the job open for the review window. From your own
machine, `swoosh forward me/ci-runner web 8080` opens it. For a reviewer, only the runner can make a link
it admits: add a later step that runs `swoosh share web anyone --expires 4h`, and send the link privately
(whoever holds it reaches `web`). The reviewer needs the `swoosh` client installed and runs:

```sh
swoosh forward swoosh:<link> web 8080
```

Then open `http://127.0.0.1:8080`. The link reaches only `web` and ends with the window. Secrets do not
reach fork pull requests, so this is for same-repo branches.

## Open a service to anyone

Every service is gated by default: only your own devices and people you share a link with reach any of them.
Set `public` to open named services to anyone, unauthenticated:

```yaml
- uses: theia-hq/swoosh-action@v2
  with:
    invite: ${{ secrets.THEIA_INVITE }}
    services: "ping=ping: speed=speed: proxy:https://news.example"
    public: ping,speed
```

A runner sits inside a network. `public` means anyone on the internet can reach that service with no
credential, and the node opens anything it considers safe to open, including a port forward into the
network the job runs in. A public `proxy:` goes out through that network too: anyone with the key reaches
the site you named from the runner's address. The action does not narrow the list: it hands it to
`swoosh serve --public` exactly as you wrote it, and the node proves every name at startup, before it
announces anything, and refuses what has no safe public form. Name only what you meant. Callers need the
`swoosh` client installed ([releases](https://github.com/theia-hq/swoosh/releases)).

**A public service is reachable by anyone who knows the node's key.** There is no link to expire or
revoke; `expires` or the end of the job is the bound. The key is public by design and grants
nothing for the gated services.

[`swoosh serve`](https://github.com/theia-hq/swoosh/blob/main/docs/reference/commands/serve.md) has what
each service opens to a stranger and what `--public` refuses;
[Public service](https://github.com/theia-hq/swoosh/blob/main/docs/use-cases/public-service.md) covers
`--public` on a node you run yourself.

## Hold the job open

Set `expires` to a duration (`30m`, `2h`, `1d`): the step then runs `swoosh serve` in the foreground and
lives exactly as long as the node. At the deadline, or on a remote stop, the node ends gracefully and the
step passes; a real serve failure fails the step with the redacted stderr.

Omit `expires` and the step returns once the node is up, while the node keeps serving until the job ends.
The action checks the node is alive before it reports it reachable, so a node that died at startup fails
the step with the redacted error. On a self-hosted runner, the action warns that no deadline is set.

From your machine, end the node early:

```sh
swoosh stop me/ci-runner
```

The stop reaches the node's gated control service and tears it down; with `expires` set, the step then
passes.

## Reach it

```sh
swoosh ssh me/ci-runner      # a keyless shell in the runner
swoosh ping me/ci-runner     # round-trip time
swoosh speed me/ci-runner    # throughput
```

Without `expires` the action reports the node reachable once serve is up, and the node keeps serving until
the job ends. With `expires` the step is the node running, so connect while the step runs. Run
`swoosh ping me/ci-runner` to confirm reachability before a later step depends on the node.

For the end-to-end deployment, the [`theia-hq/qat`](https://github.com/theia-hq/qat) template runs this
action on demand to give a developer a keyless shell on a runner.

## Let the job reach your machines

The runner is one of your devices, so it can dial out as well as be dialed. Serve a receiver on one of your
machines (`swoosh serve recv=recv:/srv/releases`) and run the action non-blocking: it returns while the
workflow advances, and a later step pushes the artifact. The runner learns your devices' names when it
joins, so a later step names the box as `me/<name>`:

```sh
swoosh send app.tar me/deploybox
```

Each file is verified end to end on arrival, and the box admits the runner because it is one of your
devices. The same step can run `swoosh ssh me/deploybox -- <command>` instead. The full walkthrough is
[Use swoosh from CI](https://github.com/theia-hq/swoosh/blob/main/docs/use-cases/ci-runner.md).

## Outputs

The action publishes two outputs for a later step to compose instructions or a PR comment. Give the action
step an `id` (here `node`), then read them in a later step:

```yaml
      - id: node
        uses: theia-hq/swoosh-action@v2
        with:
          invite: ${{ secrets.THEIA_INVITE }}
      - run: echo "node $NODE_ID serves $SERVICES"
        env:
          NODE_ID: ${{ steps.node.outputs['node-id'] }}
          SERVICES: ${{ steps.node.outputs.services }}
```

Read an output through `env:`, as above, rather than substituting `${{ ... }}` into the script text: an
expression is pasted into the shell before it runs, so a value carrying a quote or a newline becomes part
of the command. That holds for any expression, not just these two.

- `node-id`: the node's public key (`ed01...`), the address peers dial. In join mode it is the joined
  device's key; self-rooted, the key the runner just minted.
- `services`: the services the node serves, `name=target`, exactly as passed to the action (the input or
  its default).

Both are public: the action makes and prints no link. Without `expires` they settle
while the node is still serving; with `expires`, when the node ends cleanly.

## Self-rooted nodes

Leave `invite` empty and the runner roots itself: it mints its own key and trusts only that key, so none
of your devices reach it. The action warns in the log that the node trusts only its own root, and that
setting the invite secret joins instead. There is no
`me/<name>` device to dial.

The node's key lives in a fresh home under `RUNNER_TEMP`, and the action exports `SWOOSH_HOME` for the
rest of the job, so a later step's `swoosh share` signs with that key.

`expires` is refused with an empty `invite`: a self-rooted node is reached by a link a later step mints,
and a held step blocks it. Run without `expires`, mint in a later step, and keep the job alive with a
final step.

### Share one service with one person

A person sends their public key; the workflow signs a link for that key and one service, and the person
dials with it. On their machine:

```sh
swoosh key                                       # your key, ed01...
gh workflow run exchange.yml -f requester=ed01<your-key>
```

The workflow, saved as `.github/workflows/exchange.yml`:

```yaml
name: exchange
on:
  workflow_dispatch:
    inputs:
      requester:
        description: your public key, as `swoosh key` prints it
        required: true
jobs:
  node:
    runs-on: ubuntu-latest
    steps:
      - id: node
        uses: theia-hq/swoosh-action@v2
      - name: share the shell with the requester
        env:
          REQUESTER: ${{ inputs.requester }}
          NODE_ID: ${{ steps.node.outputs['node-id'] }}
        run: |
          set -euo pipefail
          if [[ ! "$REQUESTER" =~ ^ed01[a-z2-7]{52}$ ]]; then
            echo "::error::requester: not a public key"
            exit 1
          fi
          link=$(swoosh share ssh "$REQUESTER" --expires 30m)
          printf 'node: `%s`\n\nlink: `%s`\n' "$NODE_ID" "$link" >> "$GITHUB_STEP_SUMMARY"
      - run: sleep 1800
```

The person reads the link from the summary of the run they started, then:

```sh
swoosh ssh 'swoosh:...'
```

What each part decides:

- **Who may ask.** GitHub lets only people with write access to the repository run a `workflow_dispatch`
  workflow. That permission check is the whole eligibility rule; the link carries no GitHub identity.
- **What is shared.** The service (`ssh`) and the lifetime (`30m`) are fixed in the workflow, never taken
  from the request. The request is a public key and nothing else: the pattern refuses any other text,
  because `share` also accepts `root:<key>`, which reaches every device of a root, and `anyone`.
- **Who can use it.** The link is bound to the requester's key. The node admits it only from that key, so
  the summary can show it; anyone else who dials with it is refused. Pass it where a machine goes, as in
  `swoosh ssh <link>`; it is not an invite, so never `swoosh join` it.
- **What holds the key.** The node's key sits in this job's home. Anything that runs in the job can sign
  with it, so the job runs no repository code: no checkout, no build.

The workflow shares one service, never a device. A device of your root reaches the whole node, including
the control service `swoosh stop` uses to end it. Adding a device is a person's decision, made with
`swoosh invite` where your root is kept; a workflow never makes it. Do not `swoosh share ssh` from a
node that joined with an invite: the shell can read the device's key, so a one-service link would give
whoever holds it a whole device.

The workflow does not check that the requester holds the key they send. Someone with write access can
name another person's key, and the link then works only for that key's owner, who did not ask for it. Add
a signed request that proves the requester holds the key before you let anyone without write access ask,
or let a link outlive the job.

## Rotate the invite

Create a fresh invite per use or per repo, then update the secret:

```sh
swoosh invite ci-runner --new-key --expires 1d
gh secret set THEIA_INVITE
```

The invite carries the device's key, never your root. Whoever holds it can join as `me/ci-runner` from any
machine, more than once, until its date, and reaches everything your devices serve, a shell included
where one is served. It cannot add other devices. If it leaks, run `swoosh revoke me/ci-runner` where your
root is kept. An old invite keeps working until its date, so set `--expires` short;
[`swoosh invite`](https://github.com/theia-hq/swoosh/blob/main/docs/reference/commands/invite.md) has the
window and how to shorten it.

## Choose the swoosh version

```yaml
- uses: theia-hq/swoosh-action@v2
  with:
    invite: ${{ secrets.THEIA_INVITE }}
    version: v0.10.0
```

`latest` installs the newest release, so what runs changes over time; a release tag keeps runs
reproducible. Whichever you choose, the install checks the published `.sha256` and verifies the
build-provenance attestation with `gh attestation verify` before the binary runs, so a swapped release
asset is refused.

## The node id is a public key, and the log is public

The node id is a public key, not a secret: knowing it grants nothing unless you are one of its root's devices
or hold a link it made, and every gated service stays behind the gate. The
exception is a service you name in [`public`](#open-a-service-to-anyone): the key is all anyone needs to
reach that one, so publish it only if you meant to. The action still
serves with `--quiet`, because a CI log is a public record: the readiness banner (the full node key, the
service list, the gate) never prints, and an accidental `cat` cannot republish the node's address. On a
failure the action rewrites every `ed01...` in the node's stderr to `ed01<redacted>` before echoing it.

`join` prints your root's full key (`root:ed01...`), the device name and the invite's date to the job log.
The same root key in every log ties those runs to you. It never prints the node's key. The full key is the address a stranger would dial. With every service gated, it stays on the two
machines that need it: the node's home and your contacts. Your own terminal or a private log is a fine
place to show it; a public CI log is not, unless you opened a service with `public` and meant to publish
the key. Unlike tmate's printed connection string, nothing has to be read back from the log to reach
the node.

## Self-hosted runners

On a runner that persists between jobs, the swoosh binary stays installed in `/usr/local/bin`, and each
job joins into a fresh home under `RUNNER_TEMP`. An earlier job's home, with its key, may stay on the disk
and the key works until its invite's date, so end the job with a step `if: always()` that runs
`rm -rf "$SWOOSH_HOME"`, and use short invites. A self-hosted runner
needs the `gh` CLI on `PATH`, because the install step verifies the binary's provenance with
`gh attestation verify`. Set `expires` so the node carries its own deadline and no node outlives the job;
without it the action warns that no deadline is set and the node serves until the job ends. The action
does not stop a node left by an earlier job.

## Debug a runner

Trigger the Quickstart workflow by hand to `swoosh ssh me/ci-runner` into a live runner
(`gh workflow run swoosh.yml`). To shell into a failed runner instead, add the action step to a real job
with `if: failure()`:

```yaml
- if: failure()
  uses: theia-hq/swoosh-action@v2
  with:
    invite: ${{ secrets.THEIA_INVITE }}
    expires: 20m
```

A job's `timeout-minutes` is a hard cap; the action's own deadline is `expires`.

## Troubleshooting

### Error: this is not a swoosh invite

```text
error: this is not a swoosh invite
```

The secret is set but does not hold the whole value `swoosh invite` printed: a truncated paste, a link
(`swoosh:...`), or a path. Set the repository secret to the whole printed invite, under the name the
workflow references:

```sh
gh secret set THEIA_INVITE
```

An empty secret is not this error: the node self-roots with a warning. Every other invite parse failure
prints this line and has the same fix. Secrets are not passed to workflows triggered by pull requests from
forks, so a fork run self-roots with the warning instead of joining your root.

### The node exited early

With `expires`, the node ends at its deadline or on a remote stop and the step passes; a real serve
failure fails the step with `::error::swoosh serve exited ...` and the redacted stderr below it. Without
`expires`, a node that dies in the first two seconds fails the step with
`::error::swoosh serve exited immediately.`, or prints `released early.` when a stop landed in that window.
In every failure the stderr names the cause with `ed01...` scrubbed to `ed01<redacted>`.
