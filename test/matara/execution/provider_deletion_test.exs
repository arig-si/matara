defmodule Matara.Execution.ProviderDeletionTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures
  import Matara.WorkbenchProvidersFixtures

  alias Matara.Access.Scope
  alias Matara.WorkbenchProviders

  @owner %Scope{kind: :user, role: :owner}

  setup do
    setup_execution()
  end

  test "deleting a provider keeps the record of its Workbenches", ctx do
    wb = record_workbench(session(ctx.provider), ctx.provider)

    {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

    assert [%{id: id}] = workbenches()
    assert to_string(id) == wb
  end

  test "a session whose recorded provider was deleted is placed again", ctx do
    other = workbench_provider_fixture(@owner, %{name: "other"})
    id = session([ctx.provider, other])
    gone = record_workbench(id, ctx.provider)
    {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, other, %{"name" => "t"})

    WorkbenchProviders.subscribe_to_workbench_provider(other.id)
    start_agent(%{ctx | provider: other, token: token}, [])
    send(ctx.options.dispatcher, :tick)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => created}}, 1_000
    assert created != gone
  end
end
