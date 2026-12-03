# Changelog

All notable changes to matara are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/). All Matara components share one version number; a summary for each Matara release is in [matara-ce](https://github.com/arig-si/matara-ce/blob/main/CHANGELOG.md).

## [Unreleased]

### Added

- Submit, monitor, and review Work Orders from an MCP client using the Customer MCP endpoint. (#15)
- When a Work Order request takes more than two lines to preview, use “Read full request” to open it with Markdown formatting. (#12)

### Changed

- Deleting a Floor now happens in the background. `DELETE /rest/v1/floors/{id}` answers `202 Accepted` once the deletion is queued, and the Floor is listed until it is gone. A storage failure while removing the Floor's Files no longer fails the request and is retried. Upgrading runs a database migration that adds the job tables. (#16)
- The web interface and APIs now use Asks for questions and directions. Existing Asks and their answers carry over on upgrade. (#14)
- Work Order cards show a plain-text preview of the Floor's commitment and render Markdown in the full commitment dialog. (#11)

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
