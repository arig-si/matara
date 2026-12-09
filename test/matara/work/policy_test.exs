defmodule Matara.Work.PolicyTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Scope
  alias Matara.Work.Policy
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder.WorkItem

  @supplier_actions [:read_input, :report_heartbeat, :append_transcript, :create_repository]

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
        assert {:error, {:forbidden, message}} = Policy.authorize(scope, :read_input, ctx.root)

        assert message ==
                 "Only the supplier of Work Item #{ctx.root.id} can read the input Files of it."
      end

      assert {:error, {:forbidden, message}} =
               Policy.authorize(runner(ctx.root), :append_transcript, ctx.child)

      assert message ==
               "Only the supplier of Work Item #{ctx.child.id} can append to the transcript of it."
    end
  end
end
