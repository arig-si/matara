defmodule MataraWeb.Rest.V1.GroupJSON do
  alias ExOpenApiUtils.Mapper

  def index(%{page: page}), do: %{page | data: Enum.map(page.data, &Mapper.to_map/1)}

  def show(%{group: group}), do: %{data: Mapper.to_map(group)}
end
