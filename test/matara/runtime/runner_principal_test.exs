defmodule Matara.Runtime.RunnerPrincipalTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Principal
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Work.Ids

  test "reads back the principal it writes" do
    runner = %RunnerPrincipal{item_id: Ids.new_work_item_id()}
    assert RunnerPrincipal.from_principal(RunnerPrincipal.to_principal(runner)) == {:ok, runner}
  end

  test "says what is wrong with a principal it cannot read" do
    item_id = Ids.new_work_item_id()

    for {principal, reason} <- [
          {%Principal{kind: "user", id: "#{item_id}"}, :not_runner_principal},
          {%Principal{kind: "runner", id: "nope"}, :invalid_work_item_id},
          {%Principal{kind: "runner", id: "#{item_id}/1"}, :invalid_work_item_id}
        ] do
      assert RunnerPrincipal.from_principal(principal) == {:error, reason}
    end
  end
end
