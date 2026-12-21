defmodule Matara.WorkbenchProviders.WorkbenchProviderPrincipal do
  @moduledoc false
  alias Matara.Access.Principal
  alias Matara.Ids

  defstruct [:workbench_provider_id]

  def to_principal(%__MODULE__{workbench_provider_id: id}),
    do: %Principal{kind: "workbench_provider", id: to_string(id)}

  def from_principal(%Principal{kind: "workbench_provider", id: id}) do
    case Ids.parse_workbench_provider_id(id) do
      {:ok, id} -> {:ok, %__MODULE__{workbench_provider_id: id}}
      :error -> {:error, :invalid_workbench_provider_id}
    end
  end

  def from_principal(%Principal{}), do: {:error, :not_workbench_provider_principal}
end
