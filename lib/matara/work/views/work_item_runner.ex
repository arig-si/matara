defmodule Matara.Work.Views.WorkItemRunner do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Encryption
  alias Matara.Work.Events.RunnerBlocked
  alias Matara.Work.Events.RunnerNotResponding
  alias Matara.Work.Events.RunnerRunDecided
  alias Matara.Work.Events.RunnerSilencesForgotten
  alias Matara.Work.Events.RunnerUnblocked
  alias Matara.Work.Ids

  @setup_output_salt "work item setup output"

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_runners" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :run, :integer, default: 0
    field :heard, :map
    field :direct_heartbeat, :boolean, default: false
    field :parked, :map
    field :actual, :map
    field :session, :map
    field :setup_output_ciphertext, :string, redact: true
    field :blocker, :map
    field :silences, :integer, default: 0
  end

  def project(multi, %RunnerBlocked{} = event) do
    blocker = %{
      "id" => to_string(event.blocker_id),
      "reason" => to_string(event.reason),
      "detail" => event.detail,
      "run" => event.run,
      "since" => DateTime.to_iso8601(DateTime.utc_now())
    }

    update_runner(multi, event, set: [blocker: blocker])
  end

  def project(multi, %RunnerUnblocked{} = event),
    do: update_runner(multi, event, set: [blocker: nil, silences: 0])

  def project(multi, %RunnerNotResponding{} = event),
    do: update_runner(multi, event, set: [silences: event.silences])

  def project(multi, %RunnerSilencesForgotten{} = event),
    do: update_runner(multi, event, set: [silences: 0])

  def project(multi, %RunnerRunDecided{} = event) do
    Multi.update_all(
      multi,
      {__MODULE__, make_ref()},
      from(runner in __MODULE__,
        where: runner.id == ^event.work_item_id,
        update: [set: [run: fragment("GREATEST(?, ?)", runner.run, ^event.run)]]
      ),
      []
    )
  end

  def project(multi, _event), do: multi

  defp update_runner(multi, event, changes) do
    Multi.update_all(
      multi,
      {__MODULE__, make_ref()},
      from(runner in __MODULE__, where: runner.id == ^event.work_item_id),
      changes
    )
  end

  def parked_since(%__MODULE__{parked: %{"run" => run, "since" => since}, run: run}), do: since
  def parked_since(_runner), do: nil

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
