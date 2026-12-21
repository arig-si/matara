defmodule MataraWeb.WorkItemMcp.WorkItems do
  @moduledoc false

  import MataraWeb.OpenApiRender, only: [render: 2]

  alias Matara.CrossContext
  alias Matara.OpenApiSchema.WorkItemResponse
  alias MataraWeb.WorkItemMcp.Arguments

  def act(scope, work_item_id, action, params) do
    attrs = params |> Map.delete(:work_item_id) |> Arguments.to_attrs()

    with {:ok, work_item} <- CrossContext.act_on_item(scope, work_item_id, action, attrs),
         do: {:ok, render(work_item, WorkItemResponse)}
  end
end
