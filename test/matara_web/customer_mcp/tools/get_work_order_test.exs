defmodule MataraWeb.CustomerMcp.Tools.GetWorkOrderTest do
  use Matara.DataCase, async: true

  alias Anubis.Server.Frame
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Work.Ids
  alias MataraWeb.CustomerMcp.Tools.GetWorkOrder

  test "an unknown Work Order is a not_found tool error" do
    scope = :viewer |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
    frame = Frame.new(%{current_scope: scope})
    params = %{work_order_id: to_string(Ids.new_work_order_id()), limit: 50}

    assert {:reply, %{isError: true, structured_content: %{code: :not_found, fields: nil}},
            ^frame} = GetWorkOrder.execute(params, frame)
  end
end
