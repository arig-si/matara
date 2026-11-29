---
status: accepted
title: Keyset pagination with opaque cursors
summary: Every collection is paged by keyset with an opaque `after` cursor over a documented total order ending in `id`.
---

# Keyset pagination with opaque cursors

Offset pagination skips or repeats rows while data changes, and keyset pagination over a total order does not. The cursor is opaque and unsigned (all its values go into bound parameters), it is refused when used with other filters than it was made with, and no total counts are returned.
