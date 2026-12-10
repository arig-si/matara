defmodule MataraWeb.Rest.V1.RunJSON do
  alias MataraWeb.WorkJson

  def actual(%{runner: runner}), do: %{data: WorkJson.runner(runner)}
end
