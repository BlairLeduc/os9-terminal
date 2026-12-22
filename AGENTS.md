# Working on OS-9 Terminal

Read the [design](docs/design.md), [current progress](docs/progress.md) and the relevant [milestone](docs/implementation-plan.md) before starting a port. The repository currently has a working Swift app. Proposed paths and commands in the plan become usable as their milestones land.

## Start and hand off

- Check `git status -sb`, `git rev-parse HEAD` and the requested branch. Preserve unrelated edits. Check that the next machine has the exact revision under test before comparing results.
- Develop and test the Mac app on **Blair's MacBook Pro**, the Linux app on **RPi-500Plus** and the Windows app on **SurfacePro6**. Start the C port beside the Swift reference on the Mac. Run portable tests on all three. Verify Ubuntu amd64 separately. Mint is optional.
- Follow the requested scope. For implementation work, use the milestone exit criteria and record commands, evidence, missing checks and next steps in the progress log. Keep unrelated refactors separate. A documentation edit alone does not require building an app.
- On handoff identify the branch, revision, milestone, first unfinished check and target machine. Transfer source through Git. Keep build products, credentials, signing keys and machine-specific configuration out of the repository.

## Implementation conventions

- Treat Swift behaviour and recorded NitrOS-9 dumps as independent references. Investigate disagreements before changing expected results. Preserve the working Mac build during migration.
- Follow the [C contract](docs/core-api.md). Use C11 for the core, C for GTK, Swift for Mac and C++17 for Win32. Keep UI, device I/O, clocks and thread management outside the core. Keep one owner per terminal and copy data across asynchronous boundaries.
- Match surrounding style and terminology. Document protocol quirks at the code that handles them. Add a regression case for each corrected behaviour. Keep code and build changes in the same reviewable step as their tests.
- Run the applicable [checks](docs/testing.md). Report skips honestly, including missing hardware. Never substitute a successful compile for a device test.

## Git and review

When committing, check the local identity and signing setup on that machine. Review `git diff --cached` and `git diff --cached --check`, sign with `git commit -S`, then verify with `git verify-commit HEAD`. GitHub signing-key registration is separate from SSH authentication. Use the requested branch and a normal push. Preserve published history unless explicitly asked to replace it.

For a requested PR, target main unless directed otherwise. Summarise affected platforms, behavioural changes, tests run and remaining hardware checks. Honour the repository's required tests. Keep merge and release actions separate from opening a PR.
