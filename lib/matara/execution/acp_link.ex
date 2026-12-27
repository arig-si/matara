defmodule Matara.Execution.AcpLink do
  @moduledoc "What Matara keeps of its ACP link to the agent of one Workbench, to rejoin it."
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Client
  alias Matara.Ids

  @primary_key {:workbench_id, TypeID, prefix: Ids.workbench_prefix(), type: :uuid,
                autogenerate: false}
  schema "execution_acp_links" do
    embeds_one :client, Client, on_replace: :delete
    field :ready, :boolean, default: false
    field :prompting, :boolean, default: false
    field :session_id, :string
    field :received, :integer, default: 0
    field :sent, :integer, default: 0
    field :turns, :integer, default: 0
    field :reported_nano, :integer, default: 0
    field :stops, {:array, :integer}, default: []
    field :system_in_prompt, :boolean, default: false
    field :generation, :integer, default: 0
    field :written, {:array, :map}, default: []
    field :tool_call_ids, {:array, :string}, default: []
    field :lock_version, :integer, default: 1

    timestamps(type: :utc_datetime_usec)
  end

  @columns ~w(ready prompting session_id received sent turns reported_nano stops system_in_prompt generation written tool_call_ids)a

  def overwrite(%__MODULE__{} = link) do
    holding_a_client = change(%{link | client: %Client{}})

    @columns
    |> Enum.reduce(holding_a_client, &force_change(&2, &1, Map.fetch!(link, &1)))
    |> put_embed(:client, link.client)
    |> optimistic_lock(:lock_version)
  end
end
