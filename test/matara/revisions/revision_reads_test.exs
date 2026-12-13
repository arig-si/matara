defmodule Matara.Revisions.RevisionReadsTest do
  use Matara.DataCase, async: true

  import Matara.WorkFixtures, only: [stranger_scope: 1]

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Revisions

  setup do
    scope = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Reads"})
    %{scope: scope, revision: Revisions.get_revision!(scope, floor.default_revision_id)}
  end

  test "handoff_rounds/2 is the value stored on the Revision", ctx do
    {:ok, _} = Revisions.update_revision(ctx.scope, ctx.revision, %{"handoff_rounds" => 9})

    assert Revisions.handoff_rounds(ctx.scope, ctx.revision.id) == 9
  end

  test "a Runner is refused the Revision", ctx do
    runner = stranger_scope(Matara.Work.Ids.new_work_item_id())

    error =
      assert_raise Bodyguard.NotAuthorizedError, fn ->
        Revisions.get_revision!(runner, ctx.revision.id)
      end

    assert error.reason == {:error, {:forbidden, "Only a user can read a Revision."}}
  end
end
