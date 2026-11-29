---
status: accepted
title: Files are uploaded and downloaded through Matara, not with presigned URLs
summary: PUT /floors/{id}/files/{sha256} streams the body through Matara to the bucket, checking the hash before the last byte is sent, and GET .../content streams it back after Matara's own authorization; the S3 calls are path-style requests signed with a small SigV4 signer of our own.
---

# Files go through Matara

Presigned URLs would take the bytes off Matara, but every client would need to reach the bucket, the hash would be checked only after the object exists, and a URL would bypass the reference rules for as long as it lives. Matara streams each upload to the bucket with the declared hash as the signed `x-amz-content-sha256` and holds back the last chunk until its own hash matches, so a wrong body never becomes an object, and it serves a download only after the usual read check. Plain path-style PUT and GET need only a small SigV4 signer, tested against AWS's published example, instead of an AWS SDK.
