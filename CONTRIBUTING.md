# CONTRIBUTING

Mercury is a personal, single-maintainer image — but sane drive-by PRs are
welcome.

## ⚠️ Mercury uses BuildStream 2 — not Containerfiles

Mercury is built with **[BuildStream 2](https://buildstream.build/)** (BST),
not a Containerfile or DNF/RPM like Bluefin/ublue images. There is no
package layer to edit; software changes are BST element changes.

Read [`AGENTS.md`](AGENTS.md) first — build instructions, BST workflow,
commit style, and mandatory gates live there.

## Prerequisites

- `podman` — required for BST sandbox execution
- `just` — `brew install just` or your OS package manager

BST itself runs inside the pinned `bst2` container — use `just bst ...`
rather than installing `bst` directly.

## Pull requests

- Open PRs against `main`, the only branch.
- Run `just validate` before opening a PR; image changes also want
  `just build`, `just lint` and `just boot-test`, or the `build` label.
- Follow [Conventional Commits](https://www.conventionalcommits.org/) for
  commit messages, with an `Assisted-by:` trailer (not `Co-authored-by:`).

```text
PR to main
  → validate.yml (static checks, zizmor)
  → `build` label → build.yml (BST build → chunkify → lint → boot test)

push to main
  → build.yml → signed :<sha>, :latest, :VERSION.DATE
```

Fork PRs never get the `build` path: it needs repository secrets. The
maintainer re-pushes a fork's change to a same-repo branch when it needs a
full build. [docs/pr-checklist.md](docs/pr-checklist.md) lists what a PR
should show; [docs/feedback-loop.md](docs/feedback-loop.md) covers user
reports.

## Where things live

```
project.conf          # BST project configuration
elements/             # BST element files (.bst) — one per package
patches/              # Patches applied to junction elements via patch_queue
files/                # Static files installed by elements
```

Full build reference and BST workflow: [`AGENTS.md`](AGENTS.md) and
[`docs/build.md`](docs/build.md).
