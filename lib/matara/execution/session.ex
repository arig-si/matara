defmodule Matara.Execution.Session do
  @moduledoc "A conversation with a model that a Harness holds in the Workbench of one Work Item. It goes on when the Harness exits and is started again, until it cannot be resumed or the Workbench is gone. Its version goes up with everything that happens in it."
  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Execution.SessionMessage
  alias Matara.Ids

  @primary_key {:id, TypeID, prefix: Ids.session_prefix(), type: :uuid, autogenerate: false}
  schema "execution_sessions" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :workbench_id, TypeID, prefix: Ids.workbench_prefix(), type: :uuid
    field :instructions, :string
    field :prompt, :string
    field :version, :integer, default: 0
    field :state, Ecto.Enum, values: [:starting, :idle, :running, :lost], default: :starting
    field :runs, :integer, default: 0
    field :outcome, Ecto.Enum, values: [:done, :failed, :interrupted]
    field :error, :string
    field :lost_because, Ecto.Enum, values: [:not_resumed, :workbench_gone]
    field :started_at, :utc_datetime_usec
    field :running_at, :utc_datetime_usec
    field :idle_at, :utc_datetime_usec
    field :lost_at, :utc_datetime_usec
    has_many :messages, SessionMessage

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(session, attrs) do
    session
    |> cast(attrs, [:id, :work_item_id, :workbench_id])
    |> validate_required([:id, :work_item_id, :workbench_id])
    |> unique_constraint(:work_item_id)
  end

  def after_happenings(happenings, now),
    do: Enum.reduce(happenings, %{updated_at: now}, &Map.merge(&2, set(&1, now)))

  def runs(happenings), do: Enum.count(happenings, &(&1 == :running))

  def messages(%__MODULE__{} = session, happenings, now) do
    {messages, _run} =
      happenings
      |> Enum.with_index(session.version - length(happenings) + 1)
      |> Enum.flat_map_reduce(session.runs - runs(happenings), fn
        {:running, _number}, run ->
          {[], run + 1}

        {{:wrote, text, final}, number}, run ->
          {[message(session, number, run, text, final, now)], run}

        _other, run ->
          {[], run}
      end)

    messages
  end

  defp message(session, number, run, text, final, now) do
    %{
      session_id: session.id,
      number: number,
      run: run,
      final: final,
      text: text,
      written_at: now
    }
  end

  defp set(:started, now), do: %{state: :idle, started_at: now}
  defp set(:resumed, _now), do: %{state: :idle}
  defp set(:running, now), do: %{state: :running, running_at: now, outcome: nil, error: nil}
  defp set({:wrote, _text, _final}, _now), do: %{}

  defp set({:idle, outcome, error}, now),
    do: %{state: :idle, idle_at: now, outcome: outcome, error: error}

  defp set({:lost, reason}, now), do: %{state: :lost, lost_at: now, lost_because: reason}
end
