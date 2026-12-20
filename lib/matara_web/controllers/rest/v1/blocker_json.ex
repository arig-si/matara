defmodule MataraWeb.Rest.V1.BlockerJSON do
  import MataraWeb.Rest.ViewHelpers, only: [as_data: 2]

  alias Matara.OpenApiSchema.BlockerResponse

  def show(%{blocker: blocker}), do: as_data(blocker, BlockerResponse)
end
