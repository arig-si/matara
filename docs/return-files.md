# Return Files with a Work Item

Returning a File delivers it to your immediate Customer. A child Work Item's Files go to its parent's assigned Worker. Only the user who submitted the Work Order can download or preview its root Work Item's Files.

## Return a File that you made

While your Work Item is in work, run this in your Workbench:

```sh
curl -fsS -H "Authorization: Bearer $MATARA_TOKEN" \
  -F file=@report.md "$MATARA_URL/worker/v1/return_files"
```

The response gives you `file_sha256`, the lowercase SHA-256 digest of the uploaded bytes. The upload is private and does not deliver the File on its own. You can stage up to 100 distinct Files per Attempt, at most 100 MiB per File. Repeating the same upload in the same Attempt does not use another slot.

Call the `return_result` MCP tool with your result and an `attachments` array. For each File, include a `label` (use the filename with its extension) and `file_sha256` (use the exact digest). Files are delivered in array order. Omit `attachments` for a text-only return. Your own input Files can also be returned by digest without uploading them again.

## Read or forward a child Work Item's Files

The `inbox` tool shows the label, digest, and download path for each File from a current direct child's return. To download one, send an authenticated GET to that path under `$MATARA_URL` with the same Bearer header. Choose your own local output name rather than using the label as a shell argument.

Accepting a child's result does not forward its Files. To forward selected Files, include their digests and labels in your own `return_result` call. Rejection revokes the previous delivery's download links. Returned Files are not new inputs to pass to other children.

## Download or preview a root Work Item's Files

Open the Work Order as its submitting user. The Outcome lists Files from the current return, ordered as supplied. Download is available for every File. Markdown up to 256 KiB and PNG, JPEG, GIF, or WebP up to 10 MiB may also preview. Invalid or unsupported previews do not prevent downloading.
