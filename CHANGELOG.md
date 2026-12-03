# Changelog

All notable changes to matara are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/). All Matara components share one version number; a summary for each Matara release is in [matara-ce](https://github.com/arig-si/matara-ce/blob/main/CHANGELOG.md).

## [Unreleased]

### Added

- The Reach code analysis package is available in development and test, and is not part of a release. (#23, #24)
- Matara includes Oban for background jobs, stored in the Matara database. Upgrading runs a migration that adds Oban's tables; no jobs run yet. (#21)
- Submit, monitor, and review Work Orders from an MCP client using the Customer MCP endpoint. (#15)
- When a Work Order request takes more than two lines to preview, use “Read full request” to open it with Markdown formatting. (#12)

### Changed

- The web interface and APIs now use Asks for questions and directions. Existing Asks and their answers carry over on upgrade. (#14)
- Work Order cards show a plain-text preview of the Floor's commitment and render Markdown in the full commitment dialog. (#11)
- Skill moved from the Files context to the Floors context, with no change in behaviour. (#17)
- Files now only stores File bytes and rows for Matara's own code; a Floor's Files moved to the Floors context and the attachment rule to the Work context, with no change in behaviour. (#18)
- Local File storage keeps each File's bytes once, at `files/<sha256>` under `MATARA_FILES_DIR`. The upgrade moves existing bytes there from their per-Floor directories; S3 storage is unchanged. Runners no longer see Skill archives among a Floor's Files; they download them as Skills. Deleting a Skill removes its archive's bytes unless other Files still use them. Deleting a Floor removes its Files and Skills first; if that is interrupted, the Floor stays with what is left, and deleting it again finishes. Internally, a File no longer belongs to a Floor. (#19)
- The documentation now describes Files, Floor Files and Skill archives as they work: a File has no Floor or name, a Floor holds Floor Files, and a Skill's archive is not a Floor File. (#20)
- Every check of whether a Floor exists or may be used now starts from one query in the Floors context, with no change in behaviour. (#22)
- Which Floors and Revisions a caller can see is now decided apart from which actions it may perform, by one policy in the Floors context, with no change in behaviour. (#26)
- Deleting a Floor now marks it deleted: it disappears at once, and a background job removes it with its Files and Skills 12 hours later. Its name stays taken until then. Upgrading runs a migration that adds the deletion time to Floors. (#PR)

## [0.3.0] - 2026-12-01

### Added

- Stations can declare MCP servers. Matara forwards the harness's calls to them and stores the Floor secrets they need. (#1)
- Extensions: services registered with Matara that Stations call through it, using keys Matara holds. (#5)
- Station setup scripts run before the harness starts. A failing script holds the Work Item and shows the end of its output to people who can see the Work Order. (#5)
- The identity an Extension receives includes `revision`, the Floor Revision number. Runners are given it at start. (#6)
- A Work Item whose Station image cannot run the runner, such as an Alpine image, is held with a plain explanation before any token is issued. (#8)

### Security

- Floor secrets and Extension keys are encrypted with `MATARA_SECRETS_KEY` (at least 32 characters), kept apart from `SECRET_KEY_BASE`. To rotate it, set `MATARA_SECRETS_KEY_PREVIOUS`, run `bin/matara eval "Matara.Release.reencrypt_secrets()"`, then remove the previous key. `matara docker up` generates and keeps the key for a local stack. (#1, #5)

## [0.2.0] - 2026-12-01

Changes up to this version are not listed here.
