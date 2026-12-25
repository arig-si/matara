defmodule Matara.Revisions.UseCases.StationGroupsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Ids
  alias Matara.Revisions

  describe "get_group!/2" do
    test "refuses a Worker" do
      scope = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
      {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Groups"})
      {:ok, %{data: [group]}} = Revisions.list_groups(scope, floor.default_revision_id, %{})
      worker = stranger_scope(Ids.new_work_item_id())

      error =
        assert_raise Bodyguard.NotAuthorizedError, fn ->
          Revisions.get_group!(worker, group.id)
        end

      assert error.reason == {:error, {:forbidden, "Only a user can read a Station Group."}}
    end
  end
end
