defmodule Matara.Execution.ProviderDeletionTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures
  import Matara.WorkbenchProvidersFixtures

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Workbenches
  alias Matara.Ids
  alias Matara.WorkbenchProviders

  @owner %Scope{kind: :user, role: :owner}

  setup do
    setup_execution(wakeups?: false)
  end

  defp record(ctx, id) do
    wb = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    wb
  end

  test "deleting a provider keeps the record of its Workbenches", ctx do
    wb = record(ctx, work_item(ctx.provider))

    {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

    assert {:ok, [%{id: ^wb}]} = Execution.list_workbenches(@owner)
  end

  test "a Work Item whose recorded provider was deleted is placed again", ctx do
    other = workbench_provider_fixture(@owner, %{name: "other"})
    id = work_item([ctx.provider, other])
    gone = record(ctx, id)
    {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, other, %{"name" => "t"})

    WorkbenchProviders.subscribe_to_workbench_provider(other.id)
    start_agent(%{ctx | provider: other, token: token}, [])
    Dispatcher.resync(ctx.options)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => created}}, 1_000
    assert created != to_string(gone)
  end
end
