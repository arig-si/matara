defmodule MataraWeb.Rest.V1.WorkbenchProviderJSON do
  alias Matara.WorkbenchProviders

  def index(%{workbench_providers: providers}), do: %{data: Enum.map(providers, &data/1)}
  def show(%{workbench_provider: provider}), do: %{data: data(provider)}

  defp data(provider) do
    %{
      id: to_string(provider.id),
      name: provider.name,
      connected: WorkbenchProviders.workbench_provider_connected?(provider.id),
      floor_grants: Enum.map(provider.floor_grants, &%{floor_id: &1.floor_id})
    }
  end
end
