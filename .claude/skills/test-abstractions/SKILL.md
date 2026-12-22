---
name: test-abstractions
description: Runs the offline render and schema tests of the Compositions. Use after changing apis/, install/, examples/ or tests/.
---

`bash hack/test.sh` from the repository root. Needs the `crossplane` CLI and a running Docker daemon;
the first run downloads images.

`bash hack/test.sh --update` rewrites `expected*.txt`. Use it only for an intended change and review
the diff: a resource missing from a later render means it would be deleted.
