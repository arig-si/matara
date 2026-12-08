# Changelog

All notable changes to matara are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/). All Matara components share one version number; a summary for each Matara release is in [matara-ce](https://github.com/arig-si/matara-ce/blob/main/CHANGELOG.md).

## [Unreleased]

### Added

- Replace the Work Order page at /orders/:id with one that shows every state of a Work Order and lets a signed-in member answer, change the budget, amend, accept, reject and cancel (#133)
- Give the event-sourced side of Work the list of the Work Orders screen (#131)
- Give the event-sourced side of Work the reads a runner makes about its own Work Item (#132)
- Give the event-sourced side of Work the reads of what waits on a reader (#130)
- Give the event-sourced side of Work the reads of Work Items (#129)
- Tell agents to prefer the simple solution over the exact one (#128)
- Give the Git repositories of a Work Order their own context, Matara.Repositories (#127)
- Bring the person's side of approvals to the event-sourced Work side (#126)
- Bring the runner's side of approvals to the event-sourced Work Item (#125)
- Give the event-sourced Work Order its History, built by a background projection (#124)
- Keep a Work Item's transcript on the event-sourced side (#122)
- Bring attachments and the profile change to the event-sourced Work Item (#123)
- Give the runner of an event-sourced Work Item its token (#121)
- Tell a runtime what is wanted of each runner on the event-sourced side (#120)
- Add the Runner of a Work Item to the event-sourced side (#119)
- Keep what a runner reports about its Work Item on the event-sourced side (#118)
- Keep the large texts of Work out of its events (#116)
- Give a Work Item its inbox on the event-sourced side, built by a background projection (#113)
- Run a background projection of a partition with Matara.EventStore.Projection (#112)
- Add the rules about a paused Work Item to the event-sourced Work Order (#110)
- Add spend and budget to the event-sourced Work Order (#108)
- Add Asks to the event-sourced Work Order (#107)
- Add CI check for migration timestamps (#104)
- Add a child Work Item and cancel to the event-sourced Work Order (#103)
- Add a Work Item's handoff and review to the event-sourced Work Order (#101)
- Add the first Work views, written in the transaction of their events (#100)
- Start an event-sourced Work Order with submit (#99)
- Support MCP protocol version 2026-07-28 on the customer MCP (#97)
- Add Matara.EventStore, an event store on Postgres with optimistic stream versions, one ordered partition per bounded context, and subscriptions (#93)
- Publish an image for every commit on main (#88)
- Add an architecture check that covers every module reference (#35)
- Add a Reach architecture policy for the target context map, with today's violations as a baseline (#29)
- The Reach code analysis package is available in development and test, and is not part of a release. (#23, #24)
- Install Oban for background jobs (#21)
- Add a customer MCP endpoint for running Work Orders (#15)
- Show the full Work Order request when its preview is clipped (#12)

### Changed

- Rename Matara.Work.Evented to Matara.Work (#136)
- Move every caller of the old Work facade to Matara.Work.Evented (#134). REST, the Work Item MCP and the customer MCP now send and accept prefixed Work ids (`wo_`, `wi_`, `ask_`) under the same field names; Work Orders in the old tables no longer show, so upgrade onto an empty database.
- Say in each Work event which state the Work Item ended in (#117)
- Wait for the inbox projection before a test subscribes to it (#115)
- Decide a Work command again when its Work Order changed underneath it (#114)
- Keep the event-sourced Work Order unaware of who called it (#106)
- Clean up the warnings in CI's mix test step (#105)
- Cover the Work layer in `.reach.exs` with one pattern, so a new Work module needs no line there (#102)
- Move the re-encryption of all secrets from Matara.Floors to MataraOps (#96)
- Make Matara.Accounts the only module that reads the users table (#95)
- Move Matara.History and Matara.Inbox under Matara.Work (#92)
- Make Matara.Revisions the one door to the Revisions context (#91)
- Join Floors through the Matara.Floors facade outside the Floors context (#90)
- Give Matara.Floors the layout of Revisions and Work (#89)
- Tidy up after the Work restructuring (#87)
- Fold Work Actions into the Items slice and split Ask (#86)
- Give each Work use-case slice its own authorize (#85)
- Move the Work visibility functions into Matara.Work.Queries (#84)
- Turn Matara.Work.Approvals into slices (#83)
- Turn Work runs, heartbeats, transcripts and runner tokens into slices (#82)
- Turn Matara.Work into a facade over use-case and query slices (#81)
- Reach the rest of the Work context through Matara.Work from web and CrossContext (#80)
- Reach approvals through Matara.Work from web and CrossContext (#79)
- Reach runs, heartbeats, transcripts and runner tokens through Matara.Work from web and CrossContext (#78)
- Rename Matara.Work.Input and Matara.Work.Page to Matara.Input and Matara.Page (#77)
- Merge the work_orders and work_agents Reach layers into work (#76)
- Move the run ended rule from Matara.Work.ApprovalSession to Matara.Work.Item (#75)
- Move the Work Orders screen query to Matara.CrossContext (#74)
- Add the approval_waiting flag in Matara.CrossContext (#73)
- Call Matara.Work.Approvals and Matara.Work.Run directly instead of through Matara.Work (#72)
- Record the approval detail in History when an approval event is appended (#71)
- Make Matara.Work the owner of runner tokens (#70)
- Move resolving a runner's scope out of Matara.Accounts (#69)
- Revoke a runner token in Matara.Work (#68)
- Mint a runner token in Matara.CrossContext (#67)
- Stop Matara.Work.Wanted depending on Matara.Work.Heartbeat (#66)
- Encrypt Work Item setup output with Matara.Encryption; setup output stored before the upgrade is no longer readable after it (#65)
- Move the runner's Floor visibility to Revisions; a runner that renames or deletes another Floor, or uploads a File to it, now gets forbidden instead of not found (#64)
- List Floors in Matara.CrossContext (#63)
- Create and rename a Floor in Matara.CrossContext; renaming a Floor to a default Revision of another Floor is now a validation error on `default_revision_id` instead of not found, and a taken name is reported before the default Revision is checked (#62)
- Sequence a Floor's hard delete in Matara.CrossContext (#60)
- Move Matara.Revisions.Configuration to the platform layer (#59)
- Move the Floor secret reference functions to the Revisions context (#58)
- Have callers pass the attached-files query to Floors.Files (#57)
- Move the Floor's Work Order check out of Floors into Matara.CrossContext (#56)
- Move resolving an Extension for a runner to the Work context (#55)
- Move the encryption primitive into a platform module, Matara.Encryption (#54)
- Give Extensions its own change broadcast (#53)
- Move the Extension reference functions to the Revisions context (#52)
- Move Extensions out of the Floors namespace (#51)
- Accounts uses the scope it is given, and `Accounts.refresh_scope` reports a failed reload as not found (#50)
- Work, History and Inbox use the scope they are given instead of refreshing it (#49)
- Floors, Extensions and Revisions use the scope they are given instead of refreshing it (#47)
- Refresh the kept scope at long-lived entry points (#46)
- Rename Question to Ask across the Matara engine (#14)
- Cap the commitment preview and render Markdown in a dialog (#11)
- Move Skill from the Files context to the Floors context (#17)
- Make Files a storage-only context (#18)
- Remove the Floor from File and its storage (#19)
- Document Files, Floor Files and Skill archives (#20)
- Give Floor reads one entry point in Matara.Floors (#22)
- Separate Floor visibility from the action policy (#26)
- Make deleting a Floor a soft delete (#27)
- Move the agent tools into the web layer (#30)
- Split the MCP modules into one namespace per endpoint (#31)
- Move the operator commands into a MataraOps layer. To re-encrypt secrets, run `bin/matara eval "MataraOps.Release.reencrypt_secrets()"`. (#32)
- Move access tokens and the Scope into a new Access context (#33)
- Move the Revision modules into a new Revisions context (#34)
- Move the Skill functions from Matara.Floors to a new Matara.Revisions facade (#36)
- Move the Revision functions into a Revisions use-case slice (#37)
- Move the Profile selection functions into a Profiles use-case slice (#38)
- Move the Station Group functions into a StationGroups use-case slice (#39)
- Move the read-only Revisions functions into a Queries namespace (#40)
- Move the Station functions from Matara.Floors into a Stations use-case slice (#41)
- Move fork_revision into a Fork use-case slice (#42)
- Move freeze_for_order from Matara.Floors into a Freeze use-case slice (#43)
- Share one record fetch in Matara.Repo and move the MCP secret references into Revisions (#44)
- Move the runner Station reads from Matara.Floors into the Stations use-case slice (#45)

### Removed

- Remove the old Work (#135). Its tables are dropped, so upgrade onto an empty database.
- Remove two unused Floor query functions (#61)

### Fixed

- Fix two authorization rules in Matara.Floors: setting the default revision has its own action, and the system scope is refused file reads (#94)
- Fix a race in the removed-person LiveView test (#48)

### Security

- Limit password sign-in attempts per client address and per email (#109)

## [0.3.0] - 2026-12-01

### Added

- Stations can declare MCP servers. Matara forwards the harness's calls to them and stores the Floor secrets they need. (#1)
- Extensions: services registered with Matara that Stations call through it, using keys Matara holds. (#5)
- Station setup scripts run before the harness starts. A failing script holds the Work Item and shows the end of its output to people who can see the Work Order. (#5)
- Expose the pinned Revision number to Extensions and runners (#6)
- Hold Work Items whose Station image cannot run the runner (#8)

### Security

- Floor secrets and Extension keys are encrypted with `MATARA_SECRETS_KEY` (at least 32 characters), kept apart from `SECRET_KEY_BASE`. To rotate it, set `MATARA_SECRETS_KEY_PREVIOUS`, run `bin/matara eval "Matara.Release.reencrypt_secrets()"`, then remove the previous key. `matara docker up` generates and keeps the key for a local stack. (#1, #5)

## [0.2.0] - 2026-12-01

Changes up to this version are not listed here.
