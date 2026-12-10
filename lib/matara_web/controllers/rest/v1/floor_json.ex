defmodule MataraWeb.Rest.V1.FloorJSON do
  def show(%{floor: floor, default_revision: revision}) do
    %{
      data: %{
        id: floor.id,
        name: floor.name,
        top_group_name: floor.top_group_name,
        default_revision_id: floor.default_revision_id,
        default_revision_number: revision.number
      }
    }
  end
end
