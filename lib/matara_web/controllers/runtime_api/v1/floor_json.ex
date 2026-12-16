defmodule MataraWeb.RuntimeApi.V1.FloorJSON do
  import MataraWeb.Rest.ViewHelpers

  def index(%{page: page}), do: as_page(page)
end
