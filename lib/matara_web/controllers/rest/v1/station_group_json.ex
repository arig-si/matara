defmodule MataraWeb.Rest.V1.StationGroupJSON do
  import MataraWeb.Rest.ViewHelpers

  def index(%{page: page}), do: as_page(page)
  def show(%{group: group}), do: as_data(group)
end
