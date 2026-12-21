defmodule Matara.WorkbenchProviders.Workbench do
  @moduledoc "A Workbench as its Workbench Provider reports it."

  @enforce_keys [:id, :offer, :state, :reference]
  defstruct [:id, :offer, :state, :reference, :message]
end
