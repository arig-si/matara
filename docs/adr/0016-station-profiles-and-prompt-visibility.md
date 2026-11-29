---
status: accepted
title: Station profiles live on the Revision; prompts are private
summary: A Station's title, job, prompt and run profiles are columns of the Revision's Station row, and a Station Worker reads only its own Station's prompt.
---

# Station profiles live on the Revision; prompts are private

They are columns of `stations` rather than a separate table because a Station row already belongs to one Floor Revision, so the existing freeze on submission and copy on fork cover them with no new rule. Another Station's prompt is absent from the JSON while an unset one is `null`, so a runner can tell "not allowed" from "empty"; profiles stay visible so a requesting Station can choose one. A Work Item stores its profile's name rather than a copy, because the frozen Revision resolves the name to the same profile for the life of the Work Order.
