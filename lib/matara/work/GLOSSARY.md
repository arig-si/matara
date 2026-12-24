# Work

Hands a request from a *Customer* to a *Supplier* as a *Work Item* of a *Work Order*, and follows it until it is accepted or cancelled. Work does not know what kind of *Worker* does the work.

## Language

**Ask**:
A question or a direction from the *Worker* of a *Work Item* to its *Customer* or to the *Worker* of a child *Work Item*. It stays open until answered or until its *Work Item* is accepted or cancelled.

**Attempt**:
One pass at fulfilling a *Work Item*, numbered from one and advanced by rejection.

**Blocker**:
Something a *Worker* raises on its *Work Item* when it cannot go on without help. It stays open until cleared.

**Customer**:
Who a *Work Item* is for: the user who submitted the *Work Order* for its root, or the *Worker* of the parent *Work Item* for a child.

**Supplier**:
The *Station* a *Work Item* is assigned to.

**Work Item**:
A request assigned to a *Supplier* within a *Work Order*.

**Work Order**:
A tree of *Work Items* pinned to one *Revision*.

**Work Part**:
A step a *Worker* plans toward the result of its *Work Item*. It may depend on other *Work Parts* of that *Work Item*.
It starts in state "planned", and its *Worker* can mark it started, done or cancelled.
A *Work Item* marks the *Work Part* it contributes to.

**Worker**:
The one assigned to work on a *Work Item* for its *Supplier*. A *Work Item* has at most one at a time, and a new assignment replaces the previous one.
