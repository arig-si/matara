# Extensions

The separate programs an Owner registers on a Matara instance, and what Matara calls them for.

## Language

**Extension**:
A separate program, registered on a Matara instance under an identifier, that Matara connects to and keeps one connection with.

**Extension Event**:
Something Matara tells *Extensions* without waiting for an answer and in no order.

**Extension Hook**:
A point in one of Matara's life cycles where it calls *Extensions* and waits for each answer. Extension Hooks are ordered.

**Timer**:
A call that an *Extension* asks Matara to make to it at a time it chooses. A Timer fires once.
