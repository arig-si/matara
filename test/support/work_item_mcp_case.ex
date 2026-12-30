defmodule MataraWeb.WorkItemMcpCase do
  @moduledoc false

  use ExUnit.CaseTemplate

  import Matara.FloorsFixtures, only: [unique_floor_name: 1]

  alias Anubis.Server.Frame
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Execution.Workbenches
  alias Matara.Extensions
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.WorkFixtures

  using opts do
    quote do
      use Matara.DataCase, unquote(opts)

      import MataraWeb.WorkItemMcpCase
    end
  end

  @id_pattern "[0-7][0-9a-hjkmnp-tv-z]{25}"

  def id_pattern(prefix), do: Regex.compile!("^#{prefix}_#{@id_pattern}$")

  def with_extension_api_and_workbench(_context) do
    Extensions.subscribe_to_faults()
    start_supervised!({MataraWeb.ExtensionAPI.Endpoint, callers: [self()]})
    assert_receive {:extension_faults, []}, 2_000

    ctx = supplier_fixture()
    workbench_id = Ids.new_workbench_id()

    {:ok, _workbench} =
      Workbenches.insert(
        id: workbench_id,
        work_item_id: ctx.item_id,
        provider_id: Ids.new_workbench_provider_id(),
        offer: "general",
        state: :ready
      )

    Map.put(ctx, :workbench_id, to_string(workbench_id))
  end

  @doc "A Work Item in work, supplied by `lead`, whose Floor also has the Station `build`."
  def supplier_fixture do
    owner = :owner |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
    member = :member |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => unique_floor_name("Station")})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})

    for name <- ~w(lead build) do
      {:ok, _} = ByID.create_station(owner, revision, %{"group_id" => group.id, "name" => name})
    end

    {:ok, work_order, _version} =
      WorkFixtures.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery.",
        "budget_nano" => 1_000_000_000
      })

    item_id = to_string(work_order.root_work_item_id)
    {:ok, _} = WorkFixtures.act(WorkFixtures.worker_scope(item_id), item_id, "commit", ready())

    %{
      customer: member,
      order_id: to_string(work_order.id),
      item_id: item_id,
      supplier: worker(item_id)
    }
  end

  def child_fixture(%{item_id: item_id}, budget_nano \\ 100_000_000) do
    {:ok, child} =
      WorkFixtures.create_child(WorkFixtures.worker_scope(item_id), item_id, %{
        "supplier" => "build",
        "title" => "Build",
        "request" => "Build the delivery.",
        "acceptance" => "It builds.",
        "budget_nano" => budget_nano
      })

    to_string(child.id)
  end

  def returned_child_fixture(ctx) do
    child_id = child_fixture(ctx)
    builder = WorkFixtures.worker_scope(child_id)
    {:ok, _} = WorkFixtures.act(builder, child_id, "commit", ready())
    {:ok, _} = WorkFixtures.act(builder, child_id, "return", %{"result" => "Built."})
    child_id
  end

  defdelegate worker(item_id), to: WorkFixtures, as: :worker_scope

  def call_tool(tool, scope, args) do
    assert {:ok, params} = tool.mcp_schema(args)
    assert {:reply, response, _frame} = tool.execute(params, Frame.new(%{current_scope: scope}))
    payload = payload(response)
    if response.isError, do: {:error, payload}, else: {:ok, payload}
  end

  defp payload(%{structured_content: nil, content: [%{"type" => "text", "text" => text}]}),
    do: text

  defp payload(%{structured_content: content}), do: content |> JSON.encode!() |> JSON.decode!()

  defp ready, do: %{"understanding" => "Ready"}
end
