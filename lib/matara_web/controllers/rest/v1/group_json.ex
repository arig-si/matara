defmodule MataraWeb.Rest.V1.GroupJSON do
  @fields [:id, :revision_id, :name, :parent_group_id, :root_station_id, :position]

  def show(%{group: group}), do: %{data: Map.take(group, @fields)}
end
