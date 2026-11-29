---
status: accepted
title: Service Accounts without a Station may submit Work Orders
summary: A member-or-higher Service Account without a Station acts with its role's rights, including submitting and judging Work Orders, so `submitted_by` is a User or a Service Account.
---

# Service Accounts without a Station may submit Work Orders

domain.md §8.3 (role rights for non-Station Service Accounts) conflicts with T1/§5/§1.12, which name a User, and the requester chose §8.3 (requester decision Q-2) so automation can submit and judge Work Orders. The API exposes `submitted_by: {kind, id}`, and Station Workers still MUST NOT submit.
