---
status: accepted
title: Files are content-addressed, immutable and owned by a Floor; one object per hash in the bucket
summary: A File is identified by its Floor and the sha256 of its content, never changes, and is stored once per hash at sha256/<hash> in the bucket, shared by every Floor that has it.
---

# Files are content-addressed

Skills and Attachments need blobs that a frozen Revision or a History Event can name forever, and the same content is often uploaded again. A File is the row `files (floor_id, sha256)` with its size and media type, and its bytes live at `sha256/<hash>` in the checkout's bucket, so a second upload of the same content returns the same File and a fork copies references, not bytes. A Floor gets a File row only from an upload whose bytes Matara hashed itself, so knowing a hash never grants a Floor content it did not receive; because one object can back several Floors, deleting an unreferenced File (not built yet) MUST check every Floor's rows before removing the object.
