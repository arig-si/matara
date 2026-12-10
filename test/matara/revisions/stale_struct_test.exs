defmodule Matara.Revisions.StaleStructTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions}

  setup do
    scope = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Stale"})
    revision = Revisions.get_revision!(scope, floor.default_revision_id)
    %{scope: scope, revision: revision}
  end

  test "a Revision frozen after it was read is not updated", ctx do
    Matara.Repo.update!(Ecto.Changeset.change(ctx.revision, frozen: true))

    assert {:error, changeset} =
             Revisions.update_revision(ctx.scope, ctx.revision, %{"handoff_rounds" => 9})

    assert %{frozen: ["is set: a Work Order uses this Revision"]} = errors_on(changeset)

    assert %{handoff_rounds: 5, frozen: true} =
             Revisions.get_revision!(ctx.scope, ctx.revision.id)
  end
end
