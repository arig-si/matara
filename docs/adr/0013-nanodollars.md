---
status: accepted
title: Money is Nano(i64), never a float
summary: Every money value is a `Nano(i64)` that is parsed without floats, serialized as a digit string, added only with checked arithmetic and stored as `bigint`.
---

# Money is Nano(i64), never a float

§1.17 forbids floats and wrapping. The spike proved a `deserialize_any` visitor on plain serde_json works, inside `flatten` and `untagged` too, without `arbitrary_precision`, which MUST stay off because it breaks them. Money is never parsed through `serde_json::Value` or `f64`.
