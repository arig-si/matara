defmodule Matara.WorkbenchProvidersFixtures do
  @moduledoc false

  alias Matara.WorkbenchProviders

  def unique_workbench_provider_name, do: "Provider #{System.unique_integer([:positive])}"

  def workbench_provider_fixture(scope, attrs \\ %{}) do
    attrs = Enum.into(attrs, %{name: unique_workbench_provider_name(), floor_grants: []})
    {:ok, workbench_provider} = WorkbenchProviders.create_workbench_provider(scope, attrs)
    workbench_provider
  end
end
