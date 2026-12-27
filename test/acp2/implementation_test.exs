defmodule ACP2.ImplementationTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.Implementation

  @attrs %{
    "name" => "my-agent",
    "version" => "1.0.0"
  }

  test "reads who the agent is" do
    assert %{valid?: true} = changeset = Implementation.changeset(%Implementation{}, @attrs)
    assert %Implementation{name: "my-agent", version: "1.0.0"} = apply_changes(changeset)
  end

  test "needs name and version" do
    for field <- ["name", "version"] do
      refute Implementation.changeset(%Implementation{}, Map.delete(@attrs, field)).valid?
    end
  end
end
