defmodule Matara.Work.WorkOrder.WorkItemTest do
  use ExUnit.Case, async: true

  alias Matara.Ids
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.WorkOrder.WorkItem

  @input String.duplicate("a", 64)
  @returned String.duplicate("b", 64)
  @other String.duplicate("c", 64)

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

    test "creates a child only in handoff, push back or work" do
      for state <- [:in_handoff, :pushed_back, :in_work] do
        assert :ok = WorkItem.check(item(state), :create_child)
      end

      for state <- [:paused, :in_review, :accepted, :cancelled] do
        assert {:error, {:rule, _}} = WorkItem.check(item(state), :create_child)
      end
    end

    test "refuses to cancel a Work Item that is final" do
      for state <- [:accepted, :cancelled] do
        assert {:error, {:rule, _}} = WorkItem.check(item(state), :cancel)
      end
    end

    test "refuses to change the budget of a Work Item that is final" do
      for state <- [:accepted, :cancelled] do
        assert {:error, {:rule, _}} = WorkItem.check(item(state), :change_budget)
      end
    end

    test "lets a paused Work Item be cancelled" do
      assert :ok = WorkItem.check(item(:paused), :cancel)
    end

    test "lets a paused Work Item be amended" do
      assert :ok = WorkItem.check(item(:paused), :amend)
    end

    test "lets a paused Work Item have its budget changed" do
      assert :ok = WorkItem.check(item(:paused), :change_budget)
    end

    test "lets a paused Work Item have its supplier asked" do
      assert :ok = WorkItem.check(item(:paused), {:ask, :supplier})
    end

    test "asks the customer only while the Work Item is open and not paused" do
      for state <- [:in_handoff, :pushed_back, :in_work, :in_review] do
        assert :ok = WorkItem.check(item(state), {:ask, :customer})
      end

      for state <- [:paused, :accepted, :cancelled] do
        assert {:error, {:rule, _}} = WorkItem.check(item(state), {:ask, :customer})
      end
    end

    test "asks the supplier while the Work Item is open, paused included" do
      for state <- [:in_handoff, :pushed_back, :in_work, :paused, :in_review] do
        assert :ok = WorkItem.check(item(state), {:ask, :supplier})
      end

      for state <- [:accepted, :cancelled] do
        assert {:error, {:rule, _}} = WorkItem.check(item(state), {:ask, :supplier})
      end
    end
  end

  describe "check_attachments/2" do
    test "takes only Files the Work Item can read" do
      item = %WorkItem{id: Ids.new_work_item_id(), file_sha256s: [@input]}
      url = %Attachment{label: "Map", url: "https://example.com/map"}

      assert {:error, {:rule, _}} =
               WorkItem.check_attachments(item, [
                 url,
                 %Attachment{label: "X", file_sha256: @other}
               ])

      assert :ok =
               WorkItem.check_attachments(item, [
                 url,
                 %Attachment{label: "A", file_sha256: @input}
               ])
    end
  end

  describe "budget_change/2" do
    test "pauses a Work Item in work whose spend reaches its budget" do
      item = %WorkItem{state: :in_work, budget_nano: 20}

      assert WorkItem.budget_change(%{item | spent_nano: 19}, false) == nil
      assert WorkItem.budget_change(%{item | spent_nano: 20}, false) == :paused
      assert WorkItem.budget_change(%{item | state: :paused, spent_nano: 21}, false) == nil
    end

    test "pauses no Work Item outside work" do
      for state <- [:in_handoff, :pushed_back, :in_review, :accepted, :cancelled] do
        item = %WorkItem{state: state, budget_nano: 40, spent_nano: 50}
        assert WorkItem.budget_change(item, false) == nil
      end
    end

    test "resumes a paused Work Item only when its budget is raised above its spend" do
      item = %WorkItem{state: :paused, spent_nano: 40}

      assert WorkItem.budget_change(%{item | budget_nano: 39}, true) == nil
      assert WorkItem.budget_change(%{item | budget_nano: 40}, true) == nil
      assert WorkItem.budget_change(%{item | budget_nano: 41}, true) == :resumed
    end
  end

  describe "apply_event/2" do
    test "keeps input Files separate from the current attempt's returned Files" do
      item = %WorkItem{id: Ids.new_work_item_id(), file_sha256s: [@input]}

      returned = %WorkItemReturned{
        work_item_id: item.id,
        attempt: 1,
        state: :in_review,
        attachments: [%Attachment{label: "Photo", file_sha256: @returned}],
        bundles: [%Attachment{label: "Repository", file_sha256: @other}]
      }

      first_return = WorkItem.apply_event(item, returned)

      assert %WorkItem{
               file_sha256s: [@input],
               returned_file_sha256s: [@returned],
               returned_attempt: 1
             } = first_return

      assert WorkItem.current_return?(first_return)

      rejected =
        WorkItem.apply_event(first_return, %WorkItemRejected{
          work_item_id: item.id,
          attempt: 1,
          state: :in_work
        })

      assert %WorkItem{attempt: 2, file_sha256s: [@input]} = rejected
      refute WorkItem.current_return?(rejected)

      second_return =
        WorkItem.apply_event(rejected, %{returned | attempt: 2, attachments: [], bundles: []})

      assert %WorkItem{
               file_sha256s: [@input],
               returned_file_sha256s: [],
               returned_attempt: 2
             } = second_return

      assert WorkItem.current_return?(second_return)
    end
  end
end
