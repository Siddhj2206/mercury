# Feedback loop

Every user report should arrive as evidence, not as a request to go and
collect logs. Mercury has no telemetry and nothing phones home: a report
leaves the machine only when its owner files it.

## The three verbs

| Command | What it does |
|---|---|
| `mercury report` | Collects system state into `~/mercury-report-<stamp>.tar.zst`. With a `gh` login it shows the summary, asks before filing, uploads the text files as a secret gist and opens an issue labeled `needs-triage` that links it. |
| `mercury confirm <issue>` | Comments a hardware fingerprint on an existing issue: same bug, different hardware, no duplicate. |
| `mercury verify [issue]` | Without an issue, checks the booted image's cosign signature. With one, comments that the fix works on this machine's `:latest`. |

A report holds `os-release`, `image-info.json`, `bootc status`, fastfetch,
failed units, this boot's error journal, the greetd and niri journal, and
kernel warnings. A secret gist is unlisted, not private: anyone with the
link can read it.

## Triage

`filed → triaged → fixed (or wontfix)`, with the labels in
[agents/triage-labels.md](agents/triage-labels.md). When an issue links a
report, read it before asking the reporter for anything it already
contains.

## Evidence by role

| Who | Command | Evidence |
|---|---|---|
| User | `mercury report` / `confirm` / `verify` | System state, hardware fingerprints, post-fix confirmation |
| Contributor | `just validate` / `just build` / `just boot-test` / `just lint` | Buildable graph, booting image, lint-clean image |
| CI | `validate.yml`, `build.yml` | PASS/FAIL on PRs; published `:sha`, `:latest`, `:VERSION.DATE` |

CI boots the image in a VM; it does not replace reports from real
hardware.
