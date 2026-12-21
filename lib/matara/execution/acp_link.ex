defmodule Matara.Execution.AcpLink do
  @moduledoc "What Matara keeps of its ACP link to the agent of one Workbench, to rejoin it."
  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Ids

  @primary_key {:workbench_id, TypeID, prefix: Ids.workbench_prefix(), type: :uuid,
                autogenerate: false}
  schema "execution_acp_links" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid

    field :handshake_state, Ecto.Enum,
      values: [:not_started, :initializing, :opening_session, :configuring, :done],
      default: :not_started

    field :session_id, :string
    field :received, :integer, default: 0
    field :sent, :integer, default: 0
    field :turns, :integer, default: 0
    field :next_request, :integer, default: 1
    field :request_id, :integer
    field :request_kind, Ecto.Enum, values: [:initialize, :session, :configure, :prompt]
    field :pending_tools, :map, default: %{}
    field :reported_nano, :integer, default: 0
    field :stops, {:array, :integer}, default: []
    field :resumable, :boolean, default: false
    field :system_in_prompt, :boolean, default: false
    field :session_capabilities, :map, default: %{}
    field :generation, :integer, default: 0
    field :lock_version, :integer, default: 1

    timestamps(type: :utc_datetime_usec)
  end

  @columns ~w(handshake_state session_id received sent turns next_request request_id request_kind pending_tools reported_nano stops resumable system_in_prompt session_capabilities generation)a

  def overwrite(%__MODULE__{} = link) do
    @columns
    |> Enum.reduce(change(link), &force_change(&2, &1, Map.fetch!(link, &1)))
    |> optimistic_lock(:lock_version)
  end
end
