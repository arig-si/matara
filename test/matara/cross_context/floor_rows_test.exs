defmodule Matara.CrossContext.FloorRowsTest do
  use MataraWeb.ConnCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions, Repo, WorkProjections}
  alias Matara.Work
  alias Matara.Work.Views

  setup do
    owner = AcceptanceFixtures.person(:owner)
    scope = Accounts.scope_for_user(owner)
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    assert {:ok, %{token: token}} = Accounts.issue_runtime_token(owner.email)
    assert {:ok, runtime} = CrossContext.authenticate_token(token)

    %{projections: WorkProjections.start(), scope: scope, member: member, runtime: runtime}
  end

  test "lists Floors by name with the counts of the default Revision", ctx do
    beta = floor(ctx.scope, "Beta")
    alpha = floor(ctx.scope, "Alpha")
    add_station(ctx.scope, alpha.default_revision_id, "build")
    add_station(ctx.scope, alpha.default_revision_id, "review")
    submit(ctx, ctx.scope, alpha, "Freeze the first Revision")

    assert {:ok, fork} = Revisions.fork_revision(ctx.scope, alpha.default_revision_id)
    add_station(ctx.scope, fork.id, "extra")

    assert {:ok, %{data: [first, second], more?: false}} =
             CrossContext.list_floor_rows(ctx.scope, 10)

    assert [first.id, second.id] == [alpha.id, beta.id]
    assert first.name == "Alpha"
    assert first.default_revision_number == 1
    assert first.revision_count == 2
    assert first.station_count == 2
    assert second.default_revision_number == 1
    assert second.revision_count == 1
    assert second.station_count == 0
  end

  test "counts the open Work Orders, those that need the person and the last submission", ctx do
    alpha = floor(ctx.scope, "Alpha")
    beta = floor(ctx.scope, "Beta")
    add_station(ctx.scope, alpha.default_revision_id, "build")
    cancelled = submit(ctx, ctx.scope, alpha, "Cancelled delivery")
    asked = submit(ctx, ctx.member, alpha, "Delivery with an Ask")
    last = submit(ctx, ctx.scope, alpha, "Plain delivery")

    assert {:ok, _} = Work.act(ctx.scope, cancelled.root_item_id, "cancel", %{})

    assert {:ok, %{token: token}} =
             Work.mint_runner_token(ctx.runtime, asked.root_item_id, %{"run" => 1})

    assert {:ok, runner} = CrossContext.authenticate_token(token)

    assert {:ok, _} =
             Work.post_ask(runner, asked.root_item_id, %{"text" => "Which release?"})

    WorkProjections.settle(ctx.projections)

    assert {:ok, %{data: [first, second]}} = CrossContext.list_floor_rows(ctx.scope, 10)
    assert first.id == alpha.id
    assert first.open == 2
    assert first.needs_you == 1
    assert first.last_submitted_at == last.created_at
    assert second.id == beta.id
    assert {second.open, second.needs_you, second.last_submitted_at} == {0, 0, nil}
  end

  test "reads one more Floor than the limit to tell whether there are more", ctx do
    for name <- ["A", "B", "C"], do: floor(ctx.scope, name)

    assert {:ok, %{data: rows, more?: true}} = CrossContext.list_floor_rows(ctx.scope, 2)
    assert Enum.map(rows, & &1.name) == ["A", "B"]
    assert {:ok, %{data: rows, more?: false}} = CrossContext.list_floor_rows(ctx.scope, 3)
    assert Enum.map(rows, & &1.name) == ["A", "B", "C"]
  end

  test "only a person lists the Floor rows", ctx do
    assert {:error, :forbidden} = CrossContext.list_floor_rows(ctx.runtime, 10)
    assert {:error, :forbidden} = Work.floor_work_order_stats(ctx.runtime, [])
    assert {:error, :forbidden} = Matara.Floors.list_floors_by_name(ctx.runtime, 10)
    assert {:error, :forbidden} = CrossContext.get_floor(ctx.runtime, Ecto.UUID.generate())
  end

  test "gets a Floor with its default Revision number, or not found", ctx do
    floor = floor(ctx.scope, "Alpha")

    assert {:ok, found} = CrossContext.get_floor(ctx.scope, floor.id)

    assert %{id: floor.id, name: "Alpha", default_revision_number: 1} ==
             Map.take(found, [:id, :name, :default_revision_number])

    assert {:error, :not_found} = CrossContext.get_floor(ctx.scope, Ecto.UUID.generate())
    assert {:error, :not_found} = CrossContext.get_floor(ctx.scope, "not-a-floor")

    assert {:ok, _} = Matara.Floors.mark_floor_deleted(ctx.scope, floor.id)
    assert {:error, :not_found} = CrossContext.get_floor(ctx.scope, floor.id)
  end

  defp floor(scope, name) do
    assert {:ok, floor} = CrossContext.create_floor(scope, %{"name" => name})
    floor
  end

  defp add_station(scope, revision_id, name) do
    assert {:ok, %{data: [group | _]}} = Revisions.list_groups(scope, revision_id, %{})

    assert {:ok, _station} =
             Revisions.create_station(scope, revision_id, %{
               "group_id" => group.id,
               "name" => name
             })
  end

  defp submit(_ctx, scope, floor, title) do
    assert {:ok, work_order} =
             Work.submit_work_order(scope, %{
               "floor_id" => floor.id,
               "title" => title,
               "request" => "Deliver it",
               "budget_nano" => 40_000_000_000
             })

    root = Repo.get!(Views.WorkItem, work_order.root_work_item_id)
    %{root_item_id: to_string(root.id), created_at: root.created_at}
  end
end
