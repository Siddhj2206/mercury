## What problem are you solving?
<!-- Write this in your own words. One paragraph. No AI. -->

- [ ] I am using an agent and I take responsibility for this PR

---

## Changes

<!-- Agent/tool-generated summary below this line is fine -->

## Testing

- [ ] `just validate` passes
- [ ] `just boot-test` passes (automated boot smoke test)
- [ ] `just lint` passes on a built image
- [ ] `just boot-fast` or `just boot-vm` — desktop comes up, no regressions

## Checklist

- [ ] New BST elements wired into `deps.bst`
- [ ] Patches in `patches/` regenerated if junction refs changed

## Reported bugs

If this fixes a reported issue, link it (`Fixes #N`). Once the fix is in
`:latest`, the reporter confirms it on their hardware with
`mercury verify <issue-number>`.
