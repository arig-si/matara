defmodule ACP2.UsageUpdateTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.Cost
  alias ACP2.UsageUpdate

  test "reads the cost, if any" do
    cost = %{"amount" => 0.045, "currency" => "USD"}

    assert %UsageUpdate{cost: %Cost{amount: 0.045}} =
             %UsageUpdate{} |> UsageUpdate.changeset(%{"cost" => cost}) |> apply_changes()

    assert %UsageUpdate{cost: nil} =
             %UsageUpdate{} |> UsageUpdate.changeset(%{"used" => 53_000}) |> apply_changes()

    refute UsageUpdate.changeset(%UsageUpdate{}, %{"cost" => "free"}).valid?
  end
end
