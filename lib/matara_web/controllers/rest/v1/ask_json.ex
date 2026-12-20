defmodule MataraWeb.Rest.V1.AskJSON do
  import MataraWeb.Rest.ViewHelpers, only: [as_data: 2, as_page: 2]

  alias Matara.OpenApiSchema.AskResponse

  def index(%{page: page}), do: as_page(page, AskResponse)
  def show(%{ask: ask}), do: as_data(ask, AskResponse)
end
