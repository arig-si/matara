defmodule MataraWeb.Rest.V1.StationJSON do
  @fields [
    :id,
    :revision_id,
    :group_id,
    :name,
    :title,
    :job,
    :prompt,
    :position,
    :skills,
    :mcp_servers,
    :extensions,
    :setup
  ]

  def show(%{station: station}) do
    profiles = Enum.map(station.profiles, &(&1 |> Map.from_struct() |> Map.delete(:id)))
    %{data: station |> Map.take(@fields) |> Map.put(:profiles, profiles)}
  end
end
