defmodule Matara.Runtime.RunnerPrincipalTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Principal
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Work.Ids

  test "reads back the principal it writes" do
    runner = %RunnerPrincipal{item_id: Ids.new_work_item_id(), run_id: 3}
    assert RunnerPrincipal.from_principal(RunnerPrincipal.to_principal(runner)) == {:ok, runner}
  end

  test "reads a principal with no run, from before runs were bound to a launch" do
    item_id = Ids.new_work_item_id()

    assert {:ok, %RunnerPrincipal{item_id: ^item_id, run_id: nil}} =
             RunnerPrincipal.from_principal(%Principal{kind: "runner", id: "#{item_id}"})
  end

  test "says what is wrong with a principal it cannot read" do
    item_id = Ids.new_work_item_id()

    for {principal, reason} <- [
          {%Principal{kind: "user", id: "#{item_id}/1"}, :not_runner_principal},
          {%Principal{kind: "runner", id: "nope/1"}, :invalid_work_item_id},
          {%Principal{kind: "runner", id: "#{item_id}/x"}, :invalid_run_id}
        ] do
      assert RunnerPrincipal.from_principal(principal) == {:error, reason}
    end
  end
end
