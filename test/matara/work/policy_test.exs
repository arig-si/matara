defmodule Matara.Work.PolicyTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Scope
  alias Matara.Work.Policy
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder.WorkItem

  @supplier_actions [:commit, :push_back, :return, :create_child]
  @customer_actions [:amend, :accept, :reject, :cancel]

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
      member: %Scope{kind: :person, role: :member, subject_id: Ecto.UUID.generate()}
    }
  end

  defp runner(item, station_id \\ nil),
    do: %Scope{
      kind: :runner,
      subject_id: to_string(item.id),
      station_id: station_id || item.station_id
    }

  describe "authorize/2" do
    test "lets a member submit a Work Order", ctx do
      for role <- [:member, :admin, :owner],
          do: assert(:ok == Policy.authorize(%{ctx.member | role: role}, :submit_work_order))
    end

    test "refuses everyone else a Work Order", ctx do
      for scope <- [%{ctx.member | role: :viewer}, runner(ctx.root), %Scope{kind: :runtime}, nil],
          do: assert({:error, :forbidden} == Policy.authorize(scope, :submit_work_order))
    end
  end

  describe "authorize/3 for the supplier's actions" do
    test "lets the runner of the Work Item on its Station act", ctx do
      for item <- [ctx.root, ctx.child], action <- @supplier_actions do
        assert :ok == Policy.authorize(runner(item), action, item)
      end
    end

    test "refuses everyone else", ctx do
      others = [
        ctx.member,
        %Scope{kind: :person, role: :owner, subject_id: Ecto.UUID.generate()},
        runner(ctx.root, Ecto.UUID.generate()),
        runner(ctx.child),
        %Scope{kind: :runtime},
        nil
      ]

      for scope <- others do
        assert {:error, {:forbidden, message}} = Policy.authorize(scope, :commit, ctx.root)
        assert message == "Only the supplier of Work Item #{ctx.root.id} can commit it."
      end

      assert {:error, {:forbidden, message}} =
               Policy.authorize(runner(ctx.root), :create_child, ctx.child)

      assert message ==
               "Only the supplier of Work Item #{ctx.child.id} can create a child Work Item under it."
    end
  end

  describe "authorize/3 for the customer's actions" do
    test "lets a member act on a root Work Item", ctx do
      for role <- [:member, :admin, :owner], action <- @customer_actions do
        assert :ok == Policy.authorize(%{ctx.member | role: role}, action, ctx.root)
      end
    end

    test "lets the runner of the parent on the customer Station act on a child", ctx do
      for action <- @customer_actions do
        assert :ok == Policy.authorize(runner(ctx.root), action, ctx.child)
      end
    end

    test "refuses everyone else on a root Work Item", ctx do
      for scope <- [%{ctx.member | role: :viewer}, runner(ctx.root), %Scope{kind: :runtime}, nil] do
        assert {:error, {:forbidden, message}} = Policy.authorize(scope, :amend, ctx.root)
        assert message == "Only the customer of Work Item #{ctx.root.id} can amend it."
      end
    end

    test "refuses everyone else on a child", ctx do
      others = [
        ctx.member,
        runner(ctx.child),
        runner(ctx.root, ctx.child.station_id),
        %Scope{kind: :runtime},
        nil
      ]

      for scope <- others do
        assert {:error, {:forbidden, message}} = Policy.authorize(scope, :cancel, ctx.child)
        assert message == "Only the customer of Work Item #{ctx.child.id} can cancel it."
      end
    end
  end

  describe "user_id/1" do
    test "is the person's id, and nil for anyone else", ctx do
      assert Policy.user_id(ctx.member) == ctx.member.subject_id
      assert Policy.user_id(runner(ctx.root)) == nil
      assert Policy.user_id(%Scope{kind: :runtime}) == nil
    end
  end
end
