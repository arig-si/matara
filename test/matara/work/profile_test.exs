defmodule Matara.Work.ProfileTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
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

    {:ok, _station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead",
        "profiles" => [profile("default", true), profile("large", false)]
      })

    {:ok, work_order, _version} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = work_order.root_work_item_id

    %{member: member, root: root, floor_id: floor.id}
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

  test "a Work Item gets the recommended Profile when none is named", ctx do
    assert %{profile: "default"} = Repo.get!(Views.WorkItem, ctx.root)
  end

  test "a Work Item gets the Profile named when it is created, and keeps it", ctx do
    assert {:ok, work_order, _version} = submit(ctx, %{"profile" => "large"})
    assert %{profile: "large"} = Repo.get!(Views.WorkItem, work_order.root_work_item_id)
  end

  test "refuses a Profile the Station does not have", ctx do
    assert {:error, {:rule, "profile must name an available Profile" <> _}} =
             submit(ctx, %{"profile" => "missing"})
  end

  defp submit(ctx, attrs) do
    Work.submit_work_order(
      ctx.member,
      Map.merge(
        %{
          "floor_id" => ctx.floor_id,
          "title" => "Delivery",
          "request" => "Prepare the delivery",
          "budget_nano" => 100
        },
        attrs
      )
    )
  end
end
