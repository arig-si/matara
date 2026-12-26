defmodule Matara.WorkbenchProviders.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_owner: 1]

  @impl true
  def authorize(:manage_workbench_providers, scope, _) when is_owner(scope), do: true
  def authorize(_, _, _), do: false
end
