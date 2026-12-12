defmodule Matara.Runtime.Views.CurrentRun do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Encryption
  alias Matara.Runtime.Events.NotResponding
  alias Matara.Runtime.Events.NotRespondingForgotten
  alias Matara.Runtime.Events.RunDecided
  alias Matara.Runtime.Events.RunsBlocked
  alias Matara.Runtime.Events.RunsUnblocked
  alias Matara.Work

  @setup_output_salt "work item setup output"

  @primary_key {:id, TypeID, prefix: Work.work_item_prefix(), type: :uuid}
  schema "current_runs" do
    field :work_order_id, TypeID, prefix: Work.work_order_prefix(), type: :uuid
    field :run, :integer, default: 0
    field :heard, :map
    field :direct_heartbeat, :boolean, default: false
    field :parked, :map
    field :actual, :map
    field :session, :map
    field :setup_output_ciphertext, :string, redact: true
    field :blocker, :map
    field :not_responding_count, :integer, default: 0
  end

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

  def setup_output(%__MODULE__{setup_output_ciphertext: nil}), do: nil

  def setup_output(%__MODULE__{setup_output_ciphertext: ciphertext}) do
    case Encryption.decrypt(ciphertext, @setup_output_salt) do
      {:ok, output} -> output
      :error -> nil
    end
  end

  def encrypt_setup_output(nil), do: nil
  def encrypt_setup_output(output), do: Encryption.encrypt(output, @setup_output_salt)
end
