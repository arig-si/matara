defmodule Matara.Work.ProfileTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Views

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Profiles"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead",
        "profiles" => [profile("default", true), profile("large", false)]
      })

    {:ok, work_order} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = work_order.root_work_item_id

    %{
      member: member,
      root: root,
      supplier: %Scope{kind: :runner, subject_id: to_string(root), station_id: station.id}
    }
  end

  defp profile(name, recommended?) do
    %{
      "name" => name,
      "harness" => "codex",
      "model" => "example",
      "when" => "When #{name}",
      "recommended" => recommended?
    }
  end

  test "the customer changes the profile of a Work Item to an available one", ctx do
    assert %{profile: "default"} = Repo.get!(Views.WorkItem, ctx.root)

    assert {:ok, work_order} =
             Work.change_profile(ctx.member, to_string(ctx.root), %{"profile" => "large"})

    assert work_order.work_items[ctx.root].profile == "large"
    assert %{profile: "large"} = Repo.get!(Views.WorkItem, ctx.root)
  end

  test "refuses a profile the Station does not have, and anyone but the customer", ctx do
    assert {:error, {:rule, "profile must name an available Profile" <> _}} =
             Work.change_profile(ctx.member, ctx.root, %{"profile" => "missing"})

    assert {:error, changeset} = Work.change_profile(ctx.member, ctx.root, %{})
    assert %{profile: ["can't be blank"]} = errors_on(changeset)

    assert {:error, {:forbidden, _}} =
             Work.change_profile(ctx.supplier, ctx.root, %{"profile" => "large"})

    assert %{profile: "default"} = Repo.get!(Views.WorkItem, ctx.root)
  end
end
