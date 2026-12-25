defmodule Matara.Work.PolicyTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Ids
  alias Matara.Work.Policy
  alias Matara.Work.WorkOrder.WorkItem

  setup do
    %{
      root: %WorkItem{id: Ids.new_work_item_id(), station_id: Ecto.UUID.generate()},
      member: %Scope{kind: :user, role: :member, subject_id: Ecto.UUID.generate()},
      worker: %Scope{kind: :worker, principal: %Principal{kind: "worker", id: "wi_x/1"}}
    }
  end

  describe "customer?/2" do
    test "is a member for a root Work Item", ctx do
      for role <- [:member, :admin, :owner],
          do: assert(Policy.customer?(ctx.root, %{ctx.member | role: role}))
    end

    test "is no one else on a root Work Item", ctx do
      for scope <- [%{ctx.member | role: :viewer}, ctx.worker, nil],
          do: refute(Policy.customer?(ctx.root, scope))
    end
  end
end
