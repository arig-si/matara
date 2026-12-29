# Extensions

The separate programs an Owner registers on a Matara instance, and what Matara calls them for.

## Language

**Decision Provider**:
What an *Extension* offers for judging some state with typed questions, under a plain name. Two Extensions may offer one under the same name.

**Disabled Extension**:
An *Extension* an Owner has turned off. It stays registered, and Matara does not connect to it or call it.

**Extension**:
A separate program, registered on a Matara instance under an identifier, that Matara connects to and keeps one connection with.

**Extension Event**:
Something Matara tells *Extensions* without waiting for an answer and in no order.

**Extension Hook**:
A named call that Matara makes to *Extensions*. It calls them one after another, in order, and waits for each answer before it continues.

**Extension Route**:
An HTTP route an *Extension* serves, which a User's browser reaches through Matara. The Extension declares those that need no sign-in.

**Extension Storage**:
The values Matara keeps under keys for one *Extension*. Only that Extension writes them; an Owner can read them, except a secret's value.

**Media Model**:
What an *Extension* offers for making images, videos, audio or 3D models, with an input of its own.

**Timer**:
A call that an *Extension* asks Matara to make to it at a time it chooses. A Timer fires once.

**UI Fragment**:
The markup an *Extension* answers to show something in Matara's UI, built only from the tags Matara draws.

**Web Provider**:
What an *Extension* offers for searching the web, reading web pages or both, under a plain name. Two Extensions may offer one under the same name.
