defmodule Matara.WorkbenchProviders.Workers.TokenCleanup do
  @moduledoc false
  use Oban.Worker, queue: :default

  alias Matara.Access.Tokens
  alias Matara.WorkbenchProviders.Ids
  alias Matara.WorkbenchProviders.WorkbenchProviderPrincipal

  def enqueue(workbench_provider_id) do
    %{workbench_provider_id: TypeID.uuid(workbench_provider_id)}
    |> new()
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"workbench_provider_id" => uuid}}) do
    id = TypeID.from_uuid!(Ids.workbench_provider_prefix(), uuid)

    %WorkbenchProviderPrincipal{workbench_provider_id: id}
    |> WorkbenchProviderPrincipal.to_principal()
    |> Tokens.ids_for()
    |> Tokens.delete_ids()

    :ok
  end
end
