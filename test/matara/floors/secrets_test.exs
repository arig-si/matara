defmodule Matara.Floors.SecretsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Floors

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Sales Floor"})
    %{owner: owner, floor: floor.id}
  end

  describe "list_secrets/3" do
    test "lists in ASCII order with exclusive validated cursors", %{owner: owner, floor: floor} do
      for name <- ["crm0", "crm-token", "crm"],
          do: {:ok, _} = Floors.set_secret(owner, floor, name, "Bearer fixture")

      assert {:ok, %{data: [%{name: "crm"}, %{name: "crm-token"}], next_after: "crm-token"}} =
               Floors.list_secrets(owner, floor, %{"limit" => "2"})

      assert {:ok, %{data: [%{name: "crm0"}], next_after: nil}} =
               Floors.list_secrets(owner, floor, %{"after" => "crm-token"})

      assert {:error, changeset} =
               Floors.list_secrets(owner, floor, %{"after" => "CRM", "limit" => "101"})

      assert %{after: _, limit: _} = errors_on(changeset)
    end
  end

  describe "set_secret/4" do
    test "with an invalid value returns an error without the value", %{owner: owner, floor: floor} do
      sentinel = "Bearer crm fixture private value"

      for value <- [
            sentinel <> "\n",
            sentinel <> "\u007f",
            " " <> sentinel,
            sentinel <> "\t",
            sentinel <> "é",
            String.duplicate("x", 8193),
            ""
          ] do
        assert {:error, changeset} = Floors.set_secret(owner, floor, "crm-token", value)
        assert %{value: [_]} = errors_on(changeset)
        refute inspect(changeset) =~ sentinel
      end

      assert {:ok, %{data: []}} = Floors.list_secrets(owner, floor, %{})
    end

    test "with an invalid name returns an error", %{owner: owner, floor: floor} do
      assert {:error, changeset} = Floors.set_secret(owner, floor, "CRM", "Bearer fixture")
      assert %{name: [_]} = errors_on(changeset)
    end
  end
end
