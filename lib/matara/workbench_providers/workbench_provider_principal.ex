defmodule Matara.WorkbenchProviders.WorkbenchProviderPrincipal do
  @moduledoc false
  alias Matara.Access.Principal
  alias Matara.Input
  alias Matara.WorkbenchProviders.Ids

  defstruct [:workbench_provider_id]

  def to_principal(%__MODULE__{workbench_provider_id: id}),
    do: %Principal{kind: "workbench_provider", id: TypeID.uuid(id)}

  def from_principal(%Principal{kind: "workbench_provider", id: id}) do
    case Input.parse_uuid(id) do
      {:ok, uuid} ->
        id = TypeID.from_uuid!(Ids.workbench_provider_prefix(), uuid)
        {:ok, %__MODULE__{workbench_provider_id: id}}

      :error ->
        {:error, :invalid_workbench_provider_id}
    end
  end

  def from_principal(%Principal{}), do: {:error, :not_workbench_provider_principal}
end
