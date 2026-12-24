defmodule Matara.Work.WorkOrder.WorkPartTest do
  use ExUnit.Case, async: true

  alias Matara.Work.WorkOrder.WorkPart

  defp part(key, depends_on), do: %WorkPart{key: key, title: key, depends_on: depends_on}

  describe "check_dependencies/1" do
    test "allows parts that depend on earlier, later and several parts" do
      assert :ok =
               WorkPart.check_dependencies([
                 part("release", ["build", "docs"]),
                 part("build", ["core"]),
                 part("docs", ["core"]),
                 part("core", [])
               ])
    end

    test "refuses a key the Work Item does not have" do
      assert WorkPart.check_dependencies([part("build", ["core"])]) ==
               {:error,
                {:rule,
                 "Work Part build cannot depend on core: your Work Item has no Work Part with that key."}}

      assert {:error, {:rule, _}} = WorkPart.check_dependencies([part("build", [nil])])
    end

    test "refuses a loop and names only the parts in it" do
      for {parts, loop} <- [
            {[part("core", ["core"])], "core -> core"},
            {[part("core", ["build"]), part("build", ["core"])], "core -> build -> core"},
            {[
               part("release", ["build"]),
               part("build", ["docs"]),
               part("docs", ["idea", "build"]),
               part("idea", [])
             ], "build -> docs -> build"}
          ] do
        assert WorkPart.check_dependencies(parts) ==
                 {:error, {:rule, "Work Parts cannot depend on each other in a loop: #{loop}."}}
      end
    end
  end

  describe "check_closed/1" do
    test "allows parts that are all done or cancelled, and no parts" do
      assert :ok = WorkPart.check_closed([])
      assert :ok = WorkPart.check_closed(for state <- [:done, :cancelled], do: in_state(state))
    end

    test "names the parts that are planned or started" do
      assert WorkPart.check_closed([in_state(:planned), in_state(:done), in_state(:started)]) ==
               {:error,
                {:rule,
                 "Work Parts planned and started are not done or cancelled. Update them with upsert_work_parts, then call return_result again."}}

      assert WorkPart.check_closed([in_state(:started)]) ==
               {:error,
                {:rule,
                 "Work Part started is not done or cancelled. Update it with upsert_work_parts, then call return_result again."}}
    end
  end

  defp in_state(state), do: %{part(to_string(state), []) | state: state}
end
