defmodule MataraWeb.WorkerApi.V1.SpendJSON do
  import MataraWeb.Rest.ViewHelpers, only: [as_data: 2]

  alias Matara.OpenApiSchema.WorkItemResponse

  def spend(%{item: item}), do: as_data(item, WorkItemResponse)
end
