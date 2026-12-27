defmodule ACP2.ErrorTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.Error

  @attrs %{
    "code" => -32_603,
    "message" => "Model unavailable",
    "data" => %{"retryAfter" => 5}
  }

  test "reads an error with its data" do
    assert %{valid?: true} = changeset = Error.changeset(%Error{}, @attrs)

    assert %Error{code: -32_603, message: "Model unavailable", data: %{"retryAfter" => 5}} =
             apply_changes(changeset)
  end

  test "needs code and message" do
    for field <- ["code", "message"] do
      refute Error.changeset(%Error{}, Map.delete(@attrs, field)).valid?
    end
  end
end
