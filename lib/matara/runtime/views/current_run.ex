defmodule Matara.Runtime.Views.CurrentRun do
  @moduledoc false
  use Matara.Schema, :view
  use Matara.OpenApi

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

  defp parked_since(%__MODULE__{parked: %{"run" => run, "since" => since}, run: run}), do: since
  defp parked_since(_current_run), do: nil
end
