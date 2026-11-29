---
status: accepted
title: A Skill is one tar.gz archive, not a list of Files
summary: A Skill points to one .tar.gz File of its Floor holding its folder, which Matara checks as the File streams in, instead of a list of {path, sha256} rows.
---

# A Skill is one archive

A Skill stored as a list of Files lost each file's mode, so its scripts reached the sandbox without the executable bit. A Skill is now one `.tar.gz` File holding its folder, which keeps modes and links and replaces the whole Skill in one step; the cost is that Matara reads every upload as an archive while it streams to the bucket (paths, links, entry types and an unpacked-size cap), keeps the result with the File, and would open the archive again to show its files.
