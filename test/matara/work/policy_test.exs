defmodule Matara.Work.PolicyTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Scope
  alias Matara.Work.Policy
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder.{Ask, WorkItem}

  @supplier_actions [:commit, :push_back, :return, :create_child, :report_spend, :read_input]
  @customer_actions [:amend, :accept, :reject, :cancel, :change_budget, :change_profile]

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

      assert {:error, {:forbidden, message}} =
               Policy.authorize(runner(ctx.root), :report_spend, ctx.child)

      assert message == "Only the supplier of Work Item #{ctx.child.id} can report spend on it."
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

      assert {:error, {:forbidden, message}} =
               Policy.authorize(runner(ctx.child), :change_budget, ctx.child)

      assert message ==
               "Only the customer of Work Item #{ctx.child.id} can change the budget of it."
    end
  end

  describe "authorize_budget_change/2" do
    test "lets a runner only add budget", ctx do
      assert :ok == Policy.authorize_budget_change(runner(ctx.root), 1)

      for delta <- [0, -1] do
        assert {:error, {:rule, "A Station can only add budget to a child item."}} ==
                 Policy.authorize_budget_change(runner(ctx.root), delta)
      end
    end

    test "lets a person add or take away budget", ctx do
      for delta <- [1, -1], do: assert(:ok == Policy.authorize_budget_change(ctx.member, delta))
    end
  end

  describe "user_id/1" do
    test "is the person's id, and nil for anyone else", ctx do
      assert Policy.user_id(ctx.member) == ctx.member.subject_id
      assert Policy.user_id(runner(ctx.root)) == nil
      assert Policy.user_id(%Scope{kind: :runtime}) == nil
    end
  end

  describe "ask_to/2" do
    test "lets the supplier ask its customer", ctx do
      for item <- [ctx.root, ctx.child],
          do: assert({:ok, :customer} == Policy.ask_to(runner(item), item))
    end

    test "lets the runner of the parent ask the supplier of a child", ctx do
      assert {:ok, :supplier} == Policy.ask_to(runner(ctx.root), ctx.child)
    end

    test "refuses everyone else", ctx do
      for {scope, item} <- [
            {ctx.member, ctx.root},
            {%{ctx.member | role: :owner}, ctx.root},
            {ctx.member, ctx.child},
            {runner(ctx.root, Ecto.UUID.generate()), ctx.child},
            {runner(ctx.child), ctx.root},
            {%Scope{kind: :runtime}, ctx.root},
            {nil, ctx.child}
          ] do
        assert {:error, {:forbidden, message}} = Policy.ask_to(scope, item)

        assert message ==
                 "Only the supplier of Work Item #{item.id} or the runner of its parent can ask about it."
      end
    end
  end

  describe "authorize/3 to answer an Ask" do
    setup ctx do
      %{
        to_station: %Ask{
          id: Ids.new_ask_id(),
          asked_to_kind: :station,
          asked_to_id: ctx.child.station_id,
          asked_to_work_item_id: ctx.child.id
        },
        to_user: %Ask{
          id: Ids.new_ask_id(),
          asked_to_kind: :user,
          asked_to_id: ctx.member.subject_id
        }
      }
    end

    test "lets the runner of the Work Item on the Station it is addressed to answer", ctx do
      assert :ok == Policy.authorize(runner(ctx.child), :answer, ctx.to_station)

      for scope <- [
            runner(ctx.child, Ecto.UUID.generate()),
            runner(ctx.root, ctx.child.station_id),
            %{ctx.member | role: :owner}
          ] do
        assert {:error, {:forbidden, message}} = Policy.authorize(scope, :answer, ctx.to_station)
        assert message == "Ask #{ctx.to_station.id} is not addressed to you."
      end
    end

    test "lets the person it is addressed to, or an owner, answer", ctx do
      owner = %Scope{kind: :person, role: :owner, subject_id: Ecto.UUID.generate()}

      for scope <- [ctx.member, owner],
          do: assert(:ok == Policy.authorize(scope, :answer, ctx.to_user))

      for scope <- [
            %{ctx.member | subject_id: Ecto.UUID.generate()},
            runner(ctx.root),
            %Scope{kind: :runtime},
            nil
          ] do
        assert {:error, {:forbidden, _}} = Policy.authorize(scope, :answer, ctx.to_user)
      end
    end
  end
end
