defmodule Matara.WorkbenchProviders.Offer do
  @moduledoc "A kind of Workbench a Workbench Provider can supply."

  @enforce_keys [:name, :labels, :capacity]
  defstruct [:name, :labels, :capacity]
end
