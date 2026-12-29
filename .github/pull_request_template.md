## Summary
<!-- Explain why this change is needed and what it does. -->

## Related Issue
<!-- Link any related issue, e.g., Closes #123. Delete if not applicable. -->

## Verification
<!-- List the exact commands you ran and their results (and note anything you could not run). -->
- [ ] `make check` passes locally
- [ ] `make generate` run (if `api/openapi.yaml` or Go config changed)
- [ ] New design plan added under `docs/plans/` (for features; past plans untouched)
- [ ] Applicable extended gates run (`make e2e`, `make api-fuzz`, `make load-test`, `make -C backend bench-compare`, `make k8s-smoke`)

## Breaking Changes / Notes
<!-- Delete this section if there are no breaking changes or rollout notes. -->
