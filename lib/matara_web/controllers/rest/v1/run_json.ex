defmodule MataraWeb.Rest.V1.RunJSON do
  alias MataraWeb.WorkJson

  def state(%{current_run: current_run}), do: %{data: WorkJson.runner(current_run)}
end
