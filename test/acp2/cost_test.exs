defmodule ACP2.CostTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.Cost

  @attrs %{
    "amount" => 1,
    "currency" => "USD"
  }

  test "reads the amount as a float" do
    assert %{valid?: true} = changeset = Cost.changeset(%Cost{}, @attrs)
    assert %Cost{amount: 1.0, currency: "USD"} = apply_changes(changeset)
  end

  test "needs amount and currency" do
    for field <- ["amount", "currency"] do
      refute Cost.changeset(%Cost{}, Map.delete(@attrs, field)).valid?
    end
  end
end
