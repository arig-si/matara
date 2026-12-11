defmodule MataraWeb.Rest.V1.BlockerJSON do
  alias MataraWeb.WorkJson

  def show(%{blocker: blocker}), do: %{data: WorkJson.blocker(blocker)}
end
