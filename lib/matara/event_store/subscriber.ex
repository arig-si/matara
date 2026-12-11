defmodule Matara.EventStore.Subscriber do
  @moduledoc """
  Describes a subscriber: a process that runs in the background, follows one
  partition and handles each of its events once. `name` names it within its
  partition, `partition` is the partition's name, such as `"billing"`, `decode`
  turns a `RecordedEvent` into an event, as in `Matara.EventStore.Aggregate`,
  and `handle` is a function `(Ecto.Multi.t(), event) -> Ecto.Multi.t()` that
  adds the writes for one decoded event to the Multi, the same shape as
  `execute/4`'s `:projections`. Each event gets a Multi of its own, so step
  names need only be unique within one event. `after_commit`, which may be left
  out, is a function `(changes) -> any`. Once a batch has committed, it is
  called with the changes of each event's Multi, in order. It is how a
  subscriber tells others what it wrote. It is not called for a batch that was
  rolled back, nor when the process stops between the commit and the call.

  `start_from` says where a new subscription starts: `:origin`, the default,
  handles every event of the partition, and `:current` only those appended
  after it was created. A subscription that exists keeps its place.

  `max_failures`, `:infinity` by default, is how many times in a row the
  subscriber tries an event before it skips it. After a batch fails, the
  subscriber handles the events of that batch one by one, so it knows which
  event failed. A skipped event is recorded as a
  `Matara.EventStore.SkippedEvent` with its last error, in the same transaction
  that moves the position past it. `Matara.EventStore.skipped_events/1` lists
  them, `retry_skipped_event/2` hands one to the subscriber again and forgets
  it when that commits, and `discard_skipped_event/2` forgets it.

  A projection is a subscriber whose writes are views. A subscriber may also
  act, for example by calling another context.

  The partition must exist: a subscriber that starts before it stops with
  `{:partition_not_found, partition}`. The subscriber keeps its place in a
  `Matara.EventStore.Subscription`, known by its partition and name, which it
  creates the first time it starts. Each batch's writes and the subscription's
  position commit in one transaction, which first moves the position from the
  value it read to the batch's last event and stops when the position had
  already moved. So an event is handled once even when the subscriber crashes
  or restarts in the middle of a batch, or a second copy runs on another node.
  After a restart it continues after the last batch it committed. It handles
  the partition's events in order. A batch that fails is rolled back, logged
  and retried with backoff, unless the subscriber skips the event.

  Start one under the application's supervision tree with
  `{Matara.EventStore.Subscriber, subscriber}`, or
  `{Matara.EventStore.Subscriber, {subscriber, opts}}`. The options are
  `:batch_size`, the most events handled in one transaction (100),
  `:poll_interval`, how often it looks for events in milliseconds when it hears
  no notification (5000) or `:infinity`, `:listen`, whether it wakes on the
  notification of an append (true), and `:callers`, the processes the
  subscriber runs on behalf of, put in its `$callers` as a `Task` has them, so
  that a test's SQL sandbox reaches it.

  `await/4` returns once the subscriber has handled the event at
  `stream_version` of `stream_name`, the stream it was appended to.
  """

  alias Ecto.Multi
  alias Matara.EventStore.SubscriberServer

  @registry Matara.EventStore.Registry

  @enforce_keys [:name, :partition, :decode, :handle]
  defstruct @enforce_keys ++ [after_commit: nil, start_from: :origin, max_failures: :infinity]

  def registry, do: @registry

  def child_spec(%__MODULE__{} = subscriber), do: child_spec({subscriber, []})

  def child_spec({%__MODULE__{} = subscriber, opts}) do
    %{
      id: {__MODULE__, subscriber.partition, subscriber.name},
      start: {SubscriberServer, :start_link, [{subscriber, opts}]}
    }
  end

  defdelegate await(subscriber, stream_name, stream_version, timeout \\ 5_000),
    to: SubscriberServer

  @doc false
  def handle_event(repo, subscriber, event) do
    case Multi.new() |> subscriber.handle.(subscriber.decode.(event)) |> repo.transaction() do
      {:ok, changes} -> {:ok, changes}
      {:error, step, reason, _changes} -> {:error, {step, reason}}
    end
  end

  @doc false
  def after_commit(%__MODULE__{after_commit: nil}, _handled), do: :ok
  def after_commit(%__MODULE__{after_commit: fun}, handled), do: Enum.each(handled, fun)
end
