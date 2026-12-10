defmodule Matara.Work.UseCases.WorkItemsTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Scope
  alias Matara.Work.Ids
  alias Matara.Work.Policy
  alias Matara.Work.UseCases.WorkItems
  alias Matara.Work.WorkOrder.WorkItem

  setup do
    root = %WorkItem{id: Ids.new_work_item_id(), station_id: Ecto.UUID.generate()}

    child = %WorkItem{
      id: Ids.new_work_item_id(),
      parent_id: root.id,
      station_id: Ecto.UUID.generate(),
      customer_station_id: root.station_id
    }

    %{
      root: root,
      child: child,
      member: %Scope{kind: :user, role: :member, subject_id: Ecto.UUID.generate()}
    }
  end

  defp runner(item, station_id \\ nil),
    do: %Scope{
      kind: :runner,
      subject_id: to_string(item.id),
      station_id: station_id || item.station_id
    }

  describe "supplier?/2" do
    test "is the runner of the Work Item on its Station", ctx do
      for item <- [ctx.root, ctx.child], do: assert(Policy.supplier?(item, runner(item)))
    end

    test "is no one else", ctx do
      for scope <- [
            ctx.member,
            %Scope{kind: :user, role: :owner, subject_id: Ecto.UUID.generate()},
            runner(ctx.root, Ecto.UUID.generate()),
            runner(ctx.child),
            %Scope{kind: :runtime},
            nil
          ] do
        refute Policy.supplier?(ctx.root, scope)
      end

      refute Policy.supplier?(ctx.child, runner(ctx.root))
    end
  end

  describe "customer?/2" do
    test "is a member for a root Work Item", ctx do
      for role <- [:member, :admin, :owner],
          do: assert(Policy.customer?(ctx.root, %{ctx.member | role: role}))
    end

    test "is the runner of the parent on the customer Station for a child", ctx do
      assert Policy.customer?(ctx.child, runner(ctx.root))
    end

    test "is no one else on a root Work Item", ctx do
      for scope <- [%{ctx.member | role: :viewer}, runner(ctx.root), %Scope{kind: :runtime}, nil],
          do: refute(Policy.customer?(ctx.root, scope))
    end

    test "is no one else on a child", ctx do
      for scope <- [
            ctx.member,
            runner(ctx.child),
            runner(ctx.root, ctx.child.station_id),
            %Scope{kind: :runtime},
            nil
          ] do
        refute Policy.customer?(ctx.child, scope)
      end
    end
  end

  describe "user_id/1" do
    test "is the user's id, and nil for anyone else", ctx do
      assert WorkItems.user_id(ctx.member) == ctx.member.subject_id
      assert WorkItems.user_id(runner(ctx.root)) == nil
      assert WorkItems.user_id(%Scope{kind: :runtime}) == nil
    end
  end
end
