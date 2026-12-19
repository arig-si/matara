## Reporting failure

- A return value carries what the caller can use. A returned error reveals the failure mode.
- A function with a bang is for a caller that has nothing to do when it fails: `get_floor!` gives a Floor or raises.
- An expected failure is usually returned. It is raised where a convention carries it up to whatever runs the code, for example:
  - `Ecto.NoResultsError`, which Phoenix answers with 404 on an HTTP request
  - an exception with a `Plug.Exception` status
  - a raise in an Oban job, which fails the attempt
