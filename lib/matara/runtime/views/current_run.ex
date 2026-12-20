defmodule Matara.Runtime.Views.CurrentRun do
  @moduledoc false
  use ExOpenApiUtils

  import Ecto.Query
  import Matara.OpenApi

  alias Ecto.Multi
  alias Matara.Ids
  alias Matara.Runtime.Events.NotResponding
  alias Matara.Runtime.Events.NotRespondingForgotten
  alias Matara.Runtime.Events.RunDecided
  alias Matara.Runtime.Events.RunsBlocked
  alias Matara.Runtime.Events.RunsUnblocked

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "current_runs" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :run, :integer, default: 0
    field :heard, :map
    field :parked, :map
    field :state, :map
    field :session, :map
    field :setup_output_ciphertext, :string, redact: true
    field :blocker, :map
    field :not_responding_count, :integer, default: 0

    field :parked_since, :utc_datetime_usec, virtual: true
    field :not_responding, :map, virtual: true
    field :setup_output, :string, virtual: true
  end

  open_api_property(key: :work_item_id, schema: id("wi"), source: :id)
  open_api_property(key: :number, schema: counter(0), source: :run)

  open_api_property(
    key: :state,
    schema:
      nullable(
        object(%{
          value: enum(~w(running waiting suspended stopped crashed image_incompatible)),
          waiting_for: nullable(required_text(200)),
          reason: nullable(text(2_000)),
          since: timestamp(),
          crashes: counter(0),
          run: counter(0)
        })
      )
  )

  open_api_property(
    key: :session,
    schema:
      nullable(
        object(%{
          status: enum(~w(working idle waiting retrying gave_up)),
          waiting_for: nullable(required_text(200)),
          until: nullable(timestamp()),
          reason: nullable(text(2_000)),
          retry: nullable(counter(1)),
          retries: nullable(counter(1)),
          turn: nullable(counter(1)),
          run: nullable(counter(0)),
          since: timestamp()
        })
      )
  )

  open_api_property(
    key: :heard,
    schema: nullable(object(%{at: timestamp(), run: nullable(counter(0))}))
  )

  open_api_property(
    key: :not_responding,
    schema:
      nullable(object(%{since: timestamp(), run: counter(0), heard_at: nullable(timestamp())}))
  )

  open_api_property(key: :silences, schema: counter(0), source: :not_responding_count)
  open_api_property(key: :parked_since, schema: nullable(timestamp()))
  open_api_property(key: :setup_output, schema: nullable(text(2_000)))

  @fields ~w(work_item_id number state session heard not_responding silences parked_since setup_output)a

  open_api_schema(
    title: "CurrentRun",
    description: "The current Run of a Work Item.",
    properties: @fields,
    required: @fields
  )

  def derive(%__MODULE__{} = run, %{since: since}) do
    %{
      run
      | parked_since: parked_since(run),
        not_responding: not_responding(run, since)
    }
  end

  def shows_setup_output?(%__MODULE__{blocker: %{"reason" => "gave_up"}}, %{state: state}),
    do: state in ~w(in_handoff in_work)

  def shows_setup_output?(_run, _item_state), do: false

  defp not_responding(%{not_responding_count: count} = run, since) when count > 0 do
    heard_at = run.heard && run.heard["at"]
    %{since: heard_at || since, run: run.run, heard_at: heard_at}
  end

  defp not_responding(_run, _since), do: nil

  def project(multi, %RunsBlocked{} = event) do
    blocker = %{
      "id" => to_string(event.blocker_id),
      "reason" => to_string(event.reason),
      "detail" => event.detail,
      "run" => event.run,
      "since" => DateTime.to_iso8601(DateTime.utc_now())
    }

    update_current_run(multi, event, set: [blocker: blocker])
  end

  def project(multi, %RunsUnblocked{} = event),
    do: update_current_run(multi, event, set: [blocker: nil, not_responding_count: 0])

  def project(multi, %NotResponding{} = event),
    do: update_current_run(multi, event, set: [not_responding_count: event.not_responding_count])

  def project(multi, %NotRespondingForgotten{} = event),
    do: update_current_run(multi, event, set: [not_responding_count: 0])

  def project(multi, %RunDecided{} = event) do
    Multi.update_all(
      multi,
      {__MODULE__, make_ref()},
      from(current_run in __MODULE__,
        where: current_run.id == ^event.work_item_id,
        update: [set: [run: fragment("GREATEST(?, ?)", current_run.run, ^event.run)]]
      ),
      []
    )
  end

  def project(multi, _event), do: multi

  defp update_current_run(multi, event, changes) do
    Multi.update_all(
      multi,
      {__MODULE__, make_ref()},
      from(current_run in __MODULE__, where: current_run.id == ^event.work_item_id),
      changes
    )
  end

  def parked_since(%__MODULE__{parked: %{"run" => run, "since" => since}, run: run}), do: since
  def parked_since(_current_run), do: nil

  def desired_state(current_run, %{state: state, since: since}) do
    run = (current_run && Map.get(current_run, :run)) || 0
    {value, reason} = of_state(state)

    case current_run && Map.get(current_run, :blocker) do
      %{"reason" => reason, "detail" => detail, "since" => held_since} when value != "stopped" ->
        %{
          "value" => "idle",
          "reason" => "held_" <> reason,
          "detail" => detail,
          "since" => held_since,
          "run" => run
        }

      _ ->
        %{
          "value" => value,
          "reason" => reason,
          "detail" => nil,
          "since" => DateTime.to_iso8601(since),
          "run" => run
        }
    end
  end

  defp of_state(state) when state in ["accepted", "cancelled"], do: {"stopped", nil}
  defp of_state(state) when state in ["in_handoff", "in_work"], do: {"running", nil}
  defp of_state("paused"), do: {"idle", "budget"}
  defp of_state(state) when state in ["pushed_back", "in_review"], do: {"idle", "customer"}
end
