defmodule Matara.Runtime.RunnerTokensTest do
  use Matara.DataCase, async: true

  import Ecto.Query

  alias Matara.AcceptanceFixtures
  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Ids
  alias Matara.Work.Views.WorkItem

  @runtime %Scope{kind: :runtime}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    admin = Accounts.scope_for_user(AcceptanceFixtures.user(:admin))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Tokens"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, work_order} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(work_order.root_work_item_id)

    %{
      owner: owner,
      admin: admin,
      member: member,
      work_order: work_order,
      root: root,
      station_id: Repo.get!(WorkItem, root).station_id
    }
  end

  defp mint_token(ctx, run \\ 1) do
    {:ok, %{id: id, token: raw}} =
      Runtime.mint_runner_token(@runtime, ctx.root, %{"run" => run})

    {:ok, token} = Tokens.fetch_by_raw(raw)
    assert token.id == id
    token
  end

  defp unknown_item_principal, do: %Principal{kind: "runner", id: "#{Ids.new_work_item_id()}/1"}

  defp cancel(ctx) do
    {:ok, _} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
  end

  defp accept(ctx) do
    supplier = worker_scope(ctx.root, ctx.station_id)
    {:ok, _} = Work.commit_work_item(supplier, ctx.root, %{"understanding" => "I will"})
    {:ok, _} = Work.return_work_item(supplier, ctx.root, %{"result" => "Delivered"})
    {:ok, _} = Work.accept_work_item(ctx.member, ctx.root, %{})
  end

  defp ended_ago(ctx, seconds) do
    ended_at = DateTime.shift(DateTime.utc_now(), second: -seconds)

    {1, _} =
      Repo.update_all(from(item in WorkItem, where: item.id == ^ctx.root),
        set: [ended_at: ended_at]
      )
  end

  defp version(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))
    length(recorded)
  end

  describe "mint_runner_token/3" do
    test "mints a token for the Work Item and the Run, and assigns its runner as the Worker",
         ctx do
      before = version(ctx.work_order)

      assert %AccessToken{principal: principal} = mint_token(ctx, 3)
      assert principal == %Principal{kind: "runner", id: "#{ctx.root}/3"}
      assert version(ctx.work_order) == before + 1
      assert Repo.get!(WorkItem, ctx.root).worker == "runner:#{ctx.root}/3"

      mint_token(ctx, 3)
      assert version(ctx.work_order) == before + 1
    end

    test "refuses the runner of a replaced Run", ctx do
      old = mint_token(ctx, 3)
      mint_token(ctx, 4)
      {:ok, scope} = Runtime.authenticate_runner_token(old)

      assert {:error, {:forbidden, message}} = Runtime.get_runner_view(scope, ctx.root)

      assert message ==
               "Only the Runner of Work Item #{ctx.root} can read the Runner's view of it."
    end

    test "refuses a late mint for an earlier Run and keeps the later Worker", ctx do
      mint_token(ctx, 4)
      before = version(ctx.work_order)
      tokens = Repo.aggregate(AccessToken, :count)

      assert {:error, :conflict} = Runtime.mint_runner_token(@runtime, ctx.root, %{"run" => 3})

      assert Repo.get!(WorkItem, ctx.root).worker == "runner:#{ctx.root}/4"
      assert version(ctx.work_order) == before
      assert Repo.aggregate(AccessToken, :count) == tokens
    end

    test "is only for a runtime", ctx do
      for scope <- [ctx.owner, ctx.admin, ctx.member] do
        assert {:error, :forbidden} =
                 Runtime.mint_runner_token(scope, ctx.root, %{"run" => 1})
      end
    end

    test "needs a Work Item and a positive Run", ctx do
      for id <- ["nope", to_string(Ids.new_work_item_id())] do
        assert {:error, :not_found} = Runtime.mint_runner_token(@runtime, id, %{"run" => 1})
      end

      for attrs <- [%{}, %{"run" => 0}] do
        assert {:error, %Ecto.Changeset{}} =
                 Runtime.mint_runner_token(@runtime, ctx.root, attrs)
      end
    end

    test "refuses a cancelled Work Item", ctx do
      cancel(ctx)

      assert {:error, {:rule, message}} =
               Runtime.mint_runner_token(@runtime, ctx.root, %{"run" => 1})

      assert message =~ "#{ctx.root} is cancelled."
    end

    test "refuses an accepted Work Item", ctx do
      accept(ctx)

      assert {:error, {:rule, message}} =
               Runtime.mint_runner_token(@runtime, ctx.root, %{"run" => 1})

      assert message =~ "#{ctx.root} is accepted."
    end
  end

  describe "authenticate_runner_token/1" do
    test "gives the runner's scope for its Work Item and appends no event", ctx do
      token = mint_token(ctx, 2)
      before = version(ctx.work_order)

      assert Runtime.authenticate_runner_token(token) ==
               {:ok,
                %Scope{
                  kind: :runner,
                  subject_id: ctx.root,
                  station_id: ctx.station_id,
                  token_id: token.id,
                  run: 2,
                  principal: %Principal{kind: "runner", id: "#{ctx.root}/2"}
                }}

      assert version(ctx.work_order) == before
    end

    test "gives a scope that acts as the Work Item's supplier", ctx do
      {:ok, scope} = Runtime.authenticate_runner_token(mint_token(ctx))

      assert {:ok, _} =
               Work.commit_work_item(scope, ctx.root, %{"understanding" => "I will"})
    end

    test "accepts the token for one hour after the Work Item was cancelled", ctx do
      token = mint_token(ctx)
      cancel(ctx)

      assert {:ok, %Scope{}} = Runtime.authenticate_runner_token(token)
      ended_ago(ctx, 3590)
      assert {:ok, %Scope{}} = Runtime.authenticate_runner_token(token)
      ended_ago(ctx, 3600)
      assert {:error, :work_item_ended} = Runtime.authenticate_runner_token(token)
    end

    test "accepts the token for one hour after the Work Item was accepted", ctx do
      token = mint_token(ctx)
      accept(ctx)

      assert {:ok, %Scope{}} = Runtime.authenticate_runner_token(token)
      assert %{ended_at: %DateTime{}} = Repo.get!(WorkItem, ctx.root)
      ended_ago(ctx, 3600)
      assert {:error, :work_item_ended} = Runtime.authenticate_runner_token(token)
    end

    test "refuses a token of no Work Item of this side" do
      {:ok, token} = Tokens.create(%AccessToken{principal: unknown_item_principal()})
      assert {:error, :work_item_not_found} = Runtime.authenticate_runner_token(token)
    end
  end

  describe "revoke_runner_token/2" do
    test "lets an admin revoke the token, tells its subscribers and appends no event", ctx do
      token = mint_token(ctx)
      before = version(ctx.work_order)
      :ok = Tokens.subscribe(token.id)

      assert {:ok, %{id: id}} = Runtime.revoke_runner_token(ctx.admin, token)
      assert id == token.id
      assert {:error, :not_found} = Tokens.fetch(token.id)
      assert_receive :token_revoked
      assert version(ctx.work_order) == before
      assert {:error, :token_not_found} = Runtime.revoke_runner_token(ctx.admin, token)
    end

    test "lets an owner revoke the token", ctx do
      assert {:ok, _} = Runtime.revoke_runner_token(ctx.owner, mint_token(ctx))
    end

    test "is only for an admin", ctx do
      token = mint_token(ctx)

      for scope <- [ctx.member, @runtime] do
        assert {:error, :token_not_found} = Runtime.revoke_runner_token(scope, token)
      end

      assert {:ok, _} = Tokens.fetch(token.id)
    end

    test "leaves a token of no Work Item of this side", ctx do
      {:ok, token} = Tokens.create(%AccessToken{principal: unknown_item_principal()})

      assert {:error, :work_item_not_found} = Runtime.revoke_runner_token(ctx.admin, token)
      assert {:ok, _} = Tokens.fetch(token.id)
    end
  end
end
