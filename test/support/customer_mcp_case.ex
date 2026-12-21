defmodule MataraWeb.CustomerMcpCase do
  @moduledoc false

  use ExUnit.CaseTemplate

  alias Anubis.Server.Frame
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.WorkFixtures

  using opts do
    quote do
      use Matara.DataCase, unquote(opts)

      import MataraWeb.CustomerMcpCase
    end
  end

  def user(role), do: role |> AcceptanceFixtures.user() |> Accounts.scope_for_user()

  def return_for_review(%{root_item_id: root_item_id}) do
    worker = WorkFixtures.worker_scope(root_item_id)
    {:ok, _} = WorkFixtures.act(worker, root_item_id, "commit", %{"understanding" => "Ready"})

    {:ok, _} =
      WorkFixtures.act(worker, root_item_id, "return", %{"result" => "Ready for review."})

    :ok
  end

  def assert_amount_result(response, :invalid_params) do
    assert %{body: %{"id" => "amount", "error" => %{"code" => -32_602, "data" => data}}} =
             response

    assert %{"message" => message} = data

    assert message =~ "delta_nano"
  end

  def assert_amount_result(response, :not_found) do
    assert %{
             status: 200,
             body: %{
               "id" => "amount",
               "result" => %{"isError" => true, "structuredContent" => %{"code" => "not_found"}}
             }
           } = response
  end

  def call_tool(tool, scope, args) do
    assert {:ok, params} = tool.mcp_schema(args)
    assert {:reply, response, _frame} = tool.execute(params, Frame.new(%{current_scope: scope}))
    payload = response.structured_content |> JSON.encode!() |> JSON.decode!()
    if response.isError, do: {:error, payload}, else: {:ok, payload}
  end
end
