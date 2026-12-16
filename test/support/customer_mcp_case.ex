defmodule MataraWeb.CustomerMcpCase do
  @moduledoc false

  use ExUnit.CaseTemplate

  alias Anubis.Server.Frame
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts

  using opts do
    quote do
      use Matara.DataCase, unquote(opts)

      import MataraWeb.CustomerMcpCase
    end
  end

  def user(role), do: role |> AcceptanceFixtures.user() |> Accounts.scope_for_user()

  def call_tool(tool, scope, args) do
    assert {:ok, params} = tool.mcp_schema(args)
    assert {:reply, response, _frame} = tool.execute(params, Frame.new(%{current_scope: scope}))
    payload = response.structured_content |> JSON.encode!() |> JSON.decode!()
    if response.isError, do: {:error, payload}, else: {:ok, payload}
  end
end
