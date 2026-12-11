defmodule Matara.Work.UseCases.WorkItemsTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Work.Ids
  alias Matara.Work.Policy
  alias Matara.Work.UseCases.WorkItems
  alias Matara.Work.WorkOrder.WorkItem

  setup do
    %{
      root: %WorkItem{id: Ids.new_work_item_id(), station_id: Ecto.UUID.generate()},
      member: %Scope{kind: :user, role: :member, subject_id: Ecto.UUID.generate()},
      runner: %Scope{kind: :runner, principal: %Principal{kind: "runner", id: "wi_x/1"}}
    }
  end

  describe "customer?/2" do
    test "is a member for a root Work Item", ctx do
      for role <- [:member, :admin, :owner],
          do: assert(Policy.customer?(ctx.root, %{ctx.member | role: role}))
    end

    test "is no one else on a root Work Item", ctx do
      for scope <- [%{ctx.member | role: :viewer}, ctx.runner, %Scope{kind: :runtime}, nil],
          do: refute(Policy.customer?(ctx.root, scope))
    end
  end

  describe "user_id/1" do
    test "is the user's id, and nil for anyone else", ctx do
      assert WorkItems.user_id(ctx.member) == ctx.member.subject_id
      assert WorkItems.user_id(ctx.runner) == nil
      assert WorkItems.user_id(%Scope{kind: :runtime}) == nil
    end
  end
end
