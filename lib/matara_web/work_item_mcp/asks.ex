defmodule MataraWeb.WorkItemMcp.Asks do
  @moduledoc false

  import MataraWeb.OpenApiRender, only: [render: 2]

  alias Matara.OpenApiSchema.AskResponse
  alias Matara.Work

  def read(scope, work_order_id, version, ask_id) do
    with :ok <- Work.await_asks(work_order_id, version),
         {:ok, ask} <- Work.fetch_ask(scope, ask_id),
         do: {:ok, render(ask, AskResponse)}
  end
end
