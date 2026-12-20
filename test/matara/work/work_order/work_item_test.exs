defmodule Matara.Work.WorkOrder.WorkItemTest do
  use ExUnit.Case, async: true

  alias Matara.Ids
  alias Matara.Work.WorkOrder.WorkItem

  defp item(state), do: %WorkItem{id: Ids.new_work_item_id(), state: state}

  describe "check/2" do
    test "refuses to commit outside handoff" do
      assert {:error, {:rule, _}} = WorkItem.check(item(:in_work), :commit)
    end

    test "refuses to commit or push back while a push back waits for the customer's reply" do
      for action <- [:commit, :push_back] do
        assert {:error, {:rule, _}} = WorkItem.check(item(:pushed_back), action)
      end
    end

    test "refuses to amend in handoff, in review and once accepted" do
      for state <- [:in_handoff, :in_review, :accepted] do
        assert {:error, {:rule, _}} = WorkItem.check(item(state), :amend)
      end
    end

    test "refuses to return unless the Work Item is in work" do
      assert {:error, {:rule, _}} = WorkItem.check(item(:in_handoff), :return)
    end

    test "refuses to accept or reject unless the Work Item is in review" do
      for action <- [:accept, :reject] do
        assert {:error, {:rule, _}} = WorkItem.check(item(:in_work), action)
      end

      assert :ok = WorkItem.check(item(:in_review), :accept)
    end
  end
end
