defmodule MataraWeb.Rest.V1.BlockerJSON do
  alias MataraWeb.Shared.Views.Blocker

  def show(%{blocker: blocker}), do: %{data: Blocker.show(blocker)}
end
